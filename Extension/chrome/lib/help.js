// In-place help shared by the popup and the options page.

const IS_MAC = /mac/i.test(navigator.platform);
export const OPTION_KEY = IS_MAC ? '⌥ Option' : 'Alt';
export const SHORTCUTS_PAGE = 'chrome://extensions/shortcuts';

/** The pages are written for the Mac; `data-win` holds the words for Windows and Linux. */
export function fitPlatform(root = document) {
  if (IS_MAC) return;
  for (const el of root.querySelectorAll('[data-win]')) el.textContent = el.dataset.win;
  for (const el of root.querySelectorAll('[data-mac]')) el.hidden = true; // masterdl:// links open the Mac app only
}

/** Wires every `.copybox` (a <code> and a button) to copy its text. */
export function wireCopyBoxes(root = document) {
  for (const box of root.querySelectorAll('.copybox')) {
    const btn = box.querySelector('button');
    btn.addEventListener('click', async () => {
      const code = box.querySelector('code');
      let ok = true;
      try {
        await navigator.clipboard.writeText(code.textContent.trim());
      } catch {
        ok = false;
        getSelection().selectAllChildren(code);
      }
      btn.textContent = ok ? 'Copied' : IS_MAC ? 'Press ⌘C' : 'Press Ctrl+C';
      setTimeout(() => { btn.textContent = 'Copy'; }, 1600);
    });
  }
}

/** The shortcuts as Chrome has them now (and as this system writes them), download first. */
async function shortcuts() {
  const all = await chrome.commands.getAll().catch(() => []);
  return all.filter((c) => c.name !== '_execute_action').sort((a, b) => (a.name < b.name ? 1 : -1));
}

/** One line for the popup's footer, like "⌥⇧D download, ⌥⇧C clip". */
export async function shortcutHint() {
  const set = (await shortcuts()).filter((c) => c.shortcut);
  return set.map((c) => `${c.shortcut} ${c.name === 'clip-video' ? 'clip' : 'download'}`).join(', ');
}

export async function renderShortcuts(list) {
  list.replaceChildren(...(await shortcuts()).map((c) => {
    const li = document.createElement('li');
    const what = document.createElement('span');
    what.textContent = c.name === 'clip-video' ? 'Clip the video from where it is now' : 'Download the video or page';
    const key = document.createElement('kbd');
    key.textContent = c.shortcut || 'Not set';
    key.classList.toggle('none', !c.shortcut);
    li.append(what, key);
    return li;
  }));
}

// Pages can't link to chrome:// addresses, so this goes through the tabs API.
export const openShortcutsPage = () => chrome.tabs.create({ url: SHORTCUTS_PAGE });
