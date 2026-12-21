import Foundation

/// The phone remote's single page (served by RemoteServer). Follows the phone's light or dark mode; asks
/// /api/jobs every second while something is downloading, every 3 s otherwise, never while hidden.
enum RemotePage {
    static let html = #"""
<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">
<meta name="color-scheme" content="light dark">
<meta name="theme-color" content="#ffffff" media="(prefers-color-scheme: light)">
<meta name="theme-color" content="#17181a" media="(prefers-color-scheme: dark)">
<meta name="apple-mobile-web-app-capable" content="yes">
<title>Master Downloader</title>
<style>
:root{color-scheme:light dark;--bg:#fff;--text:#131416;--dim:#5f636a;--line:#e3e5e8;--soft:#f3f4f6;--softer:#e9ebee;--bad:#c22f2f;--mark:#ffd93b;--m1:#a5ecc4;--m2:#a9dcff;--m3:#ffc79e;--m4:#d9c6ff}
@media (prefers-color-scheme:dark){:root{--bg:#17181a;--text:#f1f2f3;--dim:#9a9fa7;--line:#2e3034;--soft:#222427;--softer:#2c2f33;--bad:#ff8a80;--m1:#7fd9a8;--m2:#86c8f5;--m3:#f7b381;--m4:#c3aaf5}}
*{box-sizing:border-box;-webkit-tap-highlight-color:transparent}
html,body{margin:0}
body{background:var(--bg);color:var(--text);font:16px/1.4 -apple-system,BlinkMacSystemFont,"SF Pro Text",system-ui,sans-serif;font-variant-numeric:tabular-nums;-webkit-font-smoothing:antialiased;-webkit-text-size-adjust:100%;padding:max(16px,env(safe-area-inset-top)) max(16px,env(safe-area-inset-right)) max(28px,env(safe-area-inset-bottom)) max(16px,env(safe-area-inset-left));max-width:640px;margin:0 auto}
[hidden]{display:none!important}
button,input,select{font:inherit;color:inherit;border:0;border-radius:8px;appearance:none;-webkit-appearance:none;touch-action:manipulation}
:focus-visible{outline:2px solid var(--text);outline-offset:2px}
header{display:flex;align-items:baseline;justify-content:space-between;gap:12px;padding:4px 0 8px}
h1{font-size:20px;font-weight:600;margin:0}
#state{color:var(--dim);font-size:14px}#state.off{color:var(--bad)}
.modes{display:flex;gap:24px}
.modes button{background:none;min-height:46px;padding:0 2px;color:var(--dim);border-radius:0}
.modes button[aria-pressed=true]{color:var(--text);font-weight:600;background:linear-gradient(var(--mark),var(--mark)) 0 calc(100% - 8px)/100% 3px no-repeat}
input,select{display:block;width:100%;height:48px;padding:0 14px;background-color:var(--soft)}
input::placeholder{color:var(--dim);opacity:1}
select{background-image:linear-gradient(45deg,transparent 50%,var(--dim) 50%),linear-gradient(-45deg,transparent 50%,var(--dim) 50%);background-size:6px 6px;background-position:right 20px center,right 14px center;background-repeat:no-repeat}
.row{display:flex;gap:10px;margin-top:10px}.row>*{flex:1;min-width:0}
label span{display:block;color:var(--dim);font-size:14px;margin-bottom:4px}
.go{width:100%;height:50px;margin-top:12px;background:var(--text);color:var(--bg);font-weight:600}
.go:active{opacity:.8}.go:disabled{opacity:.4}
#msg{font-weight:600;margin:10px 0 0}#msg:empty{display:none}#msg.bad{color:var(--bad)}
.help{margin-top:10px;padding:14px;border-radius:8px;background:var(--soft)}
.help b{font-weight:600}.help ol{margin:8px 0 0;padding-left:22px}.help li{margin-top:6px}
.group{display:flex;align-items:baseline;justify-content:space-between;gap:12px;margin:28px 0 10px}
h2{font-size:16px;font-weight:600;margin:0}.group span{color:var(--dim);font-size:14px}
.job{margin-bottom:8px}
.line{position:relative;overflow:hidden;border-radius:6px}.live .line{background:var(--soft)}
.ink{display:flex;align-items:center;gap:14px;min-height:46px;padding:0 12px}
.ink b{flex:1;min-width:0;font-weight:500;overflow:hidden;text-overflow:ellipsis;white-space:nowrap}.live .ink b{font-weight:600}
.ink i{flex:none;font-style:normal;font-size:14px;white-space:pre}.job:not(.live) .ink i{color:var(--dim)}
.strokes{position:absolute;inset:0;display:flex}.strokes span{flex:none;height:100%}
.over{position:absolute;inset:0;color:#131416;clip-path:inset(0 calc(100% - var(--p,0%)) 0 0)}
.foot{display:flex;align-items:center;gap:20px;padding:0 12px;min-height:44px}
.job:not(.live) .foot{margin-top:-8px}
.about{flex:1;min-width:0;color:var(--dim);font-size:14px;overflow-wrap:anywhere}.failed .about{color:var(--bad)}
.foot button{flex:none;background:none;min-height:44px;min-width:44px;padding:0;font-size:15px;font-weight:600}
.foot button.rm{color:var(--dim);font-weight:400}.foot button:active{opacity:.5}
.empty{color:var(--dim);margin:0}
</style>
</head>
<body>
<header><h1>Master Downloader</h1><span id="state" role="status">Connecting</span></header>

<div id="help" class="help" hidden></div>

<section>
  <div class="modes" id="modes" role="group" aria-label="What to save">
    <button data-m="video" aria-pressed="true">Video</button><button data-m="audio" aria-pressed="false">Audio</button><button data-m="clip" aria-pressed="false">Clip</button><button data-m="file" aria-pressed="false">File</button>
  </div>
  <input id="url" type="url" inputmode="url" autocapitalize="off" autocorrect="off" spellcheck="false" aria-label="Link" placeholder="Paste a link">
  <div class="row" id="clipRow" hidden>
    <label><span>Start</span><input id="cs" type="text" placeholder="0:30" autocomplete="off" autocapitalize="off"></label>
    <label><span>End</span><input id="ce" type="text" placeholder="1:15" autocomplete="off" autocapitalize="off"></label>
  </div>
  <div class="row" id="qRow">
    <label><span>Quality</span>
      <select id="q"><option value="best">Best</option><option value="2160">2160p (4K)</option><option value="1440">1440p</option><option value="1080">1080p</option><option value="720">720p</option><option value="480">480p</option><option value="360">360p</option></select>
    </label>
  </div>
  <button class="go" id="add">Add link</button>
  <p id="msg" role="status"></p>
</section>

<div class="group"><h2>Downloads</h2><span id="note"></span></div>
<div id="jobs"></div>
<p class="empty" id="empty" hidden>No downloads yet. Links you add here are saved on the Mac.</p>

<script>
(function(){
'use strict';
var $=function(i){return document.getElementById(i)};
var mode='video',busy=false,state='',fails=0,timer=0,wait=1000;
var LIVE=['downloading','processing','probing','queued','paused','choosing','scheduled'];
var KINDS={video:'Video',audio:'Audio',torrent:'Torrent',file:'File'};

function api(path,opt){
  opt=opt||{};
  return fetch('/api'+path,{method:opt.method||'GET',credentials:'same-origin',cache:'no-store',
    headers:opt.body?{'Content-Type':'application/json'}:undefined,body:opt.body?JSON.stringify(opt.body):undefined})
  .then(function(r){return r.text().then(function(t){var d=null;try{d=t?JSON.parse(t):null}catch(e){}
    if(!r.ok){var e=new Error((d&&d.error)||('The Mac answered with error '+r.status));e.status=r.status;e.data=d;throw e}return d||{}})},
    function(){throw new Error("Can't reach the Mac. Check the Wi-Fi and try again.")});
}
// Page titles and file names only ever go in as text, never as HTML.
function node(tag,cls,kids){var n=document.createElement(tag);if(cls)n.className=cls;(kids||[]).forEach(function(k){n.append(k)});return n}
function put(el,t){if(el.textContent!==t)el.textContent=t}
function num(x){return typeof x==='number'&&isFinite(x)}
function bytes(n){if(!num(n)||n<0)return'';var u=['B','KB','MB','GB','TB'],i=0;while(n>=1000&&i<4){n/=1000;i++}return(n>=100||i===0?Math.round(n):n.toFixed(1))+' '+u[i]}
function eta(s){if(!num(s)||s<=0)return'';s=Math.round(s);if(s<60)return s+' s';if(s<3600)return Math.floor(s/60)+' min '+s%60+' s';return Math.floor(s/3600)+' h '+Math.floor(s%3600/60)+' min'}
function title(j){if(j.title)return j.title;if(j.filename)return j.filename;try{var u=new URL(j.url);return decodeURIComponent(u.pathname.split('/').filter(Boolean).pop()||u.hostname)}catch(e){return j.url||'Download'}}
function progress(j){if(num(j.progress))return Math.max(0,Math.min(1,j.progress));return j.status==='completed'?1:0}
function list(a){return a.filter(Boolean).join(', ')}
// [in the row, in the line below it]
function describe(j){
  var t=j.totalBytes>0?j.totalBytes:0,d=j.downloadedBytes>0?j.downloadedBytes:0;
  var sz=t?bytes(d)+' of '+bytes(t):(d?bytes(d):''),pc=t||j.progress>0?Math.floor(progress(j)*100+1e-6)+'%':'';
  switch(j.status){
    case'downloading':return[[pc,eta(j.eta)].filter(Boolean).join('   '),list([sz,j.speed>0?bytes(j.speed)+'/s':''])||'Starting'];
    case'completed':return[t?bytes(t):sz||'Done',list([KINDS[j.kind],j.site])];
    case'failed':return['Failed',j.error||'Press Retry to try again'];
    case'paused':return['Paused',list([pc,sz])];
    case'seeding':return['Sharing',j.speed>0?bytes(j.speed)+'/s up':'Torrent'];
    case'processing':return['Finishing',sz];
    case'probing':return['Reading the link',''];
    case'choosing':return['Needs you','Choose what to download on the Mac'];
    case'scheduled':return['Scheduled',''];
    case'canceled':return['Canceled',''];
    default:return['Waiting',''];}
}
// Each network's share of the file, biggest first; together they are the progress.
function strokes(j){
  var p=LIVE.indexOf(j.status)>=0?progress(j):0,n=j.networks||{};
  var b=Object.keys(n).map(function(k){return n[k]&&n[k].bytes>0?n[k].bytes:0}).filter(Boolean).sort(function(a,c){return c-a});
  var sum=b.reduce(function(a,c){return a+c},0);
  return sum?b.map(function(x){return x/sum*p}):[p];
}
function actions(j){
  var a=[];
  if(['downloading','queued','probing','scheduled'].indexOf(j.status)>=0)a.push(['pause','Pause']);
  if(j.status==='paused')a.push(['resume','Resume']);
  if(['failed','canceled'].indexOf(j.status)>=0)a.push(['retry','Retry']);
  a.push(['rm','Remove']);
  return a;
}
var cards={};
function card(){
  var ink=function(c){return node('div','ink'+c,[node('b'),node('i')])},over=ink(' over');
  over.setAttribute('aria-hidden','true');
  return node('div','job',[node('div','line',[ink(''),node('div','strokes'),over]),node('div','foot',[node('div','about')])]);
}
function render(jobs){
  var box=$('jobs'),seen={},prev=null,run=0,speed=0;
  jobs.forEach(function(j){
    seen[j.id]=1;
    var el=cards[j.id]||(cards[j.id]=card()),d=describe(j),name=title(j),parts=strokes(j);
    if(j.status==='downloading'){run++;if(j.speed>0)speed+=j.speed}
    el.className='job '+(LIVE.indexOf(j.status)>=0?'live ':'')+(j.status==='failed'?'failed':'');
    el.querySelectorAll('.ink b').forEach(function(b){put(b,name)});
    el.querySelectorAll('.ink i').forEach(function(i){put(i,d[0])});
    put(el.querySelector('.about'),d[1]);
    el.style.setProperty('--p',(parts.reduce(function(a,c){return a+c},0)*100).toFixed(1)+'%');
    el.querySelector('.strokes').replaceChildren.apply(el.querySelector('.strokes'),parts.map(function(p,i){
      var s=node('span');s.style.width=(p*100).toFixed(2)+'%';s.style.background='var(--'+(i?'m'+((i-1)%4+1):'mark')+')';return s}));
    var acts=actions(j),key=acts.map(function(x){return x[0]}).join(),foot=el.querySelector('.foot');
    if(foot.dataset.k!==key){
      foot.dataset.k=key;foot.querySelectorAll('button').forEach(function(b){b.remove()});
      acts.forEach(function(x){var b=node('button',x[0]==='rm'?'rm':'',[x[1]]);
        b.addEventListener('click',function(){act(j.id,x[0])});foot.append(b)});
    }
    foot.querySelectorAll('button').forEach(function(b){b.setAttribute('aria-label',b.textContent+' '+name)});
    var want=prev?prev.nextSibling:box.firstChild;if(want!==el)box.insertBefore(el,want);prev=el;
  });
  Object.keys(cards).forEach(function(id){if(!seen[id]){cards[id].remove();delete cards[id]}});
  put($('note'),run?run+' running'+(speed?', '+bytes(speed)+'/s':''):'');
  $('empty').hidden=jobs.length>0;
  return jobs.some(function(j){return['downloading','processing','probing'].indexOf(j.status)>=0});
}
function act(id,what){
  var p=what==='rm'?(confirm('Remove from the list? Downloaded files are kept.')?api('/jobs/'+id,{method:'DELETE'}):null):api('/jobs/'+id+'/'+what,{method:'POST'});
  if(p)p.then(poll).catch(function(e){say(e.message,false)});
}
function say(t,ok){var m=$('msg');m.textContent=t;m.className=ok?'':'bad';clearTimeout(say.t);say.t=setTimeout(function(){m.textContent=''},5000)}

var HELP={
  expired:['This link has expired',['On the Mac, open Master Downloader.','Go to Settings, then Phone and editors.','Scan the code there with this phone.']],
  offline:["Can't reach the Mac",['Check that the Mac is awake and Master Downloader is open.','Check that this phone is on the same Wi-Fi as the Mac.','Check that the phone remote is still on in Settings, under Phone and editors.']]
};
function setState(s){
  if(state===s)return;state=s;
  put($('state'),s==='on'?'Connected':s==='expired'?'Link expired':'Not connected');
  $('state').className=s==='on'?'':'off';
  var h=HELP[s],box=$('help');box.hidden=!h;box.textContent='';
  if(h)box.append(node('b','',[h[0]]),node('ol','',h[1].map(function(t){return node('li','',[t])})));
}

// Every second while something is moving, every 3 s otherwise, never while the page is hidden.
function poll(){
  clearTimeout(timer);
  if(busy||document.hidden)return;busy=true;
  return api('/jobs?limit=100').then(function(d){
    fails=0;setState('on');wait=render(d.jobs||[])?1000:3000;
  }).catch(function(e){
    if(e.status===401){wait=5000;setState('expired');return}
    if(++fails>=2){wait=3000;setState('offline')}
  }).then(function(){busy=false;clearTimeout(timer);if(!document.hidden)timer=setTimeout(poll,wait)});
}

var modes=document.querySelectorAll('#modes button');
modes.forEach(function(b){b.addEventListener('click',function(){
  mode=b.dataset.m;modes.forEach(function(x){x.setAttribute('aria-pressed',String(x===b))});
  $('clipRow').hidden=mode!=='clip';$('qRow').hidden=(mode==='audio'||mode==='file');
})});

$('add').addEventListener('click',function(){
  var url=$('url').value.trim();if(!url){say('Paste a link first',false);return}
  var body={url:url,source:'api'};
  if(mode==='video'){body.kind='video';body.quality=$('q').value}
  if(mode==='audio'){body.kind='audio';body.audio_format='mp3'}
  if(mode==='clip'){
    var s=$('cs').value.trim(),e=$('ce').value.trim();
    if(!s&&!e){say('Enter a start time, an end time or both, like 0:30',false);return}
    body.kind='video';body.quality=$('q').value;if(s)body.clip_start=s;if(e)body.clip_end=e;
  }
  if(mode==='file')body.kind='file';
  var b=$('add');b.disabled=true;
  api('/add',{method:'POST',body:body}).then(function(d){
    $('url').value='';say('Added to the Mac'+(d.count>1?' ('+d.count+' items)':''),true);poll();
  }).catch(function(e){say(e.message,false)}).then(function(){b.disabled=false});
});

poll();
document.addEventListener('visibilitychange',function(){if(document.hidden)clearTimeout(timer);else poll()});
})();
</script>
</body>
</html>
"""#
}
