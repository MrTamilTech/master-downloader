// Run: node --test Extension/chrome/tests/
import test from 'node:test';
import assert from 'node:assert/strict';
import { classify, buildItems, filterItems, collectCandidates, countByType, compileRegex, dedupe, parseQuery } from '../lib/grab.js';

/** Minimal DOM stand-in: tag scan over an HTML string (enough for collectCandidates). */
function fakeDoc(html, baseURI = 'https://example.com/dir/page.html') {
  const tags = [];
  const re = /<([a-z][a-z0-9]*)\b((?:"[^"]*"|'[^']*'|[^>"'])*)>([^<]*)/gi;
  let m;
  while ((m = re.exec(html))) {
    const attrs = {};
    for (const a of m[2].matchAll(/([a-z-]+)\s*=\s*("([^"]*)"|'([^']*)')/gi)) attrs[a[1].toLowerCase()] = a[3] ?? a[4];
    tags.push({ tag: m[1].toLowerCase(), attrs, textContent: m[3] });
  }
  const wrap = (t) => ({ getAttribute: (n) => (n in t.attrs ? t.attrs[n] : null), textContent: t.textContent });
  return {
    baseURI,
    getElementsByTagName: (tag) => tags.filter((t) => tag === '*' || t.tag === tag).map(wrap),
  };
}

const PAGE = `
<a href="/files/report.pdf">Annual report</a>
<a href="movie.mp4" download="My Movie.mp4">dl</a>
<a href="#top">top</a>
<a href="javascript:void(0)">js</a>
<a href="mailto:a@b.c">mail</a>
<a href="https://cdn.test/tool.dmg#frag">Tool</a>
<a href="https://cdn.test/tool.dmg">Tool again</a>
<a href="magnet:?xt=urn:btih:abc&dn=Linux+ISO">magnet</a>
<a href="https://www.youtube.com/watch?v=abc">YT</a>
<img src="/img/a.jpg" srcset="/img/a-480.jpg 480w, /img/a-1600.jpg 1600w, /img/a-800.jpg 800w" alt="Cat">
<img src="b.png" srcset="b.png 1x, b@2x.png 2x">
<img data-src="lazy.webp">
<picture><source srcset="/p/small.avif 1x, /p/big.avif 3x"><img src="p/fallback.jpg"></picture>
<video src="clip.webm" title="Clip"></video>
<video><source src="https://v.test/a.mp4" type="video/mp4"><source src="https://v.test/a.m3u8"></video>
<audio src="song.mp3"></audio>
<div style="background: url('/bg/hero.jpg') no-repeat"></div>
<span style="color:red">no url</span>
`;

test('collectCandidates finds anchors, images, srcset, media and style urls', () => {
  const c = collectCandidates(fakeDoc(PAGE));
  const urls = c.map((x) => x.url);
  assert.ok(urls.includes('https://example.com/files/report.pdf'));
  assert.ok(urls.includes('https://example.com/dir/movie.mp4'));
  assert.ok(!urls.some((u) => u.includes('#top') || u.startsWith('javascript') || u.startsWith('mailto')));
  assert.ok(urls.includes('magnet:?xt=urn:btih:abc&dn=Linux+ISO'));
  // largest srcset entry wins (w and x descriptors)
  assert.ok(urls.includes('https://example.com/img/a-1600.jpg'));
  assert.ok(!urls.includes('https://example.com/img/a-800.jpg'));
  assert.ok(urls.includes('https://example.com/dir/b@2x.png'));
  assert.ok(urls.includes('https://example.com/p/big.avif'));
  assert.ok(urls.includes('https://example.com/dir/lazy.webp'));
  assert.ok(urls.includes('https://example.com/dir/clip.webm'));
  assert.ok(urls.includes('https://v.test/a.mp4') && urls.includes('https://v.test/a.m3u8'));
  assert.ok(urls.includes('https://example.com/dir/song.mp3'));
  assert.ok(urls.includes('https://example.com/bg/hero.jpg'));
  assert.equal(c.find((x) => x.url.endsWith('movie.mp4')).text, 'My Movie.mp4');
});

test('classify by extension and media host', () => {
  assert.equal(classify('https://a.test/x.MP4?sig=1'), 'video');
  assert.equal(classify('https://a.test/x.flac'), 'audio');
  assert.equal(classify('https://a.test/x.webp'), 'image');
  assert.equal(classify('https://a.test/x.tar'), 'archive');
  assert.equal(classify('https://a.test/x.xlsx'), 'document');
  assert.equal(classify('https://a.test/x.pkg'), 'software');
  assert.equal(classify('https://a.test/page'), 'other');
  assert.equal(classify('https://a.test/dir.v2/'), 'other');
  assert.equal(classify('https://www.youtube.com/watch?v=1'), 'video');
  assert.equal(classify('magnet:?xt=urn:btih:abc'), 'other');
});

test('buildItems dedupes (ignoring #fragment) and classifies', () => {
  const items = buildItems(collectCandidates(fakeDoc(PAGE)));
  assert.equal(items.filter((i) => i.url.startsWith('https://cdn.test/tool.dmg')).length, 1);
  const counts = countByType(items);
  assert.equal(counts.all, items.length);
  assert.ok(counts.image >= 6 && counts.video >= 5 && counts.audio === 1 && counts.software === 1 && counts.document === 1);
  assert.equal(items.find((i) => i.url.endsWith('report.pdf')).name, 'report.pdf');
  assert.equal(dedupe([{ url: 'a#1' }, { url: 'a#2' }, { url: 'b' }]).length, 2);
});

test('filters: type, extension/text, regex', () => {
  const items = buildItems(collectCandidates(fakeDoc(PAGE)));
  assert.ok(filterItems(items, { type: 'image' }).every((i) => i.type === 'image'));
  assert.deepEqual(filterItems(items, { query: '.pdf' }).map((i) => i.ext), ['pdf']);
  assert.equal(filterItems(items, { query: '.mp4 .webm' }).length, 3);
  assert.equal(filterItems(items, { query: 'annual' }).length, 1); // link text
  assert.equal(filterItems(items, { query: 'v.test .mp4' }).length, 1); // words AND extensions
  assert.equal(filterItems(items, { regex: '^https://v\\.test/' }).length, 2);
  assert.equal(filterItems(items, { type: 'video', regex: 'm3u8$' }).length, 1);
  assert.equal(filterItems(items, { regex: '(' }).length, items.length); // invalid regex ignored
  assert.ok(compileRegex('(').error);
  assert.deepEqual(parseQuery(' .PDF, zip  '), { exts: ['pdf'], words: ['zip'] });
});
