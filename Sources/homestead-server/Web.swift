/// The whole web interface: one page, nothing loaded from anywhere else.
enum Web {
    static let page = #"""
<!doctype html><html lang="en"><head><meta charset="utf-8"><title>Homestead</title>
<meta name="viewport" content="width=device-width, initial-scale=1"><meta name="robots" content="noindex">
<style>
:root{color-scheme:dark;--bg:#0b0c0e;--card:#17181b;--line:#2a2c30;--text:#e8eaed;--dim:#9aa0a6;--accent:#8ab4f8;--ok:#6fd08c;--warn:#f6ae5c}
*{box-sizing:border-box}body{margin:0;background:var(--bg);color:var(--text);font:15px/1.45 -apple-system,system-ui,"Segoe UI",sans-serif}
header{display:flex;align-items:center;gap:12px;padding:10px 14px;border-bottom:1px solid var(--line)}header b{font-size:17px}header .sp{flex:1}
button,input{font:inherit;color:inherit}button{background:var(--card);border:1px solid var(--line);border-radius:8px;padding:7px 13px;cursor:pointer}
button.primary{background:var(--accent);color:#0b0c0e;border:0;font-weight:600}button:disabled{opacity:.45;cursor:default}button.link{background:none;border:0;color:var(--accent);padding:0}
input[type=text],input[type=password]{background:var(--card);border:1px solid var(--line);border-radius:8px;padding:8px 10px;min-width:0}
.center{max-width:440px;margin:14vh auto;padding:0 20px;text-align:center}.center h1{font-size:26px;margin:.3em 0}.center p{color:var(--dim)}.center input{width:100%;margin:6px 0}.center button{width:100%;margin-top:8px;padding:11px}
.note{color:var(--warn);min-height:1.4em;margin-top:10px}
.grid{display:grid;gap:8px;padding:8px}
.tile{position:relative;background:#000;border-radius:10px;overflow:hidden;aspect-ratio:16/9;cursor:pointer;border:1px solid var(--line)}
.tile video{width:100%;height:100%;object-fit:contain;display:block;background:#000}
.tile .name{position:absolute;left:8px;bottom:8px;background:#000a;padding:2px 9px;border-radius:99px;font-size:12px;font-weight:600}
.tile .msg{position:absolute;inset:0;display:flex;align-items:center;justify-content:center;text-align:center;padding:16px;color:var(--dim);font-size:13px;pointer-events:none}
.tile .menu{position:absolute;right:6px;top:6px;display:none}.tile:hover .menu{display:block}.tile .menu button{padding:3px 9px;background:#000a;border-color:#fff3}
#big{position:fixed;inset:0;background:#000;display:none;flex-direction:column}#big .bar{display:flex;align-items:center;gap:12px;padding:10px 14px}#big video{flex:1;min-height:0;width:100%;object-fit:contain}
dialog{background:var(--card);color:var(--text);border:1px solid var(--line);border-radius:14px;padding:20px;width:min(720px,94vw);max-height:90vh}dialog::backdrop{background:#000a}
dialog h2{margin:0 0 6px}dialog p{color:var(--dim);margin:6px 0}.rows{max-height:44vh;overflow:auto;border:1px solid var(--line);border-radius:10px;margin:10px 0}
.row{display:flex;align-items:center;gap:10px;padding:7px 10px;border-bottom:1px solid var(--line)}.row:last-child{border:0}.row small{color:var(--dim);display:block}.row .st{margin-left:auto;font-size:13px;color:var(--dim);text-align:right}
.row .st.ok{color:var(--ok)}.row .st.bad{color:var(--warn)}.line{display:flex;gap:8px;flex-wrap:wrap;align-items:center;margin-top:8px}.line .sp{flex:1}
.tile .warn{position:absolute;right:8px;bottom:8px;background:#000a;color:var(--warn);padding:2px 9px;border-radius:99px;font-size:11px;font-weight:600;max-width:70%;white-space:nowrap;overflow:hidden;text-overflow:ellipsis}
#bar{position:fixed;left:0;right:0;bottom:0;display:flex;align-items:center;gap:10px;padding:8px 12px;background:var(--card);border-top:1px solid var(--line);z-index:5}#bar input[type=range]{flex:1;min-width:60px}#bar .t{font-variant-numeric:tabular-nums;color:var(--dim);font-size:13px}#bar .live{color:var(--ok);font-weight:700}
select{font:inherit;color:inherit;background:var(--card);border:1px solid var(--line);border-radius:8px;padding:6px 8px}
#banner{background:var(--warn);color:#000;padding:7px 14px;font-size:14px}
.pad{display:inline-grid;grid-template-columns:repeat(3,42px);gap:4px;vertical-align:middle}.pad button,.zoom button{width:42px;height:38px;padding:0;font-size:17px}.zoom{display:inline-flex;flex-direction:column;gap:4px;vertical-align:middle;margin:0 10px}
.field{display:flex;gap:10px;align-items:center;margin:8px 0;flex-wrap:wrap}.field>span:first-child{width:120px;color:var(--dim)}h3{margin:18px 0 4px;font-size:15px}
.spin{display:inline-block;width:14px;height:14px;border:2px solid var(--dim);border-top-color:transparent;border-radius:50%;animation:s 1s linear infinite;vertical-align:-2px}@keyframes s{to{transform:rotate(360deg)}}
</style></head><body><div id="app"></div>
<div id="big"><div class="bar"><button onclick="closeBig()">‹ All cameras</button><b id="bigName"></b><span class="sp" style="flex:1"></span><span id="bigInfo" style="color:var(--dim)"></span></div><video id="bigVideo" muted autoplay playsinline></video><div id="bigCtl" style="padding:8px 14px 62px;text-align:center"></div></div>
<dialog id="dlg"></dialog>
<script>
const $=s=>document.querySelector(s), app=$('#app'), dlg=$('#dlg');
const esc=s=>String(s).replace(/[&<>"]/g,c=>({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;'}[c]));
async function api(path,body){const r=await fetch(path,{method:body===undefined?'GET':'POST',headers:{'Content-Type':'application/json'},body:body===undefined?undefined:JSON.stringify(body)});let j={};try{j=await r.json()}catch(e){}if(!r.ok)throw new Error(j.error||('The server answered '+r.status));return j}
let state={cameras:[]},players={},bigPlayer=null,devices=[];

// ---- playing a camera: the server sends the camera's own video in pieces a browser can play
let mode={past:false,t:0,rate:1,paused:false};   // what every tile is showing: now, or the recording from a moment on
function play(video,cam,onState){
  const past=mode.past, src=past?'/play/'+cam.id+'.mp4?t='+mode.t+'&rate='+mode.rate:'/live/'+cam.id+'.mp4';
  const MS=window.ManagedMediaSource||window.MediaSource; let stop=false,ctl=new AbortController();
  if(!MS||(!past&&(!cam.mime||!MS.isTypeSupported(cam.mime)))){onState(cam.mime?'This browser cannot play this camera\'s video format ('+cam.mime.replace(/.*codecs="|"/g,'')+'). Try Safari, Chrome or Edge.':cam.status);return{stop(){}}}
  const ms=new MS(); video.disableRemotePlayback=true; video.src=URL.createObjectURL(ms);
  ms.addEventListener('sourceopen',async()=>{
    let r; try{r=await fetch(src,{signal:ctl.signal})}catch(e){if(!stop)onState(past?'':'retry');return}
    if(!r.ok){onState(past?'Nothing was recorded then':(cam.status||'No picture yet'));if(!past&&!stop)onState('retry');return}
    const mime=r.headers.get('X-Mime')||cam.mime;
    if(!mime||!MS.isTypeSupported(mime)){onState('This browser cannot play this camera\'s video format. Try Safari, Chrome or Edge.');return}
    let sb; try{sb=ms.addSourceBuffer(mime)}catch(e){onState('This browser cannot play this camera.');return}
    const q=[]; const pump=()=>{if(stop||sb.updating||!q.length)return;try{sb.appendBuffer(q.shift())}catch(e){q.length=0}};
    sb.addEventListener('updateend',()=>{
      // stay close to the present and do not keep more than a few seconds behind
      try{const b=video.buffered;if(b.length){const end=b.end(b.length-1);if(!past&&end-video.currentTime>2.5)video.currentTime=end-.4;if(!sb.updating&&b.start(0)<video.currentTime-20){sb.remove(b.start(0),video.currentTime-10);return}}}catch(e){}
      pump()});
    try{
      if(past){video.playbackRate=mode.rate;video._start=parseFloat(r.headers.get('X-Start'))||mode.t}
      const rd=r.body.getReader(); onState('');
      for(;;){const{done,value}=await rd.read(); if(done||stop)break; q.push(value); if(q.length>400){q.splice(0,q.length-50)} pump(); if(video.paused)video.play().catch(()=>{})}
    }catch(e){}
    if(!stop)onState(past?'':'retry')
  },{once:true});
  return{stop(){stop=true;ctl.abort();try{video.removeAttribute('src');video.load()}catch(e){}}}
}
function attach(tile,cam){
  const v=tile.querySelector('video'),msg=tile.querySelector('.msg'); let p=null,timer=null;
  const start=()=>{p=play(v,cam,s=>{if(s==='retry'){msg.textContent='Reconnecting…';timer=setTimeout(async()=>{try{const st=await api('/api/state');const c=st.cameras.find(x=>x.id===cam.id);if(c)cam=c}catch(e){}start()},3000)}else msg.textContent=s})};
  start(); return{stop(){clearTimeout(timer);p&&p.stop()}}
}

// ---- screens
function cols(n){const w=innerWidth-16,h=innerHeight-122;let best=1,bw=0;for(let c=1;c<=Math.min(n,8);c++){const r=Math.ceil(n/c),x=Math.min(w/c,h/r*16/9);if(x>bw){bw=x;best=c}}return best}
function wall(){
  Object.values(players).forEach(p=>p.stop()); players={};
  const n=state.cameras.length;
  app.innerHTML='<header><b>Homestead</b><span style="color:var(--dim)">'+n+(n==1?' camera':' cameras')+'</span><span class="sp"></span><button onclick="addCameras()">+ Add cameras</button><button onclick="settings()">Settings</button><button onclick="signOut()">Sign out</button></header><div id="banner" style="display:none"></div>'+
    (n?'<div class="grid" id="grid" style="grid-template-columns:repeat('+cols(n)+',1fr);padding-bottom:58px"></div><div id="bar"></div>':'<div class="center"><h1>No cameras yet</h1><p>Homestead can look for the cameras on your network.</p><button class="primary" onclick="addCameras()">Find my cameras</button></div>');
  const grid=$('#grid'); if(!grid)return;
  for(const cam of state.cameras){
    const t=document.createElement('div'); t.className='tile';
    t.innerHTML='<video muted autoplay playsinline></video><div class="msg">'+esc(cam.live?'':cam.status)+'</div><div class="name">'+esc(cam.name)+'</div>'+(cam.trouble?'<div class="warn" title="This camera sends a complete picture only now and then, so it is slow to appear. In the camera\'s own settings, set the I-frame interval (or GOP) of this stream to about twice its frame rate.">⚠ '+esc(cam.trouble)+'</div>':'')+'<div class="menu"><button title="Rename">✎</button> <button title="Remove from Homestead">✕</button></div>';
    const [ren,rem]=t.querySelectorAll('.menu button');
    ren.onclick=async e=>{e.stopPropagation();const name=prompt('A name for this camera',cam.name);if(name){await api('/api/rename',{id:cam.id,name});refresh()}};
    rem.onclick=async e=>{e.stopPropagation();if(confirm('Remove '+cam.name+' from Homestead? The camera itself is not changed.')){await api('/api/remove',{id:cam.id});refresh()}};
    t.onclick=()=>openBig(cam); grid.append(t); if(!mode.paused)players[cam.id]=attach(t,cam);
  }
  timeline();
}
// ---- the timeline: one clock for every camera
let recInfo=null,clock=null;
const hm=t=>new Date(t*1000).toLocaleTimeString([], {hour:'2-digit',minute:'2-digit'}), hms=t=>new Date(t*1000).toLocaleTimeString();
function nowShown(){if(!mode.past)return Date.now()/1000;const v=document.querySelector('.tile video');return v&&v._start&&!mode.paused?v._start+v.currentTime:mode.t}
async function timeline(){
  const bar=$('#bar'); if(!bar)return;
  try{recInfo=await api('/api/recording')}catch(e){recInfo=null}
  const b=$('#banner'); if(b){const n=recInfo&&recInfo.on&&recInfo.notice;b.style.display=n?'block':'none';b.textContent=n||''}
  if(!recInfo||!recInfo.on){bar.innerHTML='<span class="t">Recording is switched off, so there is nothing to look back at. Turn it on in Settings.</span>';return}
  const start=Math.min(recInfo.start,recInfo.now-60);
  bar.innerHTML='<button id="pp" title="Pause or play">'+(mode.paused?'▶':'❚❚')+'</button><button id="b10" title="Back 10 seconds">−10 s</button><span class="t">'+hm(start)+'</span>'+
    '<input type="range" id="scrub" min="'+start+'" max="'+recInfo.now+'" step="1" value="'+(mode.past?mode.t:recInfo.now)+'">'+
    (mode.past?'<span class="t" id="clk"></span><select id="rate"><option value="1">1×</option><option value="4">4×</option><option value="16">16×</option></select><button id="golive" class="primary">Live</button>':'<span class="live">● LIVE</span>');
  const go=(t)=>{mode={past:true,t:Math.max(start,Math.min(t,Date.now()/1000-3)),rate:mode.rate||1,paused:false};wall()};
  $('#scrub').onchange=e=>go(parseFloat(e.target.value));
  $('#scrub').oninput=e=>{const c=$('#clk');if(c)c.textContent=hms(parseFloat(e.target.value))};
  $('#b10').onclick=()=>go(nowShown()-10);
  $('#pp').onclick=()=>{if(!mode.past){go(Date.now()/1000-10);return} if(mode.paused){mode.paused=false;wall()}else{mode.t=nowShown();mode.paused=true;Object.values(players).forEach(p=>p.stop());players={};timeline()}};
  if(mode.past){$('#rate').value=String(mode.rate);$('#rate').onchange=e=>{mode.t=nowShown();mode.rate=parseFloat(e.target.value);wall()};$('#golive').onclick=()=>{mode={past:false,t:0,rate:1,paused:false};wall()}}
  clearInterval(clock); clock=setInterval(()=>{const c=$('#clk'),s=$('#scrub');if(!mode.past||!c)return;const t=nowShown();c.textContent=hms(t);if(s&&document.activeElement!==s)s.value=t;if(t>Date.now()/1000-4){mode={past:false,t:0,rate:1,paused:false};wall()}},500);
}

// ---- turning and zooming
async function ptzControls(cam){
  const box=$('#bigCtl'); box.innerHTML='';
  if(!cam.ptz)return; if(mode.past){box.innerHTML='<span style="color:var(--dim)">Press Live to turn and zoom this camera.</span>';return}
  box.innerHTML='<div class="pad"><span></span><button data-m="0,0.5,0">▲</button><span></span><button data-m="-0.5,0,0">◀</button><span></span><button data-m="0.5,0,0">▶</button><span></span><button data-m="0,-0.5,0">▼</button><span></span></div>'+
    '<div class="zoom"><button data-m="0,0,0.5" title="Zoom in">＋</button><button data-m="0,0,-0.5" title="Zoom out">－</button></div><select id="views" style="display:none"><option value="">Saved views…</option></select> <span id="ptzNote" style="color:var(--warn)"></span>';
  const note=m=>{$('#ptzNote').textContent=m};
  box.querySelectorAll('[data-m]').forEach(b=>{const [pan,tilt,zoom]=b.dataset.m.split(',').map(Number); let held=false;
    const stop=()=>{if(!held)return;held=false;api('/api/ptz',{id:cam.id,stop:true}).catch(()=>{})};
    b.onpointerdown=e=>{e.preventDefault();held=true;b.setPointerCapture(e.pointerId);api('/api/ptz',{id:cam.id,pan,tilt,zoom}).then(()=>note('')).catch(e=>note(e.message))};
    b.onpointerup=stop;b.onpointercancel=stop;b.onlostpointercapture=stop});
  try{const r=await api('/api/ptz?id='+cam.id);if(r.presets.length){const s=$('#views');s.style.display='';for(const p of r.presets){const o=document.createElement('option');o.value=p.id;o.textContent=p.name;s.append(o)}
    s.onchange=()=>{if(s.value)api('/api/ptz',{id:cam.id,preset:s.value}).then(()=>note('')).catch(e=>note(e.message));s.value=''}}}catch(e){}
}

// ---- settings
const gb=b=>{const g=b/1e9;return g>=1000?(g/1000).toFixed(1)+' TB':g>=10?g.toFixed(0)+' GB':g.toFixed(1)+' GB'};
function verdict(r){
  if(!r.available)return['This folder cannot be used right now (is its disk connected?), so nothing is being recorded.',true];
  if(r.perDay<=0)return['Measuring how much your cameras send. An estimate appears after about a minute of recording.',false];
  const need=r.perDay*r.days, room=r.freeBytes+r.usedBytes-r.reserve, line='Your cameras record about '+gb(r.perDay)+' a day, so '+r.days+(r.days==1?' day':' days')+' needs about '+gb(need)+'. ';
  if(room>=need)return[line+'This disk has room for that ('+gb(r.freeBytes)+' free).',false];
  const fits=Math.max(room/r.perDay,0);return[line+'This disk only has room for about '+(fits<1?(Math.round(fits*24)==1?'1 hour':Math.round(fits*24)+' hours'):fits.toFixed(1)+' days')+'. Homestead will keep as much as fits and delete the oldest video first.',true]}
async function settings(note){
  dlg.showModal(); let r; try{r=await api('/api/recording')}catch(e){r={on:false,days:3,path:''}}
  const v=r.on?verdict(r):['',false];
  dlg.innerHTML='<h2>Settings</h2><h3>Recording</h3>'+
    '<div class="field"><span>Keep a recording</span><label><input type="checkbox" id="recOn" '+(r.on?'checked':'')+'> '+(r.on?'on':'off')+'</label></div>'+
    '<div class="field"><span>Record to</span><input type="text" id="recPath" value="'+esc(r.path||'')+'" style="flex:1"><button id="recUse">Use this folder</button></div>'+
    '<p>Type the full path of a folder on this machine, for example a disk mounted at /mnt/recordings. '+(r.on?(r.network?'This folder is on a network share. ':r.volume==='This machine'?'This folder is on this machine\'s own disk. ':'This folder is on the disk mounted at '+esc(r.volume||'')+'. '):'')+' A disk that is always connected is more dependable than a network share.</p>'+
    '<div class="field"><span>Keep for</span><select id="recDays">'+[1,2,3,7,14,30,60,90].map(d=>'<option value="'+d+'" '+(d==r.days?'selected':'')+'>'+d+(d==1?' day':' days')+'</option>').join('')+'</select></div>'+
    (r.on?'<p style="color:'+(v[1]?'var(--warn)':'var(--dim)')+'">'+esc(v[0])+'</p><div class="field"><span>Recorded so far</span><b>'+gb(r.usedBytes||0)+'</b><button id="recDel" '+(r.usedBytes?'':'disabled')+'>Delete the recording…</button></div>':'')+
    '<h3>Password</h3><div class="field"><span>Change it</span><input type="password" id="pwOld" placeholder="Current password"><input type="password" id="pwNew" placeholder="New password (8 or more)"><button id="pwGo">Change</button></div><p>Changing the password signs out every other browser.</p>'+
    '<div class="note">'+esc(note||'')+'</div><div class="line"><span class="sp"></span><button id="close">Done</button></div>';
  const post=async(body,msg)=>{try{const x=await api('/api/recording',body);settings(x.restartNeeded?'Restart Homestead for this to take effect (systemctl restart homestead).':msg||'')}catch(e){settings(e.message)}};
  $('#recOn').onchange=e=>post({on:e.target.checked}); $('#recDays').onchange=e=>post({days:parseFloat(e.target.value)},'Saved.');
  $('#recUse').onclick=()=>post({folder:$('#recPath').value},'Recording to that folder from now on. What was recorded before stays where it was.');
  if($('#recDel'))$('#recDel').onclick=async()=>{if(confirm('Delete everything Homestead has recorded? This cannot be undone. Live pictures are not affected.')){await api('/api/recording/delete',{});settings('The recording was deleted.')}};
  $('#pwGo').onclick=async()=>{try{await api('/api/password',{old:$('#pwOld').value,new:$('#pwNew').value});settings('The password was changed.')}catch(e){settings(e.message)}};
  $('#close').onclick=()=>{dlg.close();refresh()};
}
function openBig(cam){$('#big').style.display='flex';$('#bigName').textContent=cam.name;$('#bigInfo').textContent=[cam.maker,cam.model,cam.ip].filter(Boolean).join(' · ');bigPlayer=play($('#bigVideo'),cam,()=>{});ptzControls(cam)}
function closeBig(){$('#big').style.display='none';bigPlayer&&bigPlayer.stop();bigPlayer=null;$('#bigCtl').innerHTML=''}
addEventListener('keydown',e=>{if(e.key==='Escape')closeBig()}); addEventListener('resize',()=>{const g=$('#grid');if(g)g.style.gridTemplateColumns='repeat('+cols(state.cameras.length)+',1fr)'});

function passwordScreen(first){
  app.innerHTML='<div class="center"><h1>'+(first?'Welcome to Homestead':'Homestead')+'</h1><p>'+(first?'Choose a password for this page. Anyone who can reach this address will need it to see your cameras.':'Type the password for this page.')+'</p>'+
    '<input id="pw" type="password" placeholder="Password'+(first?' (8 characters or more)':'')+'" autofocus>'+(first?'<input id="pw2" type="password" placeholder="The same password again">':'')+
    '<button class="primary" id="go">'+(first?'Continue':'Sign in')+'</button><div class="note" id="note"></div></div>';
  const go=async()=>{const p=$('#pw').value; if(first&&p!==$('#pw2').value){$('#note').textContent='The two passwords are not the same.';return}
    try{await api(first?'/api/setup':'/api/signin',{password:p});refresh()}catch(e){$('#note').textContent=e.message}};
  $('#go').onclick=go; app.querySelectorAll('input').forEach(i=>i.onkeydown=e=>{if(e.key==='Enter')go()});
}
async function signOut(){await api('/api/signout',{});refresh()}

// ---- finding cameras
const kindWord=d=>d.kind==='recorder'?'Recorder':d.kind==='possible'?'Might be a camera':'Camera';
function deviceRows(){return devices.map((d,i)=>'<label class="row"><input type="checkbox" data-i="'+i+'" '+(d.sel?'checked':'')+' '+(d.have||d.res==='ok'?'disabled':'')+'><span><b>'+esc([d.maker,d.model].filter(Boolean).join(' ')||kindWord(d))+'</b><small>'+esc(d.ip)+'</small></span>'+
  '<span class="st '+(d.res==='ok'?'ok':d.res&&d.res!=='trying'?'bad':'')+'">'+(d.have?'already in Homestead':d.res==='ok'?'connected'+(d.pictures>1?' · '+d.pictures+' pictures':''):d.res==='wrong'?'wrong username or password':d.res==='novideo'?'no video found':d.res==='unreachable'?'did not answer':d.res==='trying'?'<span class="spin"></span> signing in…':kindWord(d)==='Might be a camera'?'might be a camera':'found')+'</span></label>').join('')}
function showDevices(note){
  const waiting=devices.filter(d=>d.sel&&!d.have&&d.res!=='ok').length, done=devices.filter(d=>d.res==='ok').length, refused=devices.filter(d=>d.sel&&d.res==='wrong').length;
  dlg.innerHTML='<h2>'+(devices.length?'Found '+devices.filter(d=>d.kind!=='possible').length+' cameras and recorders':'No cameras found')+'</h2>'+
    '<p>'+(devices.length?'Type the username and password you use for your cameras (leave the password empty if they have none). Homestead tries it once on each ticked device.':'Check that this machine is on the same network as the cameras. You can also add a camera by its stream address below.')+'</p>'+
    (devices.length>3?'<div class="line"><button class="link" id="all">Tick all</button><button class="link" id="none">Untick all</button><span style="color:var(--dim)">'+waiting+' ticked</span></div>':'')+
    '<div class="rows">'+deviceRows()+'</div>'+
    '<div class="line"><input type="text" id="u" placeholder="Username" value="'+esc(window._u||'admin')+'" style="width:150px"><input type="password" id="p" placeholder="Password" style="width:190px"><button class="primary" id="sign" '+(waiting?'':'disabled')+'>'+(refused?'Try on the ones that refused':'Sign in')+'</button></div>'+
    (refused?'<p>'+refused+' refused that login. If some cameras have a different password, type it and press the button again: only the ones that refused are tried.</p>':'')+
    '<div class="note">'+esc(note||'')+'</div>'+
    '<div class="line"><input type="text" id="url" placeholder="Or add one stream by address: rtsp://…" style="flex:1"><button id="addurl">Add</button></div>'+
    '<div class="line"><button id="again">Look again</button><span class="sp"></span><button id="close">'+(done?'Show my cameras':'Close')+'</button></div>';
  dlg.querySelectorAll('input[type=checkbox]').forEach(c=>c.onchange=()=>{devices[c.dataset.i].sel=c.checked;showDevices()});
  const set=v=>{devices.forEach(d=>{if(!d.have&&d.res!=='ok')d.sel=v});showDevices()}; if($('#all')){$('#all').onclick=()=>set(true);$('#none').onclick=()=>set(false)}
  $('#again').onclick=scan; $('#close').onclick=()=>{dlg.close();refresh()};
  $('#addurl').onclick=async()=>{try{await api('/api/add-address',{url:$('#url').value});dlg.close();refresh()}catch(e){showDevices(e.message)}};
  $('#sign').onclick=async()=>{window._u=$('#u').value;const pick=devices.filter(d=>d.sel&&!d.have&&d.res!=='ok'&&d.res!=='novideo');pick.forEach(d=>d.res='trying');const user=$('#u').value,password=$('#p').value;showDevices();
    try{const r=await api('/api/connect',{user,password,devices:pick});for(const x of r.results){const d=devices.find(y=>y.ip===x.ip);if(d){d.res=x.result;d.pictures=x.pictures;d.why=x.why}}showDevices()}catch(e){pick.forEach(d=>d.res=undefined);showDevices(e.message)}};
}
async function scan(){dlg.innerHTML='<h2>Looking for cameras on your network…</h2><p><span class="spin"></span> This usually takes ten to twenty seconds.</p>';
  try{const r=await api('/api/scan',{});devices=r.devices.map(d=>({...d,sel:!d.have&&d.kind!=='possible'&&d.maker!=='go2rtc'}));showDevices()}catch(e){devices=[];showDevices(e.message)}}
function addCameras(){dlg.showModal();scan()}

async function refresh(){try{state=await api('/api/state')}catch(e){app.innerHTML='<div class="center"><h1>Homestead is not answering</h1><p>'+esc(e.message)+'</p><button onclick="refresh()">Try again</button></div>';return}
  if(state.needsSetup)passwordScreen(true);else if(!state.signedIn)passwordScreen(false);else wall()}
refresh();
</script></body></html>
"""#
}
