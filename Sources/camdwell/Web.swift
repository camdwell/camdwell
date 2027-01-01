/// The whole web interface: one page, nothing loaded from anywhere else.
enum Web {
    static let page = #"""
<!doctype html><html lang="en"><head><meta charset="utf-8"><title>Camdwell</title><link rel="icon" type="image/svg+xml" href="/favicon.svg">
<meta name="viewport" content="width=device-width, initial-scale=1"><meta name="robots" content="noindex">
<style>
:root{color-scheme:dark;--bg:#0b0c0e;--card:#17181b;--line:#2a2c30;--text:#e8eaed;--dim:#9aa0a6;--accent:#8ab4f8;--ok:#6fd08c;--warn:#f6ae5c}
*{box-sizing:border-box}body{margin:0;background:var(--bg);color:var(--text);font:15px/1.45 -apple-system,system-ui,"Segoe UI",sans-serif}
header{display:flex;align-items:center;gap:12px;padding:10px 14px;border-bottom:1px solid var(--line)}header b{font-size:17px}header .sp{flex:1}
button,input{font:inherit;color:inherit}button{background:var(--card);border:1px solid var(--line);border-radius:8px;padding:7px 13px;cursor:pointer}
button.primary{background:var(--accent);color:#0b0c0e;border:0;font-weight:600}button:disabled{opacity:.45;cursor:default}button.link{background:none;border:0;color:var(--accent);padding:0}
input[type=date],input[type=datetime-local]{background:var(--card);border:1px solid var(--line);border-radius:8px;padding:6px 8px;min-width:0}
input[type=text],input[type=password]{background:var(--card);border:1px solid var(--line);border-radius:8px;padding:8px 10px;min-width:0}
.center{max-width:440px;margin:14vh auto;padding:0 20px;text-align:center}.center h1{font-size:26px;margin:.3em 0}.center p{color:var(--dim)}.center input{width:100%;margin:6px 0}.center button{width:100%;margin-top:8px;padding:11px}.center label{display:block;text-align:left;color:var(--dim);font-size:13px;margin-top:8px}
:focus-visible{outline:2px solid var(--accent);outline-offset:2px}.tile:focus-visible{outline-offset:-3px}
#toast{position:fixed;left:50%;bottom:70px;transform:translateX(-50%);max-width:92vw;background:#000e;border:1px solid var(--warn);color:var(--warn);border-radius:10px;padding:8px 14px;font-size:14px;z-index:20;display:none}
.note{color:var(--warn);min-height:1.4em;margin-top:10px}
.grid{display:grid;gap:8px;padding:8px}
.tile{position:relative;background:#000;border-radius:10px;overflow:hidden;aspect-ratio:16/9;cursor:pointer;border:1px solid var(--line)}
.tile video{width:100%;height:100%;object-fit:contain;display:block;background:#000}
.tile .name{position:absolute;left:8px;bottom:8px;background:#000a;padding:2px 9px;border-radius:99px;font-size:12px;font-weight:600;max-width:calc(100% - 16px);white-space:nowrap;overflow:hidden;text-overflow:ellipsis}.tile.hw .name{max-width:calc(55% - 12px)}
.tile .msg{position:absolute;inset:0;display:flex;align-items:center;justify-content:center;text-align:center;padding:16px;color:var(--dim);font-size:13px;pointer-events:none}
.tile .menu{position:absolute;right:6px;top:6px;display:flex;gap:4px;align-items:center}.tile .menu .acts{display:none;gap:4px}.tile:hover .acts,.tile .menu:focus-within .acts,.tile .menu.open .acts{display:flex}.tile .menu button{padding:3px 9px;min-width:32px;min-height:32px;background:#000a;border-color:#fff3}
#big{position:fixed;inset:0;background:#000;display:none;flex-direction:column}#big .bar{display:flex;flex-wrap:wrap;max-height:38vh;overflow:auto;align-items:center;gap:12px;padding:10px 14px}#bigName{min-width:0;max-width:40vw;overflow:hidden;text-overflow:ellipsis;white-space:nowrap}#bigMsg{position:absolute;left:0;right:0;top:50%;transform:translateY(-50%);text-align:center;color:var(--dim);padding:16px;pointer-events:none}#bigQ{display:inline-flex}#bigQ button{border-radius:0;padding:7px 11px}#bigQ button:first-child{border-radius:8px 0 0 8px}#bigQ button:last-child{border-radius:0 8px 8px 0;border-left:0}#bigQ button.on{background:var(--accent);color:#0b0c0e;font-weight:600;border-color:var(--accent)}#big video{flex:1;min-height:0;width:100%;object-fit:contain;touch-action:manipulation}
dialog{background:var(--card);color:var(--text);border:1px solid var(--line);border-radius:14px;padding:20px;width:min(720px,94vw);max-height:90vh}dialog::backdrop{background:#000a}
dialog h2{margin:0 0 6px}dialog p{color:var(--dim);margin:6px 0}.rows{max-height:44vh;overflow:auto;border:1px solid var(--line);border-radius:10px;margin:10px 0}
.row{display:flex;align-items:center;gap:10px;padding:7px 10px;border-bottom:1px solid var(--line)}.row:last-child{border:0}.row small{color:var(--dim);display:block}.row .st{margin-left:auto;font-size:13px;color:var(--dim);text-align:right}
.row .st.ok{color:var(--ok)}.row .st.bad{color:var(--warn)}.line{display:flex;gap:8px;flex-wrap:wrap;align-items:center;margin-top:8px}.line .sp{flex:1}
.tile .warn{position:absolute;right:8px;bottom:8px;background:#000a;color:var(--warn);padding:2px 9px;border-radius:99px;font-size:12px;font-weight:600;max-width:45%;white-space:nowrap;overflow:hidden;text-overflow:ellipsis}
#grid{padding-bottom:58px}#bar{position:fixed;left:0;right:0;bottom:0;display:flex;flex-wrap:wrap;align-items:center;gap:10px;padding:8px 12px;background:var(--card);border-top:1px solid var(--line);z-index:5}#bar input[type=range]{flex:1;min-width:60px}#bar .t{font-variant-numeric:tabular-nums;color:var(--dim);font-size:13px}#bar .live{color:var(--ok);font-weight:700}
select{font:inherit;color:inherit;background:var(--card);border:1px solid var(--line);border-radius:8px;padding:6px 8px}
#banner{background:var(--warn);color:#000;padding:7px 14px;font-size:14px}
.pad{display:inline-grid;grid-template-columns:repeat(3,44px);gap:4px;vertical-align:middle}.pad button,.zoom button{width:44px;height:44px;padding:0;font-size:17px}.zoom{display:inline-flex;flex-direction:column;gap:4px;vertical-align:middle;margin:0 10px}
.field{display:flex;gap:10px;align-items:center;margin:8px 0;flex-wrap:wrap}.field>span:first-child,.field>label:first-child{width:120px;color:var(--dim)}h3{margin:18px 0 4px;font-size:15px}
#scrubwrap{flex:1 1 220px;min-width:120px;position:relative;display:flex}
#strip{position:relative;flex:1;height:30px;cursor:pointer;touch-action:none;border-radius:6px;outline-offset:2px;user-select:none;-webkit-user-select:none}
#strip .track{position:absolute;left:0;right:0;top:12px;height:6px;border-radius:3px;background:var(--line)}
#fill{position:absolute;left:0;top:12px;height:6px;overflow:hidden;pointer-events:none;border-radius:3px}
#fill.plain{background:var(--accent);opacity:.6}
#fillIn{position:absolute;left:0;top:0;height:6px}
#fillIn i{position:absolute;top:0;height:6px;min-width:1px;background:var(--accent)}
#hrs{position:absolute;left:0;right:0;top:8px;height:14px;pointer-events:none}
#hrs i{position:absolute;top:0;width:1px;height:14px;background:var(--dim);opacity:.45}
#knob{position:absolute;top:6px;width:18px;height:18px;margin-left:-9px;border-radius:50%;background:#fff;box-shadow:0 1px 3px #000a;pointer-events:none}
#knob.live{background:var(--ok)}
#previewBox{position:fixed;z-index:12;width:min(220px,96vw);pointer-events:none;background:var(--card);color:var(--text);border:1px solid var(--line);padding:5px;border-radius:9px;text-align:center;overflow-wrap:anywhere;font-size:12px}
#previewBox img{width:100%;max-height:21vh;object-fit:contain;border-radius:6px}
#stepw,#rangew,.stepPair{display:inline-flex;gap:4px;flex-wrap:wrap}
#clipw{align-items:center;max-width:100%}#clipCam{max-width:min(170px,70vw)}
#bar{max-height:46vh;overflow:auto}#rangeDetail{font-size:14px}
#bigCtl{padding:8px 14px;text-align:center}#bigCtl:empty{padding:0}
.tools{display:contents}#clipw{order:1}#golive{order:2}#clipT{display:none}
#clipStatus{color:var(--accent);font-size:13px;font-variant-numeric:tabular-nums}
#selection{position:absolute;top:8px;height:14px;background:#6fd08c55;border-inline:2px solid var(--ok);pointer-events:none}
#grid{padding-bottom:var(--barHeight,130px)!important}#big{bottom:var(--barHeight,0px)}body.monhide #big{bottom:0}
#bar #stepw button,#bar #rangew button{padding:6px 9px;font-size:13px}
#rangew button.on{border-color:var(--accent);color:var(--accent);font-weight:600}#marks{position:absolute;left:0;right:0;top:3px;height:5px;pointer-events:none}#marks i{position:absolute;top:0;height:5px;min-width:2px;border-radius:2px;background:var(--warn);opacity:.85}#marks i.k{background:var(--accent);opacity:1}#have{position:absolute;left:0;right:0;top:12px;height:6px;pointer-events:none}#clipw{display:inline-flex;gap:6px;flex-wrap:wrap}@media(max-width:760px){#grid{padding-bottom:130px}}#have i{position:absolute;top:0;height:6px;min-width:1px;background:var(--dim);opacity:.7}
.ev{display:flex;gap:12px;align-items:center;padding:8px 10px;border-bottom:1px solid var(--line);cursor:pointer}.ev:last-child{border:0}.ev:hover{background:#ffffff0d}.ev img,.ev .noimg{width:128px;height:72px;object-fit:cover;border-radius:6px;background:#000;flex:none}.ev small{color:var(--dim);display:block}
.tag{display:inline-block;background:var(--accent);color:#0b0c0e;border-radius:99px;padding:0 8px;font-size:12px;font-weight:600;margin-right:4px}.tag.m{background:var(--warn)}.src{color:var(--dim);font-size:11px}
@media(max-width:620px){header{flex-wrap:wrap;gap:8px;padding:8px 10px}header .sp{display:none}header b{margin-right:auto}header button{padding:6px 10px;font-size:14px}header>span{display:none}
  #bar{gap:6px;padding:8px}#scrubwrap{flex:1 1 100%;order:-1}#bar #sBegin,#bar #sEnd{display:none}#big .bar{flex-wrap:wrap;gap:6px;padding:8px}#big .bar button{padding:6px 9px}#bigRate{font-size:12px}#bigName{max-width:100%}#bigInfo{display:none}dialog{padding:14px}.field>span:first-child,.field>label:first-child{width:100%}.ev img,.ev .noimg{width:96px;height:54px}}
/* a phone, upright or on its side: each group of buttons is one row that slides sideways, and the picture gets the rest */
@media(max-width:620px),(max-height:480px){
  #big .bar{flex-wrap:nowrap;overflow:auto hidden;gap:6px;padding:6px 8px}#big .bar>*{flex:none!important}#big .bar .sp{display:none}#bigName{max-width:34vw}#bigInfo{display:none}
  #bigCtl{position:absolute;right:0;bottom:0;padding:6px;max-width:100%}#bigCtl .pad button,#bigCtl .zoom button{background:#000a;border-color:#fff3}
  #bar{gap:6px;padding:6px 8px}#bar .tools{display:flex;align-items:center;gap:6px;overflow:auto hidden;flex:1 1 100%;min-width:0}#bar .tools>*{flex:none}#stepw,#rangew,.stepPair{flex-wrap:nowrap}
  #scrubwrap{flex:1 1 100%;order:-1}#bar #sBegin,#bar #sEnd{display:none}#clipT{display:inline-block}#bar:not(.clipping) #clipw{display:none}#clipw{flex:1 1 100%}}
@media(max-height:480px) and (min-width:621px){#bar .tools{flex:0 1 auto}#scrubwrap{flex:1 1 180px;order:0}#bar{flex-wrap:nowrap}#bar.clipping{flex-wrap:wrap}}
dialog.wide{width:min(1180px,96vw)}.tbl{max-height:58vh}.tbl table{border-collapse:collapse;width:100%;font-size:14px}.tbl th,.tbl td{padding:6px 10px;border-bottom:1px solid var(--line);text-align:left;white-space:nowrap}
.tbl th{position:sticky;top:0;background:var(--card);color:var(--dim);font-weight:600;z-index:1}.tbl th button{font-weight:600}.tbl .n{text-align:right;font-variant-numeric:tabular-nums}.tbl tbody tr:last-child td{border-bottom:0}.tbl tbody tr:hover{background:#ffffff0d}
.tbl td.act{text-align:right;position:sticky;right:0;background:var(--card)}.tbl thead th:last-child{right:0;z-index:2}.tbl td.act button{padding:3px 10px;margin-left:6px}.tbl small{color:var(--dim)}
.spin{display:inline-block;width:14px;height:14px;border:2px solid var(--dim);border-top-color:transparent;border-radius:50%;animation:s 1s linear infinite;vertical-align:-2px}@keyframes s{to{transform:rotate(360deg)}}
.viewer .menu,.viewer .owner{display:none!important}
body.monhide header,body.monhide #bar,body.monhide #banner{display:none!important}body.monhide,body.monhide *{cursor:none!important}
.viewMode{display:inline-flex;gap:4px;margin-bottom:10px}
.viewMode [aria-pressed=true]{color:var(--accent);border-color:var(--accent)}
.rows.cards{display:grid;grid-template-columns:repeat(auto-fill,minmax(min(222px,100%),1fr));gap:12px;border:0;max-height:52vh;align-items:start}
.cards .ev,.cards article{display:flex;flex-direction:column;align-items:stretch;background:var(--bg);border:1px solid var(--line);border-radius:12px;padding:8px;gap:6px;overflow-wrap:anywhere;min-width:0}
.cards .ev:hover,.cards article:hover{border-color:var(--accent)}
.cards .poster,.cards .ev img,.cards .ev .noimg{width:100%;height:auto;aspect-ratio:16/9;object-fit:contain;background:#08090b;border-radius:7px}
.cards .poster{display:grid;place-items:center;color:var(--dim);font-size:13px}
.cards .poster img{width:100%;height:100%;object-fit:contain;min-height:0}
.cards small{color:var(--dim);display:block}.cards .act{display:flex;gap:6px}.cards .act button{flex:1}
#mondim{position:fixed;inset:0;background:#000;opacity:0;pointer-events:none;z-index:50;transition:opacity 1.5s}</style></head><body><div id="app"></div>
<div id="big"><div class="bar"><button onclick="closeBig()">‹ All Cameras</button><button id="bigPrev" onclick="stepBig(-1)" title="The camera before this one on the wall (left arrow)" aria-label="Previous camera">◀</button><button id="bigNext" onclick="stepBig(1)" title="The next camera on the wall (right arrow)" aria-label="Next camera">▶</button><b id="bigName"></b><span class="sp" style="flex:1"></span><span id="bigInfo" style="color:var(--dim)"></span><span id="bigRate" style="color:var(--dim);font-variant-numeric:tabular-nums" title="The stream now playing, the size of its picture, and how much data it is using"></span><span id="bigQ" role="group" aria-label="Picture quality" style="display:none"><button id="qHd" aria-pressed="false">HD</button><button id="qSd" aria-pressed="false">SD</button></span><button data-box-toggle title="Show motion and detected objects on live video">Boxes off</button><select id="liveFormat" aria-label="Live video format" title="Conversion uses the standard stream"><option value="">Original</option><option value="h264">H.264</option><option value="h265">H.265</option><option value="mjpeg">MJPEG</option></select><button id="recordNow" title="Save 10 seconds of standard video without audio">Record 10 s</button><button onclick="snap()" title="Share or save the picture as it is now">Snapshot</button><button id="bigFloat" onclick="floatBig()" style="display:none" title="Float this camera in a small window over your other windows">Float</button><button id="bigSound" style="display:none"></button><button id="bigEnh" style="display:none" title="Make this camera's sound clearer: less noise and echo, clearer voices"></button><button id="bigEnhAdj" style="display:none" title="Adjust the sound enhancer" aria-label="Adjust the sound enhancer">🎚</button></div><img id="jpegLive" alt="MJPEG live view" style="display:none;flex:1;width:100%;min-height:0;object-fit:contain"><video id="bigVideo" muted autoplay playsinline></video><div id="bigMsg" role="status"></div><div id="bigCtl"></div></div>
<dialog id="dlg"></dialog><div id="toast" role="status"></div><div id="mondim" aria-hidden="true"></div>
<script>
const $=s=>document.querySelector(s), app=$('#app'), dlg=$('#dlg');
const esc=s=>String(s).replace(/[&<>"]/g,c=>({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;'}[c]));
// Every call goes through here. An answer that says the sign-in has ended (the session ran out, or another browser changed the
// password) takes the whole page back to the sign-in screen, whatever was asked. (A wrong password typed into a form is a
// 401 too, but it does not say `signedOut`.)
async function api(path,body){const r=await fetch(path,{method:body===undefined?'GET':'POST',headers:{'Content-Type':'application/json'},body:body===undefined?undefined:JSON.stringify(body)});let j={};try{j=await r.json()}catch(e){}if(r.status===401&&j.signedOut){authLost();throw new Error('You were signed out. Sign in again.')}if(!r.ok)throw new Error(j.error||('The server answered '+r.status));return j}
// everything that keeps running by itself: the pictures, the timeline's clock, the check for changed cameras, the large view
function stopAll(){cancelPreview();clipMarks=null;barSize?.disconnect();Object.values(players).forEach(p=>p.stop());players={};clearInterval(clock);clearInterval(listTimer);clock=listTimer=null;closeBig();if(dlg.open)dlg.close()}
let lostAt=0;function authLost(){if(Date.now()-lostAt<2000)return;lostAt=Date.now();stopAll();refresh()}
let toastTimer=null;function toast(m){const t=$('#toast');t.textContent=m;t.style.display='block';clearTimeout(toastTimer);toastTimer=setTimeout(()=>t.style.display='none',6000)}
// a picture's connection and its MediaSource are let go of for good, and the address that pointed at it is given back
function drop(v,ms,url){try{if(ms&&ms.readyState==='open')ms.endOfStream()}catch(e){}try{v.removeAttribute('src');v.load()}catch(e){}if(url)try{URL.revokeObjectURL(url)}catch(e){}}
let state={cameras:[]},players={},bigPlayer=null,clock=null,listTimer=null,devices=[],curWall=localStorage.getItem('wall')||'Home';

// ---- playing a camera: the server sends the camera's own video in pieces a browser can play
let mode={past:false,t:0,rate:1,paused:false};
let wallHeld=false;   // the wall's streams wait while one camera is open on the past
// this browser's offset from GMT at the moment shown: some recorders take the moment in their own local time
const tzq=()=>'&tz='+(-new Date(mode.t*1000).getTimezoneOffset()*60);   // what every tile is showing: now, or the recording from a moment on
// `big`: the one camera filling the page. It is asked for in the quality chosen there, and `big.info` is told every
// second what is arriving: which stream the server says it is, and how many bits a second.
async function whyNot(r){try{return(await r.json()).error||''}catch(e){return''}}
function play(video,cam,onState,big){
  const format=big&&!mode.past?$('#liveFormat').value:'';
  if(format==='mjpeg'){
    // the pictures are taken out of the answer here, one by one: an <img> given the address itself stays on the last
    // picture when the answer ends, and says nothing
    const img=$('#jpegLive'),ctl=new AbortController();let stop=false,url=null,quiet=null;
    video.style.display='none';img.style.display='block';
    const heard=()=>{clearTimeout(quiet);quiet=setTimeout(()=>ctl.abort(),20000)};
    const show=bytes=>{const old=url;url=URL.createObjectURL(new Blob([bytes],{type:'image/jpeg'}));img.src=url;if(old)URL.revokeObjectURL(old)};
    (async()=>{let why='';
      try{
        heard();
        const r=await fetch('/live/'+encodeURIComponent(cam.id)+'.mp4?format=mjpeg',{signal:ctl.signal});
        if(!r.ok)why=await whyNot(r);
        else{
          const rd=r.body.getReader(),words=new TextDecoder('latin1');let buf=new Uint8Array(0);
          for(;;){
            const{done,value}=await rd.read();if(done||stop)break;
            const n=new Uint8Array(buf.length+value.length);n.set(buf);n.set(value,buf.length);buf=n;
            let latest=null;
            for(;;){
              const head=words.decode(buf.subarray(0,1024)),end=head.indexOf('\r\n\r\n');if(end<0)break;
              const m=/content-length: *(\d+)/i.exec(head.slice(0,end));
              if(!m){buf=buf.subarray(end+4);continue}
              const from=end+4,to=from+ +m[1];if(buf.length<to)break;
              latest=buf.slice(from,to);buf=buf.subarray(to)
            }
            if(latest){heard();show(latest);onState('')}
            if(buf.length>16e6)break
          }
        }
      }catch(e){}
      clearTimeout(quiet);ctl.abort();
      if(!stop)onState('retry',why)
    })();
    return {stop(){stop=true;clearTimeout(quiet);ctl.abort();img.removeAttribute('src');if(url)URL.revokeObjectURL(url);img.style.display='none';video.style.display=''}}
  }
  const past=mode.past, src=past?'/play/'+cam.id+'.mp4?t='+mode.t+'&rate='+mode.rate+tzq()+(big&&wantQ?'&q='+wantQ:''):'/live/'+cam.id+'.mp4'+(format?'?format='+format:big&&wantQ==='hd'&&cam.hd&&!big.sd?'?q=hd':'');
  const MS=window.ManagedMediaSource||window.MediaSource; let stop=false,ctl=new AbortController();
  // a camera whose format is not known yet (one that connects only when watched) is asked for all the same: the answer names the format
  if(!MS||(!past&&!format&&cam.mime&&!MS.isTypeSupported(cam.mime))){onState(MS?'This browser cannot play this camera\'s video format ('+cam.mime.replace(/.*codecs="|"/g,'')+'). '+(big?'Choose H.264 under Live format, or try Safari, Chrome or Edge.':'Try Safari, Chrome or Edge.'):'This browser cannot play live video.');return{stop(){}}}
  const ms=new MS(),url=URL.createObjectURL(ms); video.disableRemotePlayback=true; video.src=url;
  ms.addEventListener('sourceopen',async()=>{
    let r; try{r=await fetch(src,{signal:ctl.signal})}catch(e){if(!stop)onState(past?'':'retry');return}
    if(!r.ok&&format){const why=await whyNot(r);if(!stop)onState('retry',why);return}
    if(!r.ok){onState(past?'Nothing was recorded then':(cam.status||'No picture yet'));if(!past&&!stop)onState('retry');if(past&&bigCam)setTimeout(()=>{if(!stop)skipOn()},1500);return}
    const mime=r.headers.get('X-Mime')||cam.mime;
    if(!mime||!MS.isTypeSupported(mime)){onState('This browser cannot play this camera\'s video format. '+(big&&!past?'Choose H.264 under Live format, or try':'Try')+' Safari, Chrome or Edge.');return}
    let sb; try{sb=ms.addSourceBuffer(mime)}catch(e){onState('This browser cannot play this camera.');return}
    const q=[]; const pump=()=>{if(stop||sb.updating||!q.length)return;try{sb.appendBuffer(q.shift())}catch(e){q.length=0}};
    sb.addEventListener('updateend',()=>{
      // stay close to the present and do not keep more than a few seconds behind
      try{const b=video.buffered;if(b.length){const end=b.end(b.length-1);if(!past&&end-video.currentTime>2.5)video.currentTime=end-.4;if(!sb.updating&&b.start(0)<video.currentTime-20){sb.remove(b.start(0),video.currentTime-10);return}}}catch(e){}
      pump()});
    let any=false;
    try{
      if(past){video.playbackRate=cam.liveOnly?1:mode.rate;video._start=parseFloat(r.headers.get('X-Start'))||mode.t}
      const rd=r.body.getReader(); onState('');
      const quality=r.headers.get('X-Quality')||''; let got=0,since=performance.now();
      if(big&&big.info){big.info({quality,bps:-1});const tick=setInterval(()=>{if(stop){clearInterval(tick);return}const now=performance.now();big.info({quality,bps:got*8000/(now-since)});got=0;since=now},2000)}
      for(;;){const{done,value}=await rd.read(); if(done||stop)break; any=true; got+=value.length; q.push(value); if(q.length>400){q.splice(0,q.length-50)} pump(); if(video.paused)video.play().catch(()=>{})}
    }catch(e){}
    // a recording that ended before one picture came says so: otherwise the screen stays black
    if(!stop)onState(past?(any?'':'Nothing was recorded then'):'retry');
    // one camera filling the page and its footage ran out: on to what was recorded next
    if(!stop&&past&&bigCam)setTimeout(()=>{if(stop)return;if(video._start){mode.t=Math.max(mode.t,video._start+video.currentTime);video._start=0}skipOn()},1500)
  },{once:true});
  return{stop(){stop=true;ctl.abort();drop(video,ms,url);video._start=0}}
}
// The wall: every camera down one connection (a browser allows only six to a site), split up again here.
function muxPlay(tiles){
  const past=mode.past, MS=window.ManagedMediaSource||window.MediaSource; let stop=false,ctl=new AbortController(),timer=null;
  const url='/mux?ids='+tiles.map(t=>encodeURIComponent(t.cam.id)).join(',')+(past?'&t='+mode.t+'&rate='+mode.rate+tzq():''), st=tiles.map(()=>({ms:null,sb:null,q:[],bad:false,url:null})), text=p=>new TextDecoder().decode(p);
  const end=i=>{const s=st[i],ms=s.ms,u=s.url;s.q=[];s.sb=null;s.ms=null;s.url=null;drop(tiles[i].video,ms,u)};
  const pump=i=>{const s=st[i];if(stop||!s.sb||s.sb.updating||!s.q.length)return;try{s.sb.appendBuffer(s.q.shift())}catch(e){s.q.length=0}const v=tiles[i].video;if(v.paused)v.play().catch(()=>{})};
  const begin=(i,mime)=>{end(i);const t=tiles[i],s=st[i],v=t.video;
    if(!MS||!mime||!MS.isTypeSupported(mime)){s.bad=true;t.msg.textContent='This browser cannot play this camera\'s video format'+(mime?' ('+mime.replace(/.*codecs="|"/g,'')+')':'')+'. Try Safari, Chrome or Edge.';return}
    s.bad=false;const ms=new MS();s.ms=ms;s.url=URL.createObjectURL(ms);v.disableRemotePlayback=true;v.src=s.url;if(past)v.playbackRate=t.cam.liveOnly?1:mode.rate;t.msg.textContent='';
    ms.addEventListener('sourceopen',()=>{if(s.ms!==ms)return;let sb;try{sb=ms.addSourceBuffer(mime)}catch(e){t.msg.textContent='This browser cannot play this camera.';return}
      s.sb=sb;sb.addEventListener('updateend',()=>{try{const b=v.buffered;if(b.length){const e=b.end(b.length-1);if(!past&&e-v.currentTime>2.5)v.currentTime=e-.4;if(!sb.updating&&b.start(0)<v.currentTime-20){sb.remove(b.start(0),v.currentTime-10);return}}}catch(e){}pump(i)});pump(i)},{once:true})};
  const retry=()=>{if(stop||past)return;tiles.forEach((t,i)=>{end(i);t.msg.textContent='Reconnecting…'});timer=setTimeout(run,3000)};
  const run=async()=>{let r;try{r=await fetch(url,{signal:ctl.signal})}catch(e){retry();return}
    // a sign-in that has ended is not a reason to ask again every three seconds
    if(r.status===401){stop=true;authLost();return}if(!r.ok){retry();return}
    let buf=new Uint8Array(0),gone=false;
    try{const rd=r.body.getReader();for(;;){const{done,value}=await rd.read();if(done||stop)break;
      if(buf.length){const n=new Uint8Array(buf.length+value.length);n.set(buf);n.set(value,buf.length);buf=n}else buf=value;
      let o=0;while(buf.length-o>=6){const len=(buf[o+2]<<24|buf[o+3]<<16|buf[o+4]<<8|buf[o+5])>>>0;if(buf.length-o<6+len)break;const kind=buf[o],i=buf[o+1],p=buf.slice(o+6,o+6+len);o+=6+len;
        if(kind===9||!tiles[i])continue;
        if(kind===1){st[i].over=false;begin(i,text(p))}else if(kind===0){const s=st[i];if(!s.bad&&s.ms){s.q.push(p);if(s.q.length>400)s.q.splice(0,s.q.length-50);pump(i)}}
        else if(kind===2){if(past){const v=tiles[i].video;if(v._start){mode.t=Math.max(mode.t,v._start+v.currentTime);v._start=0}st[i].over=true;if(st.every(x=>x.over)){clearTimeout(timer);timer=setTimeout(()=>{if(!stop)skipOn()},1500)}}end(i);tiles[i].msg.textContent=past&&tiles[i].cam.liveOnly&&!tiles[i].cam.lookBack?'View only: this camera is not recorded here':(text(p)||(past?'':'Reconnecting…'))}else if(kind===3)tiles[i].video._start=parseFloat(text(p));else if(kind===4){end(i);tiles[i].msg.textContent=text(p);gone=true}}
      buf=buf.subarray(o);if(gone){gone=false;checkList()}}}catch(e){}
    retry()};
  run(); return{stop(){stop=true;clearTimeout(timer);ctl.abort();tiles.forEach((t,i)=>end(i))}}
}
function attach(tile,cam){
  const v=tile.querySelector('video'),msg=tile.querySelector('.msg'); let p=null,timer=null;
  const start=()=>{p=play(v,cam,s=>{if(s==='retry'){msg.textContent='Reconnecting…';timer=setTimeout(async()=>{try{const st=await api('/api/state');const c=st.cameras.find(x=>x.id===cam.id);if(c)cam=c}catch(e){}start()},3000)}else msg.textContent=s})};
  start(); return{stop(){clearTimeout(timer);p&&p.stop()}}
}

// ---- screens
function snap(){const v=$('#bigVideo');if(!mode.past&&$('#liveFormat').value==='mjpeg'&&bigCam){downloadVideo('/still/'+encodeURIComponent(bigCam.id)+'.jpg');return}if(!v.videoWidth){toast('There is no picture to save yet.');return}const c=document.createElement('canvas');c.width=v.videoWidth;c.height=v.videoHeight;c.getContext('2d').drawImage(v,0,0);c.toBlob(async b=>{if(!b)return;const name=($('#bigName').textContent||'camera').split('/').join('-')+' '+new Date().toISOString().slice(0,19).split(':').join('-').replace('T',' ')+'.jpg';const f=new File([b],name,{type:'image/jpeg'});if(navigator.canShare&&navigator.canShare({files:[f]})){try{await navigator.share({files:[f],title:name});return}catch(e){if(e.name==='AbortError')return}}const a=document.createElement('a');a.href=URL.createObjectURL(b);a.download=name;a.click();setTimeout(()=>URL.revokeObjectURL(a.href),5000)},'image/jpeg',0.92)}
function cols(n){const t=+(localStorage.getItem('tiles')||0);if(t>0)return t;const w=innerWidth-16,h=innerHeight-(monHidden?16:122);let best=1,bw=0;for(let c=1;c<=Math.min(n,8);c++){const r=Math.ceil(n/c),x=Math.min(w/c,h/r*16/9);if(x>bw){bw=x;best=c}}return best}
// Every dialog shares `dlg`. Each one that opens takes a new number, and an answer that arrives for an older one (a scan that
// finished after the person had gone on to Settings) is let go of instead of written over the newer one.
let dlgSeq=0;
function openDlg(wide){stopPosters();dlg.oncancel=null;dlg.classList.toggle('wide',!!wide);if(!dlg.open)dlg.showModal();return ++dlgSeq}
dlg.addEventListener('close',()=>{stopPosters();dlgSeq++;window._p=''});
function cameraWall(cam,walls){
  openDlg();
  dlg.innerHTML='<h2>Wall for '+esc(cam.name)+'</h2><p>Choose the wall this camera is shown on, or type a new name to make a new wall.</p>'+
    '<div class="field"><span>Wall</span><input id="cwName" list="cwList" maxlength="40" value="'+esc(cam.group||'Home')+'"><datalist id="cwList">'+walls.map(w=>'<option value="'+esc(w)+'">').join('')+'</datalist></div>'+
    '<div class="line"><label><input type="checkbox" id="cwOnly" '+(cam.liveOnly?'checked':'')+'> View only: connect only while it is on screen, and do not record it</label></div>'+
    '<p style="color:var(--dim)">View only suits a camera that a recorder already keeps.</p>'+
    '<div class="note" id="cwNote"></div><div class="line"><span class="sp"></span><button id="close">Cancel</button><button class="primary" id="cwOk">Save</button></div>';
  $('#close').onclick=()=>dlg.close();
  $('#cwOk').onclick=async()=>{const only=$('#cwOnly').checked,b={id:cam.id,wall:$('#cwName').value};if(only!==!!cam.liveOnly)b.liveOnly=only;try{await api('/api/camera-wall',b)}catch(x){$('#cwNote').textContent='Not saved: '+x.message;return}dlg.close();refresh()};
}
// Overlay dimensions follow the displayed image, excluding any letterboxing.
let showBoxes=localStorage.getItem('liveBoxes')==='1', boxEpoch=0, boxPoll=0;
function clearBoxes(){document.querySelectorAll('.liveBounds').forEach(e=>e.remove())}
function drawBoxes(video,entry,age){
  const w=video.videoWidth||video.naturalWidth,h=video.videoHeight||video.naturalHeight;
  if(!w||!h||!entry||entry.ttl<=age||!video.clientWidth||!video.clientHeight)return;
  const scale=Math.min(video.clientWidth/w,video.clientHeight/h),dw=w*scale,dh=h*scale;
  const layer=document.createElement('div');
  layer.className='liveBounds';layer.setAttribute('aria-hidden','true');
  Object.assign(layer.style,{position:'absolute',pointerEvents:'none',overflow:'hidden',width:dw+'px',height:dh+'px',
    left:(video.offsetLeft+(video.clientWidth-dw)/2)+'px',top:(video.offsetTop+(video.clientHeight-dh)/2)+'px'});
  for(const item of entry.boxes){
    const [x,y,a,b]=item.rect;
    if(![x,y,a,b].every(Number.isFinite)||a<=0||b<=0)continue;
    const box=document.createElement('div'),label=document.createElement('span'),motion=item.label==='Motion';
    const color=motion?'#ffca60':'#56f0cf';
    Object.assign(box.style,{position:'absolute',left:x*100+'%',top:y*100+'%',width:a*100+'%',height:b*100+'%',border:'2px solid '+color,boxSizing:'border-box',boxShadow:'0 0 2px #000'});
    label.textContent=motion?'Motion':item.label+' '+Math.round(item.score*100)+'%';
    Object.assign(label.style,{position:'absolute',left:'-2px',top:y*dh>21?'-20px':'0px',font:'600 12px system-ui',background:color,color:'#08141c',whiteSpace:'nowrap',padding:'2px 5px'});
    box.append(label);layer.append(box)
  }
  video.parentNode.append(layer);
  setTimeout(()=>layer.remove(),Math.min(2500,entry.ttl-age))
}
function syncBoxes(){
  const epoch=++boxEpoch;
  clearTimeout(boxPoll);clearBoxes();
  document.querySelectorAll('[data-box-toggle]').forEach(button=>{
    button.hidden=mode.past;button.setAttribute('aria-pressed',String(showBoxes));button.textContent=showBoxes?'Boxes on':'Boxes off';
    button.onclick=()=>{showBoxes=!showBoxes;localStorage.setItem('liveBoxes',showBoxes?'1':'0');syncBoxes()}
  });
  if(!showBoxes||mode.past||document.hidden||!state.signedIn||!state.cameras.length)return;
  async function loop(){
    if(epoch!==boxEpoch||mode.past||document.hidden)return;
    const start=performance.now(),cam=bigCam;
    try{
      const data=await api('/api/live-boxes');
      if(epoch!==boxEpoch||mode.past||document.hidden||cam!==bigCam)return;
      clearBoxes();
      const age=performance.now()-start;
      if(cam)drawBoxes($('#liveFormat').value==='mjpeg'?$('#jpegLive'):$('#bigVideo'),data.cameras[cam.id],age);
      else document.querySelectorAll('.tile[data-live-id] video').forEach(v=>drawBoxes(v,data.cameras[v.parentNode.dataset.liveId],age))
    }catch{if(epoch===boxEpoch)clearBoxes()}
    finally{if(epoch===boxEpoch)boxPoll=setTimeout(loop,800)}
  }
  loop()
}
document.addEventListener('visibilitychange',syncBoxes);
let boxResize=null;window.addEventListener('resize',()=>{clearTimeout(boxResize);boxResize=setTimeout(syncBoxes,200)});

function wall(){
  queueMicrotask(syncBoxes);
  if(mode.past&&!bigCam&&viaRecorder())mode.rate=1;
  Object.values(players).forEach(p=>p.stop()); players={};
  // the list of cameras is looked at again now and then: a camera added or renamed elsewhere must not leave tiles showing the wrong one
  clearInterval(listTimer); listTimer=setInterval(checkList,30000);
  if(bigCam){const c=state.cameras.find(x=>x.id===bigCam.id); if(c)openBig(c); else closeBig()}
  const wallOf=c=>c.group||'Home', walls=['Home']; state.cameras.forEach(c=>{if(!walls.includes(wallOf(c)))walls.push(wallOf(c))});
  if(!walls.includes(curWall))curWall='Home';
  const cams=state.cameras.filter(c=>wallOf(c)===curWall), n=cams.length, total=state.cameras.length;
  app.innerHTML='<header><b>Camdwell</b>'+(walls.length>1?'<select id="wallSel" title="Choose which wall to show">'+walls.map(w=>'<option '+(w===curWall?'selected':'')+'>'+esc(w)+'</option>').join('')+'</select>':'')+'<span style="color:var(--dim)">'+n+(n==1?' camera':' cameras')+'</span><span class="sp"></span><select id="tilesSel" title="How many tiles sit side by side">'+[0,1,2,3,4,5,6,8].map(t=>'<option value="'+t+'" '+(t==+(localStorage.getItem('tiles')||0)?'selected':'')+'>'+(t?t+' across':'Fit all')+'</option>').join('')+'</select>'+(state.viewer?'<span style="color:var(--dim)" title="This sign-in can watch and look back. It cannot change anything.">Watching only</span>':'<button onclick="addCameras()">+ Add Cameras</button>')+'<button data-box-toggle title="Show motion and detected objects on live video">Boxes off</button><button onclick="monitorPanel()" title="For a screen left showing your cameras">Monitor</button><button onclick="recordingsList()">Recordings</button><button onclick="eventsList()">Events</button>'+(state.viewer?'':'<button onclick="settings()">Settings</button>')+'<button onclick="signOut()">Sign Out</button></header><div id="banner" style="display:none"></div>'+
    (total?'<div class="grid" id="grid" style="grid-template-columns:repeat('+cols(Math.max(n,1))+',1fr)"></div><div id="bar"></div>':state.viewer?'<div class="center"><h1>No cameras yet</h1><p>The owner has not added a camera. It will appear here.</p></div>':'<div class="center"><h1>Connect your first camera</h1><p>On a NAS, add the stream address from your camera settings. You can also look for nearby cameras if your network supports discovery.</p><button class="primary owner" onclick="manualCamera()">Add by address</button> <button onclick="addCameras()">Find My Cameras</button></div>');
  const ts=$('#tilesSel'); if(ts)ts.onchange=()=>{localStorage.setItem('tiles',ts.value);wall()};
  const sel=$('#wallSel'); if(sel)sel.onchange=()=>{curWall=sel.value;localStorage.setItem('wall',curWall);monShown=Date.now()/1000;wall()};
  const grid=$('#grid'); if(!grid)return; const shown=[];
  for(const cam of cams){
    const t=document.createElement('div'); t.dataset.liveId=cam.id; t.className='tile'+(cam.trouble?' hw':''); t.tabIndex=0; t.setAttribute('role','button'); t.setAttribute('aria-label','Open '+cam.name);
    t.innerHTML='<video muted autoplay playsinline></video><div class="msg">'+esc(cam.live?'':cam.status)+'</div><div class="name">'+esc(cam.name)+'</div>'+(cam.trouble?'<div class="warn" title="This camera sends a complete picture only now and then, so it can be slow to appear and slow to recover after a break. In the camera\'s own settings, set the I-frame interval (or GOP) of this stream to about twice its frame rate.">⚠ '+esc(cam.trouble)+'</div>':'')+
      '<div class="menu"><button class="more" title="Camera options" aria-label="Options for '+esc(cam.name)+'" aria-haspopup="true">⋯</button><span class="acts"><button title="Movement detection for this camera" aria-label="Movement detection">'+(cam.detect==='off'?'◌':'◉')+'</button><button title="Rename" aria-label="Rename">✎</button><button title="Move to another wall" aria-label="Move to another wall">▦</button><button title="Remove from Camdwell" aria-label="Remove from Camdwell">✕</button></span></div>';
    const [mov,ren,mv,rem]=t.querySelectorAll('.acts button'), more=t.querySelector('.more');
    // a touch screen has no hover and a keyboard has no pointer: the four actions open from a button that is always there
    more.onclick=e=>{e.stopPropagation();const m=more.parentNode,on=!m.classList.contains('open');document.querySelectorAll('.menu.open').forEach(x=>x.classList.remove('open'));if(on)m.classList.add('open')};
    mv.onclick=e=>{e.stopPropagation();cameraWall(cam,walls)};
    mov.onclick=e=>{e.stopPropagation();cameraMovement(cam)};
    ren.onclick=async e=>{e.stopPropagation();const name=prompt('A name for this camera',cam.name);if(name){try{await api('/api/rename',{id:cam.id,name})}catch(x){toast('Could not rename: '+x.message)}refresh()}};
    rem.onclick=async e=>{e.stopPropagation();if(confirm('Remove '+cam.name+' from Camdwell? The camera itself is not changed.')){try{await api('/api/remove',{id:cam.id})}catch(x){toast('Could not remove: '+x.message)}refresh()}};
    t.onclick=()=>openFrom(cam); t.onkeydown=e=>{if(e.target===t&&(e.key==='Enter'||e.key===' ')){e.preventDefault();openFrom(cam)}};
    grid.append(t); shown.push({cam,video:t.querySelector('video'),msg:t.querySelector('.msg')});
  }
  // a browser keeps six connections to a site: the wall's cameras go down a few, sixty-four at the most to each
  // (while one camera is open on the past, the wall behind it waits: a recorder plays only a few cameras at once)
  wallHeld=mode.past&&!!bigCam;
  if(!mode.paused&&!wallHeld)for(let k=0;k*64<shown.length;k++)players['wall'+k]=muxPlay(shown.slice(k*64,k*64+64));
  timeline();
}
// The camera list as the tiles depend on it: when this changes, the wall is built again.
const listKey=l=>JSON.stringify(l.map(c=>[c.id,c.name,c.group||'',c.liveOnly,c.hd,c.audio,c.detect,c.ptz,c.ptzRecorder,c.ptzRecorderCan,c.lookBack]));
let checking=false;
async function checkList(){if(checking||dlg.open)return;checking=true;
  try{const st=await api('/api/state');if(!st.signedIn){authLost();return}watchOnly(st);if(!dlg.open&&listKey(st.cameras)!==listKey(state.cameras)){state=st;wall()}}catch(e){}finally{checking=false}}
// ---- the timeline: one clock for every camera
let recInfo=null,tlSeq=0,detail=0,clipMarks=null,barSize=null;
function bindClip(ids,draw){
  const camera=$('#clipCam'),save=$('#clip'),length=$('#clipLen'),status=$('#clipStatus');
  if(!camera)return;
  if(clipMarks&&ids.includes(clipMarks.id))camera.value=clipMarks.id;
  else clipMarks=null;
  const refresh=()=>{
    if(!camera.isConnected)return;
    const m=clipMarks,complete=m&&m.from!=null&&m.to!=null;
    const seconds=complete?m.to-m.from:0;
    length.hidden=!!m;
    $('#clearClip').hidden=!m;
    save.disabled=!!m&&(!complete||seconds<2||seconds>3600);
    status.textContent=!m?'':complete?clockWords(m.from)+' – '+clockWords(m.to)+' · '+seconds+' s'+
      (seconds<2?' (minimum 2 s)':seconds>3600?' (maximum 1 hour)':''):
      m.from==null?'End '+clockWords(m.to)+' · Set start':'Start '+clockWords(m.from)+' · Set end';
    draw();
  };
  const mark=key=>{
    if(!clipMarks)clipMarks={id:camera.value};
    const m=clipMarks;
    m[key]=Math.floor(nowShown());
    if(m.from>m.to)[m.from,m.to]=[m.to,m.from];
    refresh();
  };
  $('#startClip').onclick=()=>mark('from');
  $('#endClip').onclick=()=>mark('to');
  $('#clearClip').onclick=camera.onchange=()=>{clipMarks=null;refresh()};
  save.onclick=()=>{
    const from=clipMarks?clipMarks.from:nowShown(),to=clipMarks?clipMarks.to:from+Number(length.value);
    if(!(to-from>=2&&to-from<=3600))return;
    saveClip(save,'/export/'+encodeURIComponent(camera.value)+'.mp4?from='+from+'&to='+to).finally(refresh);
  };
  refresh();
}
const hm=t=>new Date(t*1000).toLocaleTimeString([], {hour:'2-digit',minute:'2-digit'}), hms=t=>new Date(t*1000).toLocaleTimeString();
function nowShown(){if(!mode.past)return Date.now()/1000;const b=bigCam&&$('#bigVideo'),v=b&&b._start?b:[...document.querySelectorAll('.tile video')].find(v=>v._start);return v&&!mode.paused?v._start+v.currentTime:mode.t}
// ---- looking back, as in the iPhone app: a strip of the last hours around the moment shown, dragged to a moment and let go
let lookHours=[1,6,24].includes(+localStorage.getItem('lookRange'))?+localStorage.getItem('lookRange'):6, stripHold=null, stripKeys=false;
// the cameras the timeline is for: the one filling the page, or the wall's
const shownCams=()=>bigCam?[bigCam]:wallCams();
// a camera kept by its own recorder is looked back through it, as far back as the recorder keeps
const viaRecorder=()=>shownCams().some(c=>c.liveOnly&&c.lookBack);
function lookFloor(){const now=Date.now()/1000;return viaRecorder()?now-400*86400:(recInfo?Math.min(recInfo.start,recInfo.now-60):now)}
function lookAt(t){const now=Date.now()/1000;if(!isFinite(t))return;stripKeys=!!document.activeElement&&document.activeElement.id==='strip';if(t>now-5){mode={past:false,t:0,rate:1,paused:false};wall();return}mode={past:true,t:Math.max(lookFloor(),t),rate:mode.rate||1,paused:false};wall()}
const clockWords=t=>dayKey(t)===dayKey(Date.now()/1000)?hms(t):new Date(t*1000).toLocaleString([], {day:'numeric',month:'short',hour:'2-digit',minute:'2-digit',second:'2-digit'});
// The footage ran out under every tile (a break in the recording): on to what was recorded next, or back to live.
let footage=[];
function skipOn(){if(!mode.past||mode.paused)return;const t=mode.t,now=Date.now()/1000,n=footage.find(x=>x[1]>t+3);
  if(!n){if(footage.length&&t>footage[footage.length-1][1]-5){mode={past:false,t:0,rate:1,paused:false};wall()}return}
  mode.t=Math.min(Math.max(n[0]+.5,t+2),now-3);wall()}
// Use the first local camera on a wall, or the selected clip camera. Keep only one image in memory.
let cancelPreview=()=>{};
function installPreview(strip,cameras){
  const box=document.createElement('div'),img=document.createElement('img'),label=document.createElement('div');
  box.id='previewBox';box.hidden=true;img.alt='';img.hidden=true;box.append(img,label);document.body.append(box);
  let timer,abort,url,seq=0,last='',x=0;
  const clear=()=>{
    ++seq;clearTimeout(timer);abort?.abort();abort=null;
    if(url)URL.revokeObjectURL(url);
    url=null;img.removeAttribute('src');img.hidden=true;box.hidden=true;last='';
  };
  cancelPreview=()=>{clear();box.remove()};
  return (time,clientX)=>{
    if(time==null){clear();return}
    const cam=cameras.find(c=>c.id===$('#clipCam')?.value)||cameras.find(c=>!c.liveOnly);
    const t=Math.floor(time),key=(cam?.id||'')+':'+t;
    x=Math.max(4,Math.min(clientX-110,innerWidth-224));
    box.style.left=x+'px';box.style.bottom=Math.max(4,innerHeight-strip.getBoundingClientRect().top+6)+'px';
    if(last===key)return;
    clear();last=key;box.hidden=false;label.textContent=clockWords(t);
    if(!cam||cam.liveOnly)return;
    const mine=seq;
    timer=setTimeout(async()=>{
      abort=new AbortController();
      try{
        const r=await fetchPicture('/preview/'+encodeURIComponent(cam.id)+'.jpg?t='+t,abort.signal);
        const start=parseFloat(r.headers.get('X-Start'));
        if(!r.ok||!Number.isFinite(start))return;
        const data=await r.blob();
        if(seq!==mine||!strip.isConnected)return;
        img.src=url=URL.createObjectURL(data);img.hidden=false;
        label.textContent=cam.name+' · '+clockWords(t)+' · frame '+clockWords(start);
      }catch(e){/* Time alone is still useful when a picture is unavailable. */}
    },180);
  };
}
let clipOpen=false;   // on a small screen the clip tools are folded away until they are asked for
async function timeline(){
  cancelPreview();
  const bar=$('#bar');barSize?.disconnect();
  if(!bar){document.documentElement.style.removeProperty('--barHeight');return}
  barSize=new ResizeObserver(()=>document.documentElement.style.setProperty('--barHeight',bar.offsetHeight+'px'));
  barSize.observe(bar);
  // the wall can be built again while these answers are on their way: only the newest call, and only for a bar that is still on the page, may write
  const my=++tlSeq, live=()=>my===tlSeq&&bar.isConnected;
  try{recInfo=await api('/api/recording')}catch(e){recInfo=null}
  if(!live())return;
  const b=$('#banner'); if(b){const n=recInfo&&recInfo.on&&recInfo.notice;b.style.display=n?'block':'none';b.textContent=n||''}
  // full-quality footage can reach further back than the small recording, and can be there when that is switched off
  // (the band shows the footage of the cameras on screen, not of every camera the server has)
  const ids=shownCams().map(c=>c.id), via=viaRecorder();
  let have=[],haveCams=[],fullFrom=Infinity; try{const f=await api('/api/footage?from='+(Date.now()/1000-400*86400));haveCams=f.cameras.filter(c=>c.full).map(c=>c.id);fullFrom=Math.min(...[].concat(...f.cameras.map(c=>c.full||[])).map(x=>x[0]));[].concat(...f.cameras.filter(c=>ids.includes(c.id)).map(c=>(c.full||[]).concat(c.small||[]))).sort((a,b)=>a[0]-b[0]).forEach(x=>{const l=have[have.length-1];if(l&&x[0]<=l[1]+2)l[1]=Math.max(l[1],x[1]);else have.push([x[0],x[1]])});if(recInfo&&!recInfo.now)recInfo.now=f.now}catch(e){}
  if(!live())return;
  clearInterval(clock);
  footage=have;
  // cameras kept by their own recorder can be looked back at whatever this server records itself
  if(!via&&(!recInfo||(!recInfo.on&&!isFinite(fullFrom)))){bar.innerHTML='<span class="t">Recording is switched off, so there is nothing to look back at. Turn it on in Settings.</span>';return}
  if(!recInfo)recInfo={on:false,start:Date.now()/1000,now:Date.now()/1000};
  if(isFinite(fullFrom))recInfo.start=Math.min(recInfo.on?recInfo.start:fullFrom,fullFrom);
  haveCams=haveCams.filter(id=>ids.includes(id));
  if(!mode.past||!haveCams.some(id=>id===clipMarks?.id))clipMarks=null;
  const past=mode.past, everyRec=via||shownCams().every(c=>c.liveOnly), hadFocus=stripKeys;stripKeys=false;
  const stepB=(dt,l,t)=>'<button data-dt="'+dt+'" title="'+t+'" aria-label="'+t+'">'+l+'</button>';
  bar.innerHTML='<span class="tools"><button id="pp" title="Pause or play">'+(mode.paused?'▶':'❚❚')+'</button>'+
    '<span id="stepw">'+[10,60,600].filter(v=>!detail||v<detail).map(v=>{
      const label=v===10?'10 s':v/60+' min',words=v===10?'10 seconds':v===60?'1 minute':'10 minutes';
      return '<span class="stepPair">'+stepB(-v,'−'+label,'Back '+words)+(past?stepB(v,'+'+label,'Forward '+words):'')+'</span>'
    }).join('')+'</span></span>'+
    '<span class="t" id="sBegin"></span>'+
    '<span id="scrubwrap"><span id="strip" role="slider" tabindex="0" aria-label="Recording timeline" title="Drag to a moment and let go to see it. Brighter where there is a recording."><span class="track"></span><span id="have"></span><span id="fill"><span id="fillIn"></span></span><span id="hrs"></span><span id="marks"></span><span id="selection" hidden></span><span id="knob"></span></span></span>'+
    '<span class="t" id="sEnd"></span>'+
    // each of these does two things: the strip shows that much time, and the picture goes back that far and plays
    '<span class="tools"><select id="rangeDetail" aria-label="Timeline detail">'+[[0,'Overview'],[300,'5 min'],[60,'1 min']].map(([v,l])=>'<option value="'+v+'" '+(v===detail?'selected':'')+'>'+l+'</option>').join('')+'</select>'+
    '<span id="rangew">'+[[1,'1 hour'],[6,'6 hours'],[24,'24 hours']].map(r=>'<button data-h="'+r[0]+'" class="'+(!detail&&lookHours===r[0]?'on':'')+'" aria-pressed="'+(!detail&&lookHours===r[0])+'" title="Show '+r[1]+' on the timeline, and look back that far">'+r[1]+'</button>').join('')+'</span>'+
    '<button id="whenB" title="Go to a date and time">'+(past?dayWords(mode.t):'Go to…')+'</button>'+
    (past?'<span class="t" id="clk"></span>'+(everyRec?'<span class="t">Recorder · 1×</span>':'<select id="rate" aria-label="Playback speed" title="Sound plays at 1×">'+[0.25,0.5,1,1.5,2,4,8,16].map(v=>'<option value="'+v+'">'+v+'×</option>').join('')+'</select>')+(haveCams.length?'<button id="clipT" aria-expanded="'+clipOpen+'" aria-controls="clipw">Clip</button>':'')+'<button id="golive" class="primary">Live</button></span>'+(haveCams.length?'<span id="clipw"><select id="clipCam" title="Save a clip of this camera, in full quality, from the moment shown">'+haveCams.map(i=>'<option value="'+esc(i)+'">'+esc(camName(i))+'</option>').join('')+'</select><button id="startClip">Start Here</button><button id="endClip">End Here</button><output id="clipStatus"></output><button id="clearClip" hidden>Clear</button><select id="clipLen" aria-label="Clip duration"><option value="10">10 s</option><option value="60" selected>1 min</option><option value="300">5 min</option><option value="900">15 min</option></select>'+exportOptions()+'<button id="clip">Save Clip</button></span>':''):'<span class="live">● LIVE</span></span>');
  bar.classList.toggle('clipping',clipOpen);
  if($('#clipT'))$('#clipT').onclick=e=>{clipOpen=!clipOpen;bar.classList.toggle('clipping',clipOpen);e.target.setAttribute('aria-expanded',String(clipOpen))};
  $('#whenB').onclick=goWhen;
  bar.querySelectorAll('#stepw button[data-dt]').forEach(b=>b.onclick=()=>lookAt(nowShown()+(+b.dataset.dt)));
  $('#rangeDetail').onchange=e=>{detail=Number(e.target.value);timeline()};
  // it starts a little inside the range (a recorder set to keep a day has often just let the far end go)
  bar.querySelectorAll('#rangew button').forEach(b=>b.onclick=()=>{detail=0;lookHours=+b.dataset.h;localStorage.setItem('lookRange',lookHours);const span=lookHours*3600;lookAt(Date.now()/1000-span+Math.min(600,span/50))});
  $('#pp').onclick=()=>{if(!mode.past){lookAt(Date.now()/1000-10);return} if(mode.paused){mode.paused=false;wall()}else{mode.t=nowShown();mode.paused=true;Object.values(players).forEach(p=>p.stop());players={};bigPlayer&&bigPlayer.stop();timeline()}};
  if(past){if($('#rate')){$('#rate').value=String(mode.rate);$('#rate').onchange=e=>{mode.t=nowShown();mode.rate=parseFloat(e.target.value);wall()}}$('#golive').onclick=()=>{mode={past:false,t:0,rate:1,paused:false};wall()};
  }
  // ---- the strip: `lookHours` long, with the moment shown in the middle so the handle can be dragged either way, and never past now
  const strip=$('#strip'); stripHold=null; if(hadFocus)strip.focus();
  const preview=installPreview(strip,shownCams());
  let scrubT=null,drawn='',events=[];
  const win=()=>{if(stripHold)return stripHold;const now=Date.now()/1000,span=detail||lookHours*3600,mid=mode.past?nowShown():now,end=Math.min(mid+span/2,now);return{begin:end-span,end,span}};
  const tAt=(e,w)=>{const r=strip.getBoundingClientRect();return Math.floor(w.begin+w.span*Math.min(Math.max((e.clientX-r.left)/Math.max(r.width,1),0),1))};
  const pct=x=>(100*x).toFixed(3)+'%';
  const draw=()=>{if(!strip.isConnected)return;
    const w=win(),now=Date.now()/1000,at=scrubT!=null?scrubT:(mode.past?nowShown():now),fr=Math.min(Math.max((at-w.begin)/w.span,0),1),isLive=scrubT==null&&!mode.past;
    // the band, the hour marks and the ends are drawn again only when the stretch shown has moved by a pixel or so
    const key=Math.round(w.begin/(w.span/2000))+' '+lookHours+' '+strip.clientWidth+' '+events.length;
    if(key!==drawn){drawn=key;
      const parts=have.filter(x=>x[1]>w.begin&&x[0]<w.end).map(x=>{const a=Math.max(x[0],w.begin),b=Math.min(x[1],w.end);return '<i style="left:'+pct((a-w.begin)/w.span)+';width:'+pct(Math.max((b-a)/w.span,.001))+'"></i>'}).join('');
      // where the server says what it has, the colour up to the handle lies over the recorded stretches only; a
      // recorder does not say, and then the strip is coloured right up to the handle
      $('#have').innerHTML=parts;$('#fillIn').innerHTML=parts;$('#fillIn').style.width=strip.clientWidth+'px';$('#fill').classList.toggle('plain',!parts);
      // an hour mark for a short span, three-hourly for a long one
      const every=lookHours>6?3:1,d=new Date(w.begin*1000);d.setMinutes(0,0,0);d.setHours(Math.floor(d.getHours()/every)*every);let h='';
      for(let t=d.getTime()/1000;t<=w.end;t+=every*3600)if(t>=w.begin)h+='<i style="left:'+pct((t-w.begin)/w.span)+'"></i>';
      if(detail){
        h='';
        const tick=detail===60?10:60;
        for(let t=Math.ceil(w.begin/tick)*tick;t<w.end;t+=tick)h+='<i style="left:'+pct((t-w.begin)/w.span)+'"></i>';
      }
      $('#hrs').innerHTML=h;
      $('#marks').innerHTML=events.filter(e=>e.end>w.begin&&e.start<w.end).map(e=>'<i class="'+(Object.keys(e.labels).length?'k':'')+'" style="left:'+pct(Math.max(e.start-w.begin,0)/w.span)+';width:'+pct(Math.max((e.end-e.start)/w.span,.0015))+'"></i>').join('');
      $('#sBegin').textContent=detail?clockWords(w.begin):stamp(w.begin);$('#sEnd').textContent=w.end>now-1?'Now':detail?clockWords(w.end):stamp(w.end)}
    const sel=$('#selection'),left=Math.max(w.begin,clipMarks?.from??Infinity),right=Math.min(w.end,clipMarks?.to??-Infinity);
    sel.hidden=right<=left;
    if(!sel.hidden){sel.style.left=pct((left-w.begin)/w.span);sel.style.width=pct((right-left)/w.span)}
    strip.setAttribute('aria-valuemin',Math.floor(w.begin));
    strip.setAttribute('aria-valuemax',Math.ceil(w.end));
    strip.setAttribute('aria-valuenow',Math.floor(at));
    $('#fill').style.width=pct(fr);$('#knob').style.left=pct(fr);$('#knob').classList.toggle('live',isLive);
    strip.setAttribute('aria-valuetext',isLive?'Live':clockWords(at));
  };
  strip.onpointerdown=e=>{if(e.button)return;e.preventDefault();strip.focus();stripHold=win();scrubT=tAt(e,stripHold);preview(scrubT,e.clientX);try{strip.setPointerCapture(e.pointerId)}catch(x){}draw()};
  strip.onpointermove=e=>{if(scrubT!=null){scrubT=tAt(e,stripHold);preview(scrubT,e.clientX);draw()}else if(e.pointerType==='mouse'){preview(tAt(e,win()),e.clientX)}};
  strip.onpointerup=()=>{if(scrubT==null)return;const t=scrubT;preview(null);scrubT=null;stripHold=null;lookAt(t)};
  strip.onpointercancel=()=>{preview(null);scrubT=null;stripHold=null;draw()};
  strip.onpointerleave=()=>{if(scrubT==null){preview(null);draw()}};
  bindClip(haveCams,draw);
  strip.onkeydown=e=>{const step=detail?1:60,page=detail?10:600;
    const d={ArrowLeft:-step,ArrowDown:-step,ArrowRight:step,ArrowUp:step,PageDown:-page,PageUp:page}[e.key];
    if(d){e.preventDefault();e.stopPropagation();lookAt(nowShown()+d)}else if(e.key==='End'){e.preventDefault();e.stopPropagation();lookAt(Date.now()/1000)}else if(e.key==='Home'){e.preventDefault();e.stopPropagation();lookAt(win().begin)}};
  {const w=win();api('/api/events?from='+Math.floor(w.begin-w.span)+'&to='+Math.ceil(w.end+60)).then(r=>{if(!live())return;events=(r.events||[]).filter(e=>ids.includes(e.camera)||!e.camera);draw()}).catch(()=>{})}
  draw();
  clearInterval(clock); clock=setInterval(()=>{draw();const c=$('#clk');if(!mode.past||!c)return;const t=nowShown();c.textContent=hms(t);{const w=$('#whenB'),x=dayWords(t);if(w&&w.textContent!==x)w.textContent=x}if(scrubT==null&&t>Date.now()/1000-4){mode={past:false,t:0,rate:1,paused:false};wall()}},500);
}

// A clip is asked for first, and only a good answer is handed to the browser to save: a refusal (no recording of that time)
// is plain data, and would otherwise replace the page.
function downloadVideo(url){
  const link=document.createElement('a');link.href=url;link.download='';document.body.append(link);link.click();link.remove()
}
// a converted video is asked about first, so that a refusal is read out here and is not saved as a file
async function downloadConverted(url){
  try{await api(url+'&check=1')}catch(e){toast('The video could not be saved: '+e.message);return false}
  downloadVideo(url);return true
}
function exportOptions(){
  return '<select class="exportFormat" aria-label="Save video as" title="Original keeps the recording unchanged">'+
    [['','Original'],['h264','H.264 · MP4'],['h265','H.265 · MP4'],['mjpeg','MJPEG · MOV']].map(([key,label])=>'<option value="'+key+'" '+(key===localStorage.getItem('clipFormat')?'selected':'')+'>'+label+'</option>').join('')+'</select>'
}
document.addEventListener('change',e=>{if(e.target.matches('select.exportFormat')){
  localStorage.setItem('clipFormat',e.target.value);document.querySelectorAll('select.exportFormat').forEach(s=>s.value=e.target.value)
}});
async function saveClip(btn,url){
  const codec=localStorage.getItem('clipFormat');
  if(['h264','h265','mjpeg'].includes(codec)){btn.disabled=true;try{await downloadConverted(url+'&format='+codec)}finally{btn.disabled=false}return}
btn.disabled=true;const ctl=new AbortController();
  try{const r=await fetch(url,{signal:ctl.signal});if(!r.ok){let j={};try{j=await r.json()}catch(e){}toast('The clip could not be saved: '+(j.error||'the server answered '+r.status));return}
    ctl.abort();const a=document.createElement('a');a.href=url;a.download='';document.body.append(a);a.click();a.remove()}
  catch(e){if(e.name!=='AbortError')toast('The clip could not be saved: '+e.message)}finally{btn.disabled=false}}
// ---- a date and a time to look back at
const pad2=n=>String(n).padStart(2,'0');
const dayKey=t=>{const d=new Date(t*1000);return d.getFullYear()+'-'+pad2(d.getMonth()+1)+'-'+pad2(d.getDate())};
const keyDay=(k,add)=>{const p=k.split('-');return new Date(+p[0],+p[1]-1,+p[2]+(add||0)).getTime()/1000};   // that day's midnight here, or a later day's
const dayWords=t=>new Date(t*1000).toLocaleDateString([], {weekday:'short',day:'numeric',month:'short'});
const stamp=t=>(dayKey(t)===dayKey(Date.now()/1000)?'':new Date(t*1000).toLocaleDateString([], {day:'numeric',month:'short'})+' ')+hm(t);
const localStamp=t=>{const d=new Date(t*1000);return dayKey(t)+'T'+pad2(d.getHours())+':'+pad2(d.getMinutes())+':'+pad2(d.getSeconds())};
function goWhen(){
  const via=viaRecorder(); if(!recInfo&&!via)return; openDlg();
  // (the recording's start is given to the ten minutes: what there is footage of says when it truly began)
  // (a recorder does not say how far back it keeps: any moment may be asked of it)
  const now=Date.now()/1000, from=lookFloor(), start=via?from:(footage.length?Math.max(from,Math.floor(footage[0][0])):from), cur=mode.past?nowShown():now-3600;
  const quick=[[60,'1 min ago'],[900,'15 min ago'],[3600,'1 hour ago'],[86400,'1 day ago']].filter(q=>now-q[0]>=start);
  dlg.innerHTML='<h2>Go to a date and time</h2><p>'+(via?(shownCams().length>1?'These cameras are':'This camera is')+' kept by a recorder, and the footage comes from it: as far back as the recorder keeps.':'The recording goes back to '+dayWords(start)+' at '+hm(start)+'.')+' The picture plays from the moment you choose.</p>'+
    '<div class="field"><label for="when">Date and time</label><input type="datetime-local" id="when" step="1" '+(via?'':'min="'+localStamp(start)+'" ')+'max="'+localStamp(now)+'" value="'+localStamp(Math.min(now-3,Math.max(start,cur)))+'"></div>'+
    (quick.length?'<div class="line">'+quick.map(q=>'<button data-s="'+q[0]+'">'+q[1]+'</button>').join('')+'</div>':'')+
    '<p class="note" id="whenNote"></p><div class="line"><span class="sp"></span><button id="close">Cancel</button><button class="primary" id="whenGo">Go</button></div>';
  const say=m=>{$('#whenNote').textContent=m};
  const go=t=>{if(!isFinite(t)){say('Choose a date and a time.');return}
    if(!via&&t<start-60){say('There is no recording from before '+dayWords(start)+' at '+hm(start)+'.');return}
    if(t>Date.now()/1000-3){say('That moment has not happened yet.');return}
    dlg.close();goTo(t)};
  const typed=()=>new Date($('#when').value).getTime()/1000;
  $('#whenGo').onclick=()=>go(typed()); $('#when').onkeydown=e=>{if(e.key==='Enter'){e.preventDefault();go(typed())}};
  dlg.querySelectorAll('button[data-s]').forEach(b=>b.onclick=()=>go(Date.now()/1000-(+b.dataset.s)));
  $('#close').onclick=()=>dlg.close();
}
// ---- what is recorded, as a table: a row for each stretch of each camera's recording, to sort, narrow down, play and save
const dur=s=>{s=Math.max(0,Math.round(s));const h=Math.floor(s/3600),m=Math.floor(s%3600/60);return h?h+' h '+pad2(m)+' min':m?m+' min '+pad2(s%60)+' s':s+' s'};
const mb=b=>b>=1e9?(b/1e9).toFixed(b>=1e10?0:1)+' GB':b>=1e6?(b/1e6).toFixed(b>=1e7?0:1)+' MB':b>0?Math.max(1,Math.round(b/1e3))+' KB':'';
// where the hour, or the day, that a moment lies in ends: by this browser's clock, so a row is an hour or a day as the reader knows them
const rcEdge={hour:t=>{const d=new Date(t*1000);d.setMinutes(60,0,0);return d.getTime()/1000},day:t=>{const d=new Date(t*1000);d.setHours(24,0,0,0);return d.getTime()/1000}};
let rc={from:'',to:'',camera:'',quality:'',group:'hour',sort:'start',down:true,page:0,data:null};
function rcRows(){
  const d=rc.data,edge=rcEdge[rc.group],out=[],by={};
  for(const r of d.rows){if(rc.quality&&r.quality!==rc.quality)continue;
    if(!edge||!(r.end>r.start)){out.push({camera:r.camera,quality:r.quality,start:r.start,end:r.end,len:r.end-r.start,bytes:r.bytes});continue}
    // a piece that runs past the end of the hour (or day) is shared between the two rows, and so is its size
    let a=r.start;
    while(a<r.end){const e=edge(a);if(!(e>a))break;const b=Math.min(r.end,e),k=r.camera+' '+r.quality+' '+e,part=r.bytes*(b-a)/(r.end-r.start),g=by[k];
      if(g){g.start=Math.min(g.start,a);g.end=Math.max(g.end,b);g.len+=b-a;g.bytes+=part}else out.push(by[k]={camera:r.camera,quality:r.quality,start:a,end:b,len:b-a,bytes:part});
      a=b}}
  const first=(l,t)=>{let a=0,b=l.length;while(a<b){const m=(a+b)>>1;if(l[m]<t)a=m+1;else b=m}return a};
  for(const r of out){const l=d.events[r.camera];r.events=l?first(l,r.end)-first(l,r.start):0}
  const nm=id=>camName(id).toLowerCase(),k=rc.sort,way=rc.down?-1:1,val=r=>k==='camera'?nm(r.camera):r[k];
  out.sort((x,y)=>{const a=val(x),b=val(y);return (a<b?-1:a>b?1:0)*way||y.start-x.start||nm(x.camera).localeCompare(nm(y.camera))||x.quality.localeCompare(y.quality)});
  return out;
}
// A single preview request at a time, only for cards actually in view.
let stopPosters=()=>{};
const gridView=k=>localStorage.getItem('cards-'+k)!=='list';
const viewMode=k=>'<div class="viewMode" role="group" aria-label="View">'+['Thumbnails','List'].map((l,i)=>
  '<button data-view="'+i+'" aria-pressed="'+(gridView(k)===(i===0))+'">'+l+'</button>').join('')+'</div>';
// the server makes only a few pictures at a time and says 503 when it is busy: that is asked again
async function fetchPicture(path,signal){
  for(let n=0;;n++){
    const r=await fetch(path,{signal,cache:'no-store'});
    if(r.status!==503||n>=3)return r;
    await new Promise(done=>setTimeout(done,400*(n+1)));
    if(signal.aborted)throw new DOMException('','AbortError')
  }
}
const poster=i=>'<span class="poster" data-poster="'+i+'">Preview</span>';
function setupPosters(key,items,redraw){
  stopPosters();
  dlg.querySelectorAll('[data-view]').forEach(b=>b.onclick=()=>{
    localStorage.setItem('cards-'+key,b.dataset.view==='0'?'grid':'list');redraw();
  });
  if(!gridView(key)||!items.length||!dlg.open)return;
  const pending=new Set(),controller=new AbortController(),urls=[];
  let busy=false;
  const observer=new IntersectionObserver(entries=>{
    for(const e of entries)if(e.isIntersecting)pending.add(e.target);else pending.delete(e.target);
    pump();
  },{root:dlg.querySelector('.rows')});
  stopPosters=()=>{
    observer.disconnect();pending.clear();controller.abort();
    urls.forEach(u=>URL.revokeObjectURL(u));stopPosters=()=>{};
  };
  async function pump(){
    if(busy)return;
    busy=true;
    while(pending.size&&!controller.signal.aborted){
      const el=pending.values().next().value;
      pending.delete(el);observer.unobserve(el);
      const item=items[Number(el.dataset.poster)];
      const t=Math.min(item.start+0.5,item.end||item.start,Date.now()/1000);
      const paths=['/preview/'+encodeURIComponent(item.camera)+'.jpg?t='+t+(item.quality==='full'?'&q=full':'')];
      if(item.picture)paths.unshift('/event/'+encodeURIComponent(item.id)+'.jpg');
      el.textContent='Preview unavailable';
      for(const path of paths){
        try{
          const res=await fetchPicture(path,controller.signal);
          if(!res.ok)continue;
          const data=await res.blob();
          if(controller.signal.aborted)return;
          const img=new Image(),url=URL.createObjectURL(data);
          urls.push(url);img.src=url;img.alt='';
          await img.decode();
          if(controller.signal.aborted)return;
          const frame=parseFloat(res.headers.get('X-Start'));
          el.title=Number.isFinite(frame)?'Recorded frame '+clockWords(frame):'Event picture';
          el.replaceChildren(img);break;
        }catch(e){if(controller.signal.aborted)return}
      }
    }
    busy=false;
  }
  dlg.querySelectorAll('[data-poster]').forEach(el=>observer.observe(el));
}
async function recordingsList(){
  const my=openDlg(true),today=dayKey(Date.now()/1000),ok=k=>/^\d{4}-\d\d-\d\d$/.test(k);
  if(!ok(rc.from))rc.from=today; if(!ok(rc.to))rc.to=today; if(rc.from>rc.to)[rc.from,rc.to]=[rc.to,rc.from];
  if(rc.camera&&!state.cameras.some(c=>c.id===rc.camera))rc.camera='';
  rc.data=null; rcDraw('',true);
  try{const d=await api('/api/recordings?from='+keyDay(rc.from)+'&to='+keyDay(rc.to,1)+(rc.camera?'&camera='+encodeURIComponent(rc.camera):''));
    if(my!==dlgSeq)return;
    d.rows=d.rows||[];d.events=d.events||{};Object.values(d.events).forEach(l=>l.sort((a,b)=>a-b));rc.data=d;rcDraw('')}
  catch(e){if(my!==dlgSeq)return;rcDraw('The recordings could not be listed: '+e.message)}
}
function rcDraw(note,loading){
  stopPosters();
  const d=rc.data,rows=d?rcRows():[],per=100,pages=Math.max(1,Math.ceil(rows.length/per));rc.page=Math.max(0,Math.min(rc.page,pages-1));
  const shown=rows.slice(rc.page*per,rc.page*per+per),today=dayKey(Date.now()/1000),sum=f=>rows.reduce((a,r)=>a+f(r),0);
  const th=(k,w,n)=>'<th'+(n?' class="n"':'')+'><button class="link" data-k="'+k+'" title="Sort by this column">'+w+(rc.sort===k?(rc.down?' ▼':' ▲'):'')+'</button></th>';
  const opt=(v,w,cur)=>'<option value="'+esc(v)+'" '+(v===cur?'selected':'')+'>'+esc(w)+'</option>';
  dlg.innerHTML='<h2>Recordings</h2>'+viewMode('recordings')+'<label>Save as '+exportOptions()+'</label>'+
    '<div class="line"><label>From <input type="date" id="rcFrom" value="'+rc.from+'" max="'+today+'"></label><label>To <input type="date" id="rcTo" value="'+rc.to+'" max="'+today+'"></label>'+
    '<select id="rcCam" title="Which camera">'+opt('','Every camera',rc.camera)+state.cameras.map(c=>opt(c.id,c.name,rc.camera)).join('')+'</select>'+
    '<select id="rcQ" title="Which recording">'+opt('','Full quality and small',rc.quality)+opt('full','Full quality only',rc.quality)+opt('small','Small only',rc.quality)+'</select>'+
    '<select id="rcG" title="How long a stretch each row covers">'+opt('piece','Rows of 10 minutes',rc.group)+opt('hour','Rows of an hour',rc.group)+opt('day','Rows of a day',rc.group)+'</select></div>'+
    (note?'<p class="note">'+esc(note)+'</p>':'')+(d&&d.more?'<p class="note">There is more than can be listed at once, so only the newest is here. Choose fewer days, or one camera.</p>':'')+
    (gridView('recordings')&&shown.length?'<div class="rows cards">'+shown.map((r,i)=>
      '<article data-i="'+i+'">'+poster(i)+'<b>'+esc(camName(r.camera))+'</b><small>'+dayWords(r.start)+' · '+hms(r.start)+' – '+hms(r.end)+'</small>'+
      '<small>'+(r.quality==='full'?'Full':'Small')+' · '+dur(r.len)+(r.len<r.end-r.start-5?' with breaks':'')+' · '+mb(r.bytes)+' · '+r.events+' events</small>'+
      '<div class="act"><button data-a="play">Play</button>'+(r.quality==='full'&&r.end-r.start<=3600?'<button data-a="save">Save</button>':'')+'</div></article>').join('')+'</div>':
    '<div class="rows tbl"><table><thead><tr>'+th('camera','Camera')+th('start','Date')+'<th class="n">From</th><th class="n">To</th>'+th('len','Recorded',1)+th('quality','Quality')+th('bytes','Size',1)+th('events','Events',1)+'<th></th></tr></thead><tbody>'+
    (shown.length?shown.map((r,i)=>'<tr data-i="'+i+'"><td>'+esc(camName(r.camera))+'</td><td>'+dayWords(r.start)+'</td><td class="n">'+hms(r.start)+'</td><td class="n">'+hms(r.end)+'</td>'+
      '<td class="n">'+dur(r.len)+(r.len<r.end-r.start-5?' <small title="The recording stopped and started again in this stretch">with breaks</small>':'')+'</td><td>'+(r.quality==='full'?'Full':'Small')+'</td><td class="n">'+mb(r.bytes)+'</td><td class="n">'+(r.events?r.events.toLocaleString():'')+'</td>'+
      '<td class="act"><button data-a="play" title="Watch this camera from the start of this row">Play</button>'+(r.quality==='full'&&r.end-r.start<=3600?'<button data-a="save" title="Save this stretch as a video file, in full quality">Save</button>':'')+'</td></tr>').join(''):
      '<tr><td colspan="9" style="color:var(--dim)">'+(loading?'<span class="spin"></span> Loading…':d?'Nothing was recorded then.':'')+'</td></tr>')+'</tbody></table></div>')+
    '<div class="line"><span style="color:var(--dim)">'+(rows.length?(rc.page*per+1).toLocaleString()+' to '+Math.min(rows.length,(rc.page+1)*per).toLocaleString()+' of '+rows.length.toLocaleString()+(rows.length==1?' row':' rows')+' · '+dur(sum(r=>r.len))+' recorded · '+mb(sum(r=>r.bytes)):'')+'</span><span class="sp"></span>'+
    (pages>1?'<button id="rcPrev" '+(rc.page?'':'disabled')+'>‹ Previous</button><button id="rcNext" '+(rc.page<pages-1?'':'disabled')+'>Next ›</button>':'')+'<button id="close">Close</button></div>';
  $('#rcFrom').onchange=e=>{rc.from=e.target.value;rc.page=0;recordingsList()}; $('#rcTo').onchange=e=>{rc.to=e.target.value;rc.page=0;recordingsList()};
  $('#rcCam').onchange=e=>{rc.camera=e.target.value;rc.page=0;recordingsList()};
  $('#rcQ').onchange=e=>{rc.quality=e.target.value;rc.page=0;rcDraw(note)}; $('#rcG').onchange=e=>{rc.group=e.target.value;rc.page=0;rcDraw(note)};
  dlg.querySelectorAll('th button').forEach(b=>b.onclick=()=>{const k=b.dataset.k;if(rc.sort===k)rc.down=!rc.down;else{rc.sort=k;rc.down=k!=='camera'&&k!=='quality'}rc.page=0;rcDraw(note)});
  if($('#rcPrev')){$('#rcPrev').onclick=()=>{rc.page--;rcDraw(note)};$('#rcNext').onclick=()=>{rc.page++;rcDraw(note)}}
  setupPosters('recordings',shown,()=>rcDraw(note,loading));
  dlg.querySelectorAll('.act button').forEach(b=>b.onclick=()=>{const r=shown[b.closest('[data-i]').dataset.i];
    if(b.dataset.a==='save'){saveClip(b,'/export/'+encodeURIComponent(r.camera)+'.mp4?from='+r.start+'&to='+r.end);return}
    dlg.close();const c=state.cameras.find(c=>c.id===r.camera);if(c)bigCam=c;goTo(r.start+0.5)});
  $('#close').onclick=()=>dlg.close();
}
// ---- what the cameras saw
// The server's own detector, in Settings under "Movement and objects": the switch, how it is doing, and the cameras.
let rcTimer=0;
function recogniseSection(d){
  const c=d.recognise||{},n=(c.looked||0).toLocaleString();
  const did=c.looked?' '+n+' pictures looked at, '+c.ms+' ms each on average'+(c.dropped?', '+c.dropped.toLocaleString()+' passed over because it was busy':'')+(c.still?', '+c.still.toLocaleString()+' times a thing was left unsaid because it was still where it was':'')+'.':'';
  const st=!c.on?'Off.':c.state==='fetching'?'Fetching the detector and getting it ready…':c.state==='ready'?(d.on?'Ready.':'Ready, but it only looks at pictures in which something moved: switch "Notice movement" on.')+did+(c.model?' The model is '+esc(c.model)+'.':'')+(c.problem?' The last picture could not be looked at: '+esc(c.problem):''):
    'Off, because: '+esc(c.reason||'it could not be started.')+' Switch it off and on to try again.';
  const sizes=[1,2,3,5,8,10,15,20,30,50];
  return '<div class="field"><span>Recognise people, vehicles and animals</span><label><input type="checkbox" id="rcOn" '+(c.on?'checked':'')+'> '+(c.on?'on':'off')+'</label></div>'+
    '<p id="rcState" style="color:'+(c.on&&c.state==='failed'?'var(--warn)':'var(--dim)')+'">'+st+'</p>'+
    (c.on&&(c.cameras||[]).length?'<div class="rows" style="max-height:30vh">'+c.cameras.map(x=>{const pc=Math.round(x.size*100),all=sizes.includes(pc)?sizes:sizes.concat(pc).sort((a,b)=>a-b);
      return '<div class="row"><label><input type="checkbox" data-rc-cam="'+esc(x.id)+'" '+(x.on?'checked':'')+'> '+esc(x.name)+'</label><span class="sp"></span><select data-rc-size="'+esc(x.id)+'" title="How tall a person, vehicle or animal must be, as a share of the picture\'s height, to count" aria-label="Smallest size for '+esc(x.name)+'" '+(x.on?'':'disabled')+'>'+
        all.map(v=>'<option value="'+v+'" '+(v===pc?'selected':'')+'>at least '+v+'% tall</option>').join('')+'</select></div>'}).join('')+'</div>':'')+
    '<p>Optional, and needs no other program: Camdwell itself tells people, vehicles, cats and dogs apart, on this machine. It looks only at pictures in which something moved, on the cameras ticked here, and marks what it finds on the timeline and in Events as <i>built-in</i>. The first time it is switched on it fetches what it needs (ONNX Runtime and a YOLOX model, a few tens of megabytes) into Camdwell\'s folder.</p>';
}
function goTo(t){mode.rate=1;lookAt(Math.min(t,Date.now()/1000-6))}
const words=e=>{const k=Object.keys(e.labels).sort((a,b)=>e.labels[b]-e.labels[a]);return k.length?k.map(l=>'<span class="tag">'+esc(l)+'</span>').join('')+(e.source&&e.source!=='movement'?'<small class="src">'+esc(e.source)+'</small>':''):'<span class="tag m">movement</span>'};
let evFilter={camera:'',known:false,label:''};
async function eventsList(){
  const my=openDlg(true); dlg.innerHTML='<h2>Events</h2><p><span class="spin"></span> Loading…</p>';
  let d={},r={events:[]}; try{d=state.viewer?{}:await api('/api/detection');r=await api('/api/events?from='+(Date.now()/1000-86400*3)+(evFilter.camera?'&camera='+encodeURIComponent(evFilter.camera):''))}catch(e){if(my!==dlgSeq)return;dlg.innerHTML='<h2>Events</h2><p class="note">Events could not be loaded: '+esc(e.message)+'</p><div class="line"><button id="again">Try Again</button><span class="sp"></span><button id="close">Close</button></div>';$('#again').onclick=eventsList;$('#close').onclick=()=>dlg.close();return}
  if(my!==dlgSeq)return;
  const name=id=>(state.cameras.find(c=>c.id===id)||{}).name||'A camera that was removed';
  const labels=[...new Set(r.events.flatMap(e=>Object.keys(e.labels)))].sort();
  if(!labels.includes(evFilter.label))evFilter.label='';
  const list=r.events.filter(e=>evFilter.label?Object.hasOwn(e.labels,evFilter.label):!evFilter.known||Object.keys(e.labels).length).reverse().slice(0,200);
  const day=t=>{const x=new Date(t*1000),n=new Date();return x.toDateString()===n.toDateString()?'Today':x.toLocaleDateString([], {weekday:'short',day:'numeric',month:'short'})};
  dlg.innerHTML='<h2>Events</h2>'+viewMode('events')+
    (state.viewer?'<p>Events from the last three days.</p>':!d.available?'<p>Camdwell needs FFmpeg to notice movement, and it is not installed on this machine. Install it with <b>sudo apt install ffmpeg</b> and restart Camdwell.</p>':!d.on?'<p>Noticing movement is switched off. Turn it on in Settings.</p>':
     '<p>Movement your cameras saw in the last three days, newest first. Click one to watch it.</p>')+
    '<div class="line"><select id="evCam"><option value="">Every camera</option>'+state.cameras.map(c=>'<option value="'+c.id+'" '+(c.id===evFilter.camera?'selected':'')+'>'+esc(c.name)+'</option>').join('')+'</select>'+
    (labels.length?'<select id="evLabel" aria-label="Detected object"><option value="">All objects</option>'+labels.map(l=>'<option '+(l===evFilter.label?'selected':'')+' value="'+esc(l)+'">'+esc(l)+'</option>').join('')+'</select>':'')+
    (d.detector||(d.recognise&&d.recognise.on)?'<label><input type="checkbox" id="evKnown" '+(evFilter.known?'checked':'')+'> Only when something was recognised</label>':'')+'</div>'+
    '<div class="rows '+(gridView('events')?'cards':'')+'" style="max-height:56vh">'+(list.length?list.map((e,i)=>'<div role="button" tabindex="0" class="ev" data-i="'+i+'">'+(gridView('events')?poster(i):e.picture?'<img loading="lazy" alt="" src="/event/'+e.id+'.jpg">':'<span class="noimg"></span>')+
      '<span><b>'+esc(name(e.camera))+'</b><small>'+day(e.start)+' '+hms(e.start)+' · '+Math.max(1,Math.round(e.end-e.start))+' s</small><span>'+words(e)+'</span></span></div>').join(''):'<div class="row"><span style="color:var(--dim)">Nothing yet.</span></div>')+'</div>'+
    '<div class="line"><span class="sp"></span><button id="close">Close</button></div>';
  if($('#evLabel'))$('#evLabel').onchange=e=>{evFilter.label=e.target.value;eventsList()};
  $('#evCam').onchange=e=>{evFilter.camera=e.target.value;eventsList()}; if($('#evKnown'))$('#evKnown').onchange=e=>{evFilter.known=e.target.checked;eventsList()};
  setupPosters('events',list,eventsList);
  dlg.querySelectorAll('.ev').forEach(x=>x.onkeydown=e=>{if(e.key==='Enter'||e.key===' '){e.preventDefault();x.click()}});
  dlg.querySelectorAll('.ev').forEach(x=>x.onclick=()=>{const e=list[x.dataset.i];dlg.close();const c=state.cameras.find(c=>c.id===e.camera);if(c)bigCam=c;goTo(e.start-3)});
  $('#close').onclick=()=>dlg.close();
}

function cameraMovement(cam){
  openDlg();
  dlg.innerHTML='<h2>Movement on '+esc(cam.name)+'</h2><p>A camera that looks at a road, a flag or a busy tree fills the Events list with things you do not care about. Give it a setting of its own.</p>'+
    '<div class="field"><span>Notice</span><select id="cmv"><option value="">The same as the other cameras</option><option value="low">Only large movement</option><option value="medium">Normal</option><option value="high">Small movement too</option><option value="off">Nothing: leave this camera out</option></select></div>'+
    '<div class="note" id="cmNote"></div><div class="line"><span class="sp"></span><button id="close">Done</button></div>';
  $('#cmv').value=cam.detect||''; $('#cmv').onchange=async e=>{try{await api('/api/camera-detect',{id:cam.id,level:e.target.value});cam.detect=e.target.value;$('#cmNote').textContent=''}catch(x){$('#cmNote').textContent='Not saved: '+x.message;e.target.value=cam.detect||''}};
  $('#close').onclick=()=>{dlg.close();refresh()};
}

// ---- turning and zooming
let ptzRelease=null;
async function ptzControls(cam){
  ptzRelease&&ptzRelease(); ptzRelease=null;
  const box=$('#bigCtl'); box.innerHTML='';
  const fresh=async()=>{await refresh();const c=state.cameras.find(x=>x.id===cam.id);if(c&&bigCam&&bigCam.id===c.id){bigCam=c;ptzControls(c)}};
  // a camera on a recorder's own input has no address to be turned at: the recorder can pass the commands on
  if(!cam.ptz){if(cam.ptzRecorderCan&&!mode.past){box.innerHTML='<button id="ptzAdd" title="For a camera that can move and is wired to the recorder. The recorder passes the commands on.">Add Turn and Zoom…</button> <span id="ptzNote" style="color:var(--warn)"></span>';
    $('#ptzAdd').onclick=async()=>{$('#ptzAdd').disabled=true;try{await api('/api/ptz-setup',{id:cam.id,recorder:true});await fresh()}catch(e){$('#ptzNote').textContent=e.message;$('#ptzAdd').disabled=false}}}
    return}
  if(mode.past){box.innerHTML='<span style="color:var(--dim)">Press Live to turn and zoom this camera.</span>';return}
  box.innerHTML='<div class="pad" role="group" aria-label="Turn the camera"><span></span><button data-m="0,0.5,0" aria-label="Turn up" title="Turn up">▲</button><span></span><button data-m="-0.5,0,0" aria-label="Turn left" title="Turn left">◀</button><span></span><button data-m="0.5,0,0" aria-label="Turn right" title="Turn right">▶</button><span></span><button data-m="0,-0.5,0" aria-label="Turn down" title="Turn down">▼</button><span></span></div>'+
    '<div class="zoom" role="group" aria-label="Zoom"><button data-m="0,0,0.5" title="Zoom in" aria-label="Zoom in">＋</button><button data-m="0,0,-0.5" title="Zoom out" aria-label="Zoom out">－</button></div><select id="views" style="display:none" aria-label="Saved views"><option value="">Saved views…</option></select>'+(cam.ptzRecorder?' <button id="ptzOff" title="Take the turn and zoom buttons away from this camera" style="opacity:.7">Remove Turn and Zoom</button>':'')+' <span id="ptzNote" style="color:var(--warn)"></span>';
  if(cam.ptzRecorder)$('#ptzOff').onclick=async()=>{if(!confirm('Take turn and zoom away from '+cam.name+'? The camera itself is not changed.'))return;try{await api('/api/ptz-setup',{id:cam.id,address:''});await fresh()}catch(e){$('#ptzNote').textContent=e.message}};
  const note=m=>{$('#ptzNote').textContent=m};
  // Orders go to the server one after the other, each waiting for the one before: a stop must never overtake the move it ends.
  // While a button is held the move is sent again every three seconds, because the camera stops by itself after five.
  let line=Promise.resolve(),held=null;
  const send=body=>line=line.then(()=>api('/api/ptz',body)).then(()=>note(''),e=>note(e.message));
  const release=()=>{if(!held)return;clearInterval(held.again);held=null;send({id:cam.id,stop:true})};
  ptzRelease=release;
  box.querySelectorAll('[data-m]').forEach(b=>{const [pan,tilt,zoom]=b.dataset.m.split(',').map(Number);
    const press=()=>{if(held)release();const order={id:cam.id,pan,tilt,zoom};held={b};send(order);held.again=setInterval(()=>send(order),3000)};
    const mine=()=>held&&held.b===b;
    b.onpointerdown=e=>{e.preventDefault();b.setPointerCapture(e.pointerId);press()};
    b.onpointerup=()=>mine()&&release();b.onpointercancel=()=>mine()&&release();b.onlostpointercapture=()=>mine()&&release();
    // from the keyboard: the turn lasts while Enter or Space is down
    b.onkeydown=e=>{if(e.key==='Enter'||e.key===' '){e.preventDefault();if(!e.repeat)press()}};
    b.onkeyup=e=>{if(e.key==='Enter'||e.key===' ')mine()&&release()};b.onblur=()=>mine()&&release()});
  // the list is found before the wait: if the controls are drawn again meanwhile, the answer goes to the list it was asked for
  try{const s=$('#views');const r=await api('/api/ptz?id='+cam.id);if(r.presets.length){s.style.display='';for(const p of r.presets){const o=document.createElement('option');o.value=p.id;o.textContent=p.name;s.append(o)}
    s.onchange=()=>{if(s.value)send({id:cam.id,preset:s.value});s.value=''}}}catch(e){}
}

// ---- settings
const gb=b=>{const g=b/1e9;return g>=1000?(g/1000).toFixed(1)+' TB':g>=10?g.toFixed(0)+' GB':g.toFixed(1)+' GB'};
function verdict(r){
  if(!r.available)return['This folder cannot be used right now (is its disk connected?), so nothing is being recorded.',true];
  if(r.perDay<=0)return['Measuring how much your cameras send. An estimate appears after about a minute of recording.',false];
  const need=r.perDay*r.days, room=r.freeBytes+r.usedBytes-r.reserve, line='Your cameras record about '+gb(r.perDay)+' a day, so '+r.days+(r.days==1?' day':' days')+' needs about '+gb(need)+'. ';
  if(room>=need)return[line+'This disk has room for that ('+gb(r.freeBytes)+' free).',false];
  const fits=Math.max(room/r.perDay,0);return[line+'This disk only has room for about '+(fits<1?(Math.round(fits*24)==1?'1 hour':Math.round(fits*24)+' hours'):fits.toFixed(1)+' days')+'. Camdwell will keep as much as fits and delete the oldest video first.',true]}
const ago=t=>{if(!t)return'not yet';const s=Math.max(0,Date.now()/1000-t);return s<90?Math.round(s)+' s ago':s<5400?Math.round(s/60)+' min ago':s<172800?Math.round(s/3600)+' h ago':Math.round(s/86400)+' days ago'};
const camName=id=>{const c=((state&&state.cameras)||[]).find(c=>c.id===id);return c?c.name:'A camera that was removed'};
// How each camera's saving is going: one line when all is well, a line per camera that is losing video or being refused.
function continuity(h){
  return [h.pauses?'Arrival pauses over 1 s: '+h.pauses+' (longest '+h.longestPause.toFixed(2)+' s)':'',
          h.hevcBreaks?'HEVC interruptions: '+h.hevcBreaks+' (playback resumes at the next keyframe)':'',
          h.sourceJumps?'Camera time jumps over 1 s: '+h.sourceJumps:'',
          h.shortFiles?'Files under 1 s: '+h.shortFiles:''].filter(Boolean).join('<br>')
}
function healthBlock(list,stale){
  const bad=list.filter(h=>continuity(h)||h.dropped>0||h.errors>0||(!h.scheduled&&stale&&h.lastWrite&&Date.now()/1000-h.lastWrite>stale));
  if(!list.length)return'';
  if(!bad.length)return'<p>No dropped frames or write errors reported.</p>';
  return'<div class="rows">'+bad.map(h=>'<div class="row"><div>'+esc(h.name||camName(h.camera))+'<small>last saved '+ago(h.lastWrite)+'</small></div><div class="st bad">'+
    (h.dropped?h.dropped.toLocaleString()+' pictures let go (the disk was too slow)':'')+(h.dropped&&h.errors?'<br>':'')+
    (h.errors?h.errors.toLocaleString()+(h.errors==1?' save':' saves')+' refused'+(h.lastError?': '+esc(h.lastError):'')+(h.lastErrorAt?' ('+ago(h.lastErrorAt)+')':''):'')+
    (continuity(h)?'<br>'+continuity(h):'')+
    (!continuity(h)&&!h.dropped&&!h.errors?'nothing saved for '+ago(h.lastWrite).replace(' ago',''):'')+'</div></div>').join('')+'</div>'}
// a list of days to choose from, with the value in use added when it is not one of them (it can be set through the API)
const dayOpts=(list,cur)=>(cur&&!list.includes(+cur)?[...list,+cur].sort((a,b)=>a-b):list).map(d=>'<option value="'+d+'" '+(d==cur?'selected':'')+'>'+d+(d==1?' day':' days')+'</option>').join('');
function fullSection(f,note,typed){
  const cams=(state&&state.cameras)||[], chosen=new Map((f.cameras||[]).map(c=>[c.id,c]));
  let h='<h3>Full-quality recording</h3><p>Keeps each chosen camera\'s best picture, with its sound, as ordinary video files that any player opens: one file every ten minutes, in a folder per camera and day. It takes a second connection to each camera chosen. Choose a folder on a disk or network share that is already connected: Camdwell never makes one in place of a share that is missing.</p>'+
    '<div class="field"><span>Record to</span><input type="text" id="fullPath" placeholder="/mnt/recordings" value="'+esc(typed!=null?typed:(f.path||''))+'" style="flex:1"><button id="fullUse">Use This Folder</button>'+(f.on?'<button id="fullOff">Turn Off</button>':'')+'</div>'+
    (note?'<div class="note" id="fullNote">'+esc(note)+'</div>':'');
  if(!f.on)return h+'<p>Off.</p>';
  if(f.sameDisk)h+='<p style="color:var(--warn)">This folder is on the same disk as Camdwell itself. If you meant a network share or another disk, it is not connected: switch this off, connect it, and choose the folder again.</p>';
  if(f.notice)h+='<p style="color:var(--warn)">'+esc(f.notice)+'</p>';
  else if(f.available===false)h+='<p style="color:var(--warn)">Looking for the folder…</p>';
  h+='<div class="field"><span>Keep for</span><select id="fullDays">'+dayOpts([1,2,3,5,7,14,30,60,90],f.days)+'</select><span style="color:var(--dim)">unless a camera below says otherwise</span></div>';
  if(f.totalBytes)h+='<div class="field"><span>Disk</span><b>'+gb(f.usedBytes||0)+'</b> recorded, '+gb(f.freeBytes||0)+' free of '+gb(f.totalBytes)+'</div>';
  h+='<div class="rows">'+(cams.length?cams.map(c=>{const x=chosen.get(c.id);
    const st=!x?'':x.errors||x.dropped||continuity(x)?'<div class="st bad">'+esc(x.status)+(continuity(x)?'<br>'+continuity(x):'')+(x.dropped?'<br>'+x.dropped.toLocaleString()+' pictures let go':'')+(x.errors?'<br>'+x.errors+' saves refused'+(x.lastError?': '+esc(x.lastError):''):'')+'</div>':
      '<div class="st '+(x.status==='Recording'?'ok':['Scheduled off','Waiting for event'].includes(x.status)?'':'bad')+'">'+esc(x.status)+(x.files?'<br>'+x.files+(x.files==1?' file, ':' files, ')+gb(x.bytes||0)+(x.oldest?', from '+new Date(x.oldest*1000).toLocaleString([], {weekday:'short',hour:'2-digit',minute:'2-digit'}):''):'')+'</div>';
    const keep=x?'<select data-keep="'+esc(c.id)+'" title="How long this camera\'s video is kept"><option value="">Standard</option>'+dayOpts([1,2,3,5,7,14,30,60,90],x.days)+'</select>':'';
    return'<label class="row"><input type="checkbox" data-full="'+esc(c.id)+'" '+(x?'checked':'')+'><div>'+esc(c.name)+'<small>'+esc([c.maker,c.ip].filter(Boolean).join(' · '))+'</small></div>'+keep+st+'</label>'}).join(''):'<div class="row">No cameras yet.</div>')+'</div>';
  return h}
// Detections from outside: a rule per camera and label, each with the address another program calls.
function hookSection(k,note){
  const cams=(state&&state.cameras)||[], rules=k.rules||[], base=location.origin+(k.path||'');
  let h='<h3>Detections from outside</h3><p>Another program that recognises people, vehicles and animals (a tracker) can mark them on Camdwell\'s timeline, with a picture, by calling a rule\'s address. The address works the way Surveillance Station\'s webhooks do. Send its key as <b>Authorization: Bearer …</b> where possible; copied addresses omit the key. Legacy query-key URLs still work, so redact query strings from proxy logs.</p>'+
    '<div class="field"><span>New rule</span><select id="hkCam">'+cams.map(c=>'<option value="'+esc(c.id)+'">'+esc(c.name)+'</option>').join('')+'</select>'+
    '<input type="text" id="hkLabel" list="hkLabels" placeholder="person" style="width:9em"><datalist id="hkLabels"><option>person<option>vehicle<option>cat<option>dog</datalist><button id="hkAdd"'+(cams.length?'':' disabled')+'>Add</button></div>'+
    (note?'<div class="note" id="hkNote">'+esc(note)+'</div>':'');
  if(rules.length)h+='<div class="rows">'+rules.map(r=>{const c=cams.find(c=>c.id===r.camera);
    return'<div class="row" style="flex-wrap:wrap"><div style="min-width:12em">'+esc(r.name)+'<small>'+esc(c?c.name:'A camera that was removed')+' · '+esc(r.label)+(r.schedule?' · on a schedule':'')+' · fired '+(r.fired||0)+'×</small></div>'+
      '<label><input type="checkbox" data-hk-on="'+esc(r.id)+'" '+(r.on?'checked':'')+'> on</label>'+
      '<label><input type="checkbox" data-hk-pic="'+esc(r.id)+'" '+(r.snapshot?'checked':'')+'> picture</label>'+
      '<input type="text" data-hk-hook="'+esc(r.id)+'" placeholder="Also tell http://…" value="'+esc(r.webhook||'')+'" style="flex:1;min-width:10em">'+
      '<button data-hk-copy="'+esc(base)+'">Copy Address</button><button data-hk-copy="'+esc('Bearer '+r.token)+'">Copy Bearer Value</button><button data-hk-new="'+esc(r.id)+'">New Address</button><button data-hk-del="'+esc(r.id)+'">Delete</button></div>'}).join('')+'</div>';
  if(rules.length&&k.zone)h+='<p>Schedules follow this server\'s clock, in its time zone: '+esc(k.zone)+'.</p>';
  const hist=(k.history||[]).slice(0,8);
  if(hist.length)h+='<p>Lately: '+hist.map(x=>esc(new Date(x.time*1000).toLocaleTimeString([], {hour:'2-digit',minute:'2-digit'})+' '+x.name+': '+x.what)).join(' · ')+'</p>';
  return h}
// The library of those pictures, kept for a time of its own: how long and how much, and the newest few.
function snapSection(p,note){
  if(!p)return'';
  const used=p.usedBytes<1e8?Math.round(p.usedBytes/1e6)+' MB':gb(p.usedBytes), gbs=[0.5,1,2,5,10,20,50,100];
  const list=(p.snapshots||[]).slice(0,snapN);
  return'<h3>Snapshots</h3><p>A copy of each picture a rule makes is kept here after its event has gone from the timeline, for as long as chosen and up to the size chosen, whichever comes first. The oldest go first.</p>'+
    '<div class="field"><span>Keep for</span><select id="snDays">'+dayOpts([1,3,7,14,30,60,90,180,365],p.days)+'</select><select id="snGB" title="The most they may take">'+
    (gbs.includes(+p.gb)?gbs:[...gbs,+p.gb].sort((a,b)=>a-b)).map(g=>'<option value="'+g+'" '+(g==p.gb?'selected':'')+'>up to '+g+' GB</option>').join('')+'</select></div>'+
    (note?'<div class="note" id="snNote">'+esc(note)+'</div>':'')+
    '<p>'+esc(p.count.toLocaleString()+(p.count==1?' picture, ':' pictures, ')+used)+'</p>'+
    (list.length?'<div style="display:flex;flex-wrap:wrap;gap:6px">'+list.map(x=>'<a href="/snapshot/'+esc(encodeURIComponent(x.id))+'.jpg" target="_blank" rel="noopener" title="'+
      esc(camName(x.camera)+' · '+x.label+' · '+new Date(x.time*1000).toLocaleString())+'"><img src="/snapshot/'+esc(encodeURIComponent(x.id))+'.jpg" loading="lazy" alt="'+esc(x.label)+'" style="width:128px;height:72px;object-fit:cover;border-radius:6px;background:#000"></a>').join('')+'</div>':'')+
    (p.count>list.length&&list.length?'<p>The newest '+list.length+' are shown. <button id="snMore">Show More</button></p>':'')}
let snapN=12;
// `mine` is the dialog number of a call that draws the same dialog again after a change: it is dropped when another dialog has been opened since.
// Pin links to the camera host. Never forward credentials, paths, tokens or the recorder referrer.
function deviceLink(ip,address,recorder){
  if(!ip||state.viewer||!/^[a-z0-9.-]+$/i.test(ip)&&!/^\[?[a-f0-9:]+\]?$/i.test(ip))return '';
  try{
    const host=ip.includes(':')&&!ip.startsWith('[')?'['+ip+']':ip;
    const base=new URL('https://'+host+'/');
    if(base.hostname.toLowerCase()!==host.toLowerCase())return '';
    if(address){
      const service=new URL(address);
      if(service.hostname===base.hostname&&['http:','https:'].includes(service.protocol)){
        base.protocol=service.protocol;base.port=service.port
      }
    }
    return '<a style="color:var(--text);text-decoration:underline;display:inline-block;padding:5px 0" href="'+esc(base.href)+'" target="_blank" rel="noopener noreferrer" referrerpolicy="no-referrer">Open '+(recorder?'recorder':'camera')+' ↗</a>'
  }catch{return ''}
}
async function clients(){
  const my=openDlg();
  dlg.innerHTML='<h2>API &amp; MCP access</h2><p>Each token reads camera names and status, recent events and recording times for all cameras. It cannot play video, change settings or control a camera.</p>'+
    '<p>Use HTTPS or localhost. Keep tokens in your client’s secret store.</p><p>MCP endpoint<br><code style="overflow-wrap:anywhere">'+esc(location.origin)+'/mcp</code></p>'+
    '<div class="field" style="flex-wrap:wrap"><input id="clientName" maxlength="48" aria-label="Client name" placeholder="Client name"><select id="clientDays" aria-label="Expiry">'+[1,7,30,90].map(n=>'<option value="'+n+'">'+n+(n===1?' day':' days')+'</option>').join('')+'</select><button id="issue">Create token</button></div>'+
    '<div id="clientKey" hidden><p>Copy once before closing. Use the Bearer authorization header.</p><input type="password" readonly autocomplete="off" id="secretOnce" aria-label="New token"> <button id="copyClient">Copy</button></div>'+
    '<p id="clientMessage" role="status"></p><div id="clientRows"></div><button id="clientsBack">Back</button>';
  const field=$('#secretOnce'), message=$('#clientMessage');
  function clear(){field.value='';field.parentNode.hidden=true}
  dlg.addEventListener('close',clear,{once:true});
  $('#clientsBack').onclick=()=>{clear();settings()};
  $('#copyClient').onclick=async()=>{try{await navigator.clipboard.writeText(field.value);message.textContent='Copied. Store securely.'}catch{message.textContent='Use a secure connection to copy.'}};
  async function update(body){
    const issue=$('#issue');issue.disabled=true;clear();
    try{
      const x=await api('/api/clients',body);
      if(my!==dlgSeq||!dlg.open)return;
      if(x.token){field.value=x.token;field.parentNode.hidden=false}
      message.textContent=x.clients.length?'Active tokens':'No active tokens';
      $('#clientRows').innerHTML=x.clients.map(c=>'<div class="row"><span style="overflow-wrap:anywhere">'+esc(c.name)+'<small>Expires '+esc(new Date(c.expires*1000).toLocaleString())+'</small></span><button data-revoke="'+esc(c.id)+'">Revoke</button></div>').join('');
      dlg.querySelectorAll('[data-revoke]').forEach(el=>el.onclick=()=>{if(confirm('Revoke this token now?'))update({revoke:el.dataset.revoke})})
    }catch(e){message.textContent=e.message}
    finally{issue.disabled=false}
  }
  $('#issue').onclick=()=>update({name:$('#clientName').value.trim(),days:+$('#clientDays').value});
  await update()
}
async function homeSetup(){
  const my=openDlg();
  dlg.innerHTML='<h2>Home Assistant</h2><p>Send motion, external detections and recorder health changes to an automation. This shares camera names and event details, without video or camera logins.</p>'+
    '<ol><li>In Home Assistant, create an automation with a Webhook trigger. Allow POST and keep local access only.</li><li>Use the push notification setup below or add your own action. Save the automation.</li><li>Copy the generated webhook URL here. Use HTTPS when available. Only use HTTP on a trusted local network.</li></ol>'+
    '<details id="phonePush"><summary style="cursor:pointer;padding:12px 0">Push notifications on your phone</summary>'+
    '<p>Sign in to the Home Assistant Companion app and allow notifications. In Home Assistant, find your phone under Developer Tools → Actions. Enter its notify.mobile_app name below.</p>'+
    '<input style="width:100%" id="pushTarget" aria-label="Phone notification action" placeholder="notify.mobile_app_my_iphone" autocomplete="off">'+
    '<p><label><input type="checkbox" id="pushMotion"> Motion</label> <label><input type="checkbox" id="pushDetection" checked> Detections</label> <label><input type="checkbox" id="pushHealth" checked> Recorder alerts and recovery</label></p>'+
    '<label><input type="checkbox" id="pushDetail"> Include camera names and labels on the lock screen</label>'+
    '<p>Add a Choose action to the webhook automation. Open that action’s menu, select Edit in YAML and replace its contents with the generated action. Save it, then send a test. Tests always notify.</p>'+
    '<textarea id="pushYaml" readonly rows="5" style="width:100%" aria-label="Notification YAML"></textarea><button id="copyPush">Copy action</button><span id="copyNote" role="status"></span></details>'+
    '<label>Webhook URL <input id="haLink" type="password" autocomplete="off" style="width:100%" placeholder="Paste private URL"></label>'+
    '<div class="line"><button class="primary" id="haSave">Connect</button><button id="haTest" disabled>Send test</button><button id="haOff" disabled>Disconnect</button></div>'+
    '<p id="haState" role="status"></p><p>Test messages can run your automation. Confirm the result in Home Assistant under Traces.</p><button id="haBack">Back</button>';
  const yaml=$('#pushYaml');
  function pushAction(){
    const target=$('#pushTarget').value.trim(), kinds=['test'];
    if($('#pushMotion').checked)kinds.push('motion');
    if($('#pushDetection').checked)kinds.push('detection');
    if($('#pushHealth').checked)kinds.push('raised','cleared');
    $('#copyNote').textContent='';
    const valid=/^notify\.mobile_app_[a-z0-9_]+$/.test(target);
    $('#copyPush').disabled=!valid;
    const detail=$('#pushDetail').checked?"{{ trigger.json.camera | default('') }} {{ trigger.json.label | default('') }}":'';
    yaml.value=valid?[
      'choose:',
      '  - conditions:',
      '      - condition: template',
      '        value_template: >-',
      '          {{ trigger.json is defined and trigger.json.source | default("") == "camdwell" and trigger.json.kind | default("") in '+JSON.stringify(kinds)+' }}',
      '    sequence:',
      '      - action: '+target,
      '        data:',
      '          title: Camdwell',
      '          message: >-',
      '            {{ {"test":"Test notification","motion":"Motion detected","detection":"Detection received","raised":"Recorder alert","cleared":"Recorder recovered"}[trigger.json.kind] }} '+detail
    ].join('\n'):'Enter a valid phone action to generate the YAML.';
  }
  $('#phonePush').oninput=pushAction;pushAction();
  $('#copyPush').onclick=async()=>{try{await navigator.clipboard.writeText(yaml.value);$('#copyNote').textContent=' Copied'}catch{yaml.select();$('#copyNote').textContent=' Copy the selected text manually.'}};
  $('#haBack').onclick=()=>settings();
  async function run(body){
    if(my!==dlgSeq)return;
    $('#haSave').disabled=$('#haTest').disabled=$('#haOff').disabled=true;
    try{
      const x=await api('/api/home-assistant',body);
      if(my!==dlgSeq)return;
      $('#haState').textContent=x.configured?'Webhook saved. '+x.status:'Disconnected';
      $('#haTest').disabled=$('#haOff').disabled=!x.configured;
      $('#haSave').textContent=x.configured?'Replace URL':'Connect';
      if(body)$('#haLink').value='';
      if(x.status==='Sending…')setTimeout(()=>{if(dlg.open&&my===dlgSeq)run()},900)
    }catch(e){if(my===dlgSeq)$('#haState').textContent=e.message}
    finally{if(my===dlgSeq)$('#haSave').disabled=false}
  }
  $('#haSave').onclick=()=>run({action:'save',address:$('#haLink').value.trim()});
  $('#haTest').onclick=()=>run({action:'test'});
  $('#haOff').onclick=()=>{if(confirm('Stop sending events to Home Assistant?'))run({action:'disconnect'})};
  await run()
}
async function recordPlan(){
  const my=openDlg(true), cams=state.cameras.filter(c=>!c.liveOnly);
  dlg.innerHTML='<h2>Recording plans</h2><p>Loading…</p>';
  let data;
  try{data=await api('/api/record-plan')}catch(e){if(my===dlgSeq)dlg.innerHTML='<p>'+esc(e.message)+'</p><button onclick="this.closest(\'dialog\').close()">Close</button>';return}
  if(my!==dlgSeq)return;
  if(!cams.length){dlg.innerHTML='<p>Add a recording camera first.</p><button onclick="this.closest(\'dialog\').close()">Close</button>';return}
  const days=['Mon','Tue','Wed','Thu','Fri','Sat','Sun'], time=i=>String(Math.floor(i/2)).padStart(2,'0')+(i%2?':30':':00');
  const options=Array.from({length:49},(_,i)=>'<option value="'+i+'">'+time(i)+'</option>').join('');
  dlg.innerHTML='<h2>Recording plans</h2><label>Camera <select id="planCam" style="max-width:100%">'+cams.map(c=>'<option value="'+esc(c.id)+'">'+esc(c.name)+'</option>').join('')+'</select></label> <span id="cameraLink"></span>'+
    '<p>Applies to both recording qualities where enabled. Times use the server clock ('+esc(data.zone)+'). Live viewing and event snapshots continue during off hours.</p>'+
    '<h3>When should this camera record?</h3><div class="field" style="flex-wrap:wrap"><select id="preset" aria-label="Recording plan"><option value="c">Always record</option><option value="e">Events only</option><option value="custom">Custom schedule</option></select></div><p id="planHelp"></p><p id="readyPlan" style="color:var(--warn)"></p>'+
    '<div id="customPlan"><div id="planDays">'+days.map(d=>'<label><input type="checkbox" checked>'+d+' </label>').join('')+'</div>'+
    '<div class="field" style="flex-wrap:wrap"><select aria-label="From" id="planFrom">'+options+'</select> to <select aria-label="Until" id="planTo">'+options+'</select>'+
    '<select aria-label="Recording mode" id="planMode"><option value="c">Continuous</option><option value="e">Events</option><option value="-">Off</option></select><button id="paintPlan">Apply range</button></div>'+
    '<p>Split overnight ranges at midnight. Blue means continuous, amber means events and grey means off.</p><div id="planWeek"></div></div>'+
    '<details id="eventTiming"><summary style="cursor:pointer;padding:12px 0">Adjust event timing</summary><p>A recording starts at a full frame, so it may begin a little earlier and end a little later than this. With a very high bitrate it may begin later.</p>'+
    '<label>Seconds before <input id="preSec" type="number" min="0" max="15" style="width:5em"></label> <label>After <input id="postSec" type="number" min="1" max="120" style="width:5em"></label>'+
    '</details><details id="zonesBox"><summary style="cursor:pointer;padding:12px 0">Choose where to detect motion <span id="zoneTotal"></span></summary><p>Tap 3–20 points around each area, then add it. With a keyboard, move the marker with the arrow keys and press Enter for each point. No zones means the whole image. Zones only filter local motion. They do not hide footage or limit incoming hooks.</p>'+
    '<svg id="areaMap" tabindex="0" role="application" aria-label="Motion area. Arrow keys move the marker, Enter adds a point, Backspace removes the last one." aria-describedby="areaCount" viewBox="0 0 1000 562" style="display:block;width:100%;background:#161922;cursor:crosshair"><image width="1000" height="562" preserveAspectRatio="none"/><g/></svg><p id="areaCount" role="status"></p>'+
    '<button id="undoPoint">Undo point</button> <button id="addArea">Add zone</button> <button id="undoArea">Remove last zone</button></details>'+
    '<p class="note" id="planNote" role="status"></p><div class="line"><button id="planBack">Back</button><button class="primary" id="savePlan">Save plan</button></div>';
  let week,zones,points,id,dirty=false,spot=[.5,.5],keys=false;
  const note=t=>$('#planNote').textContent=t, change=()=>{dirty=true;note('Unsaved changes')};
  function draw(){
    $('#areaMap g').innerHTML=zones.concat([points]).map((poly,i)=>{
      const coords=poly.map(([x,y])=>[x*1000,y*562]), color=i===zones.length?'#ffc35a':'#48def5';
      return '<polygon fill="'+color+'" fill-opacity=".22" stroke="'+color+'" stroke-width="4" points="'+coords.join(' ')+'"/>'+coords.map(([x,y])=>'<circle cx="'+x+'" cy="'+y+'" r="7" fill="'+color+'"/>').join('')
    }).join('')+(keys?'<path stroke="#fff" stroke-width="3" d="M'+(spot[0]*1000-18)+' '+spot[1]*562+'h36M'+spot[0]*1000+' '+(spot[1]*562-18)+'v36"/>':'');
    $('#zoneTotal').textContent=zones.length?'('+zones.length+')':'(whole picture)';
    $('#areaCount').textContent=zones.length+' / 8 zones · '+points.length+' points selected'+(keys?' · marker '+Math.round(spot[0]*100)+'% across, '+Math.round(spot[1]*100)+'% down':'');
  }
  function explain(){
    const pick=$('#preset').value, events=week.includes('e'), ready=data.triggers.includes(id);
    $('#customPlan').hidden=pick!=='custom';
    $('#eventTiming').hidden=!events;
    $('#planHelp').textContent=pick==='c'?'Keep video all day, every day. A good starting point.':pick==='e'?'Save space by keeping video only around motion or incoming alerts.':'Choose days and hours, then apply a range. Repeat to build your week.';
    $('#readyPlan').textContent=!data.enabled.includes(id)?'Recording is disabled. Enable recording in Settings first.':events&&!ready?'No event source. Turn on movement detection or set up an incoming hook first.':week.every(m=>m==='-')?'This turns off recording for the entire week.':'';
    $('#savePlan').disabled=events&&!ready
  }
  function preview(){
    explain();
    $('#planWeek').innerHTML=days.map((day,i)=>{
      const row=week.slice(i*48,i*48+48), labels=[];
      for(let a=0,b;a<48;a=b){b=a+1;while(b<48&&row[b]===row[a])b++;labels.push(time(a)+'–'+time(b)+' '+({c:'continuous',e:'events','-':'off'})[row[a]])}
      return '<div style="display:flex;align-items:center;margin-top:4px"><b style="width:3em">'+day+'</b>'+row.map((m,j)=>'<span title="'+time(j)+'" style="flex:1;height:12px;background:'+({c:'#498ce5',e:'#fbb446','-':'#696d73'})[m]+'"></span>').join('')+'</div><small>'+labels.join(', ')+'</small>'
    }).join('')
  }
  function loadPlan(){
    id=$('#planCam').value;
    const cam=cams.find(c=>c.id===id);$('#cameraLink').innerHTML=deviceLink(cam.ip,data.web?.[id],cam.recorder===cam.ip);
    const plan=data.plans[id]||{week:'c'.repeat(336),before:5,after:20,zones:[]};
    week=plan.week.split('');zones=plan.zones.slice();points=[];dirty=false;note('');
    $('#preSec').value=plan.before;$('#postSec').value=plan.after;$('#planTo').value=48;$('#planFrom').value=0;
    $('#preset').value=week.every(m=>m==='c')?'c':week.every(m=>m==='e')?'e':'custom';
    $('#zonesBox').open=false;$('#areaMap image').removeAttribute('href');
    $('#zonesBox').ontoggle=()=>{if($('#zonesBox').open)$('#areaMap image').setAttribute('href','/still/'+encodeURIComponent(id)+'.jpg')};
    preview();draw()
  }
  $('#preset').onchange=e=>{if(e.target.value!=='custom'){week.fill(e.target.value);change()}preview()};
  $('#planCam').onchange=e=>{if(dirty&&!confirm('Discard unsaved changes?'))e.target.value=id;else loadPlan()};
  dlg.oncancel=e=>{if(dirty&&!confirm('Discard unsaved changes?'))e.preventDefault()};
  $('#planBack').onclick=()=>{if(!dirty||confirm('Discard unsaved changes?'))settings()};
  $('#paintPlan').onclick=()=>{
    const a=+$('#planFrom').value,b=+$('#planTo').value, boxes=[...dlg.querySelectorAll('#planDays input')];
    if(a>=b||!boxes.some(x=>x.checked))return note('Choose days and an end time later than the start.');
    boxes.forEach((x,i)=>{if(x.checked)week.fill($('#planMode').value,i*48+a,i*48+b)});change();preview()
  };
  const addPoint=p=>{
    if(points.length>=20||zones.length>=8)return note('Zone limit reached.');
    points.push(p.map(v=>Math.max(0,Math.min(1,v))));change();draw()
  };
  $('#areaMap').onclick=e=>{
    const p=new DOMPoint(e.clientX,e.clientY).matrixTransform($('#areaMap').getScreenCTM().inverse());
    keys=false;addPoint([p.x/1000,p.y/562])
  };
  $('#areaMap').onkeydown=e=>{
    const step=e.shiftKey?.1:.02,by={ArrowLeft:[-step,0],ArrowRight:[step,0],ArrowUp:[0,-step],ArrowDown:[0,step]}[e.key];
    if(by)spot=spot.map((v,i)=>Math.max(0,Math.min(1,v+by[i])));
    else if(e.key==='Enter'||e.key===' '){e.preventDefault();keys=true;addPoint(spot.slice());return}
    else if(e.key==='Backspace'&&points.length){points.pop();change()}
    else return;
    e.preventDefault();keys=true;draw()
  };
  $('#addArea').onclick=()=>{if(points.length<3)return note('Select at least three points.');zones.push(points);points=[];change();draw()};
  $('#undoPoint').onclick=()=>{points.pop();change();draw()};
  $('#undoArea').onclick=()=>{zones.pop();change();draw()};
  $('#preSec').oninput=$('#postSec').oninput=change;
  $('#savePlan').onclick=async()=>{
    if(points.length)return note('Add the unfinished zone or undo its points.');
    if(['#preSec','#postSec'].some(s=>!$(s).value||!$(s).checkValidity()))return note('Use 0–15 seconds before and 1–120 seconds after.');
    const plan={week:week.join(''),before:+$('#preSec').value,after:+$('#postSec').value,zones:zones.slice()};
    const camera=id;
    for(const el of dlg.querySelectorAll('button,input,select,svg'))el.inert=true;
    try{await api('/api/record-plan',{camera,plan});if(my===dlgSeq){data.plans[camera]=plan;dirty=false;note('Plan saved.')}}
    catch(e){if(my===dlgSeq)note(e.message)}
    finally{if(my===dlgSeq)for(const el of dlg.querySelectorAll('button,input,select,svg'))el.inert=false}
  };
  loadPlan()
}
async function settings(note,where,mine){
  const redraw=mine!==undefined; if(redraw&&mine!==dlgSeq)return;
  const my=redraw?mine:openDlg(), again=(n,w)=>{if(my===dlgSeq)settings(n,w,my)};
  if(!redraw)dlg.innerHTML='<h2>Settings</h2><p><span class="spin"></span> Loading…</p>';
  // all of it is asked for at once; if any part cannot be had, that is said (an unanswered question is not "recording is off")
  const got=await Promise.allSettled([api('/api/recording'),api('/api/detection'),api('/api/full'),api('/api/hooks'),api('/api/snapshots?limit='+snapN),api('/api/alerts'),api('/api/config')]);
  if(my!==dlgSeq)return;
  const bad=got.find(x=>x.status==='rejected');
  if(bad){dlg.innerHTML='<h2>Settings</h2><p class="note">Settings could not be loaded: '+esc(bad.reason&&bad.reason.message||'no answer')+'</p><div class="line"><button id="again">Try Again</button><span class="sp"></span><button id="close">Close</button></div>';$('#again').onclick=()=>settings();$('#close').onclick=()=>dlg.close();return}
  const [r,d,f,k,p,al,cfg]=got.map(x=>x.value);
  // a redraw keeps the place the person had reached and the control they were on
  const keepTop=redraw?dlg.scrollTop:0, a=document.activeElement, fk=redraw&&a&&dlg.contains(a)?(a.id?'#'+a.id:[...a.attributes].filter(x=>x.name.startsWith('data-')).map(x=>'['+x.name+'="'+x.value+'"]')[0]):null;
  const v=r.on?verdict(r):['',false], accel=d.acceleration||{};
  dlg.innerHTML='<h2>Settings</h2>'+
    '<h3>Camera setup</h3><p>Record all day, save only events or set a weekly schedule. Choose where to detect motion.</p><button class="primary" id="plans">Set up recording</button> <button id="homeSetup">Home Assistant</button> <button id="clients">API &amp; MCP</button>'+
    '<details style="margin:16px 0;overflow-wrap:anywhere"><summary style="cursor:pointer">Advanced · YAML &amp; settings files'+(Object.keys(cfg.controls||{}).length?' · '+Object.keys(cfg.controls).length+' managed':'')+'</summary>'+
    '<p>Optional configuration · '+(cfg.present?'Loaded':'No file at startup')+'<br><code>'+esc(cfg.path||'')+'</code></p>'+
    '<p>Private settings and camera logins live in <code>'+esc(cfg.data||'')+'</code> in settings.json and cameras.json. Keep these files and their backups private.</p>'+
    '<p>In Docker, use the host folder mapped to that data directory, or the separate config mount if configured. Download the example, uncomment only the settings you want, then save it at the configuration path. Validate before restarting. Shorter retention can permanently delete older media.</p>'+
    '<p>YAML takes priority. Remove an override and restart to restore the saved web setting.</p><a style="color:inherit;text-decoration:underline" href="/api/config/example" download>Download example YAML</a></details>'+
    '<h3>Recording and storage</h3>'+
    '<div class="field"><span>Keep a recording</span><label><input type="checkbox" id="recOn" '+(r.on?'checked':'')+'> '+(r.on?'on':'off')+'</label></div>'+
    '<div class="field"><span>Record to</span><input type="text" id="recPath" value="'+esc(r.path||'')+'" style="flex:1"><button id="recUse">Use This Folder</button></div>'+
    '<p>Type the full path of a folder on this machine, for example a disk mounted at /mnt/recordings. '+(r.on?(r.network?'This folder is on a network share. ':r.volume==='This machine'?'This folder is on this machine\'s own disk. ':'This folder is on the disk mounted at '+esc(r.volume||'')+'. '):'')+' A disk that is always connected is more dependable than a network share.</p>'+
    '<div class="field"><span>Keep for</span><select id="recDays">'+dayOpts([1,2,3,7,14,30,60,90],r.days)+'</select></div>'+
    (r.on?'<p style="color:'+(v[1]?'var(--warn)':'var(--dim)')+'">'+esc(v[0])+'</p><div class="field"><span>Recorded so far</span><b>'+gb(r.usedBytes||0)+'</b><button id="recDel" '+(r.usedBytes?'':'disabled')+'>Delete the Recording…</button></div>'+healthBlock(r.health||[],0):'')+
    fullSection(f,where&&where.full?note:'',where&&where.full?where.typed:null)+
    hookSection(k,where&&where.hooks?note:'')+snapSection(p,where&&where.snaps?note:'')+
    '<h3>Movement and objects</h3><p id="decoderMode">Motion video decoding · '+(accel.requested?'NVIDIA requested · '+Number(accel.active)+' active · '+Number(accel.fallback)+' using CPU fallback':'CPU')+'</p>'+(!d.available?'<p>Camdwell can mark the moments when something moved, so you do not have to search the recording. It needs FFmpeg for that, and FFmpeg is not installed on this machine. Install it with <b>sudo apt install ffmpeg</b>, then restart Camdwell.</p>':
      '<div class="field"><span>Notice movement</span><label><input type="checkbox" id="detOn" '+(d.on?'checked':'')+'> '+(d.on?'on':'off')+'</label><select id="detSens" title="How easily movement is noticed"><option value="low">Only large movement</option><option value="medium">Normal</option><option value="high">Small movement too</option></select></div>'+
      '<p>Each camera is checked about once a second. Movement shows as marks on the timeline and in Events.'+(d.on&&d.looked?' '+d.looked.toLocaleString()+' pictures checked since Camdwell started.':'')+'</p>'+
      '<div class="field"><span>Recognise objects</span><input type="text" id="detAddr" placeholder="http://192.168.1.50:32168" value="'+esc(d.detector||'')+'" style="flex:1"><button id="detSave">Save and Test</button></div>'+
      '<p>Optional. To tell people and cars from swaying trees, give the address of an object-detection service on your network that answers the DeepStack request (CodeProject.AI Server is one). Run it on a machine with a graphics card for speed. Camdwell sends it one small picture when movement starts.'+(d.problem?' <span style="color:var(--warn)">'+esc(d.problem)+'</span>':'')+'</p>'+recogniseSection(d))+
    '<h3>Password</h3><form id="pwForm"><input type="text" name="username" value="camdwell" autocomplete="username" tabindex="-1" aria-hidden="true" style="position:absolute;left:-9999px;opacity:0"><div class="field"><label for="pwOld">Current password</label><input type="password" id="pwOld" autocomplete="current-password" required></div><div class="field"><label for="pwNew">New password</label><input type="password" id="pwNew" autocomplete="new-password" minlength="8" placeholder="8 or more characters" required></div><div class="field"><label for="pwNew2">New password again</label><input type="password" id="pwNew2" autocomplete="new-password" required><button type="submit" id="pwGo">Change Password</button></div></form><p>Changing the password signs out every other browser and app, and ends all API and MCP tokens.</p>'+
    accessSection(al,where&&where.access?note:'',where&&where.access)+
    '<div class="note">'+esc(where&&(where.full||where.hooks||where.snaps||where.access)?'':note||'')+'</div><div class="line"><span class="sp"></span><button id="close">Done</button></div>';
  if(redraw){dlg.scrollTop=keepTop;if(fk){const e=dlg.querySelector(fk);if(e&&!e.disabled)e.focus()}}
  for(const [id,key] of Object.entries(cfg.controls||{})){
    const el=document.getElementById(id);
    if(el){el.disabled=true;el.title='Managed by YAML';const tag=document.createElement('small');tag.textContent=' YAML · '+key;el.after(tag)}
  }
  $('#plans').onclick=recordPlan;
  $('#homeSetup').onclick=homeSetup;
  $('#clients').onclick=clients;
  const post=async(body,msg)=>{try{const x=await api('/api/recording',body);again(x.restartNeeded?'Restart Camdwell for this to take effect (systemctl restart camdwell).':msg||'')}catch(e){again(e.message)}};
  const det=async(body,msg)=>{try{const x=await api('/api/detection',body);again(body.test?(x.test==='ok'?'The detector answered.':x.test):msg||'Saved.')}catch(e){again(e.message)}};
  if($('#detOn')){$('#detSens').value=d.sensitivity;$('#detOn').onchange=e=>det({on:e.target.checked});$('#detSens').onchange=e=>det({sensitivity:e.target.value});
    $('#detSave').onclick=()=>{const a=$('#detAddr').value.trim();det(a?{detector:a,test:true}:{detector:''},'Objects will not be recognised.')};
    $('#rcOn').onchange=e=>det({recognise:e.target.checked},e.target.checked?'Recognising is being switched on.':'Saved.');
    dlg.querySelectorAll('[data-rc-cam]').forEach(x=>x.onchange=()=>det({recogniseCamera:x.dataset.rcCam,look:x.checked}));
    dlg.querySelectorAll('[data-rc-size]').forEach(x=>x.onchange=()=>det({recogniseCamera:x.dataset.rcSize,size:parseInt(x.value,10)/100}));
    // while it is being fetched the page looks again by itself, so that "ready" or the reason appears without a click
    clearTimeout(rcTimer);if(d.recognise&&d.recognise.on&&d.recognise.state==='fetching')rcTimer=setTimeout(()=>{if(my===dlgSeq&&dlg.open)again(note,where)},3000)}
  $('#recOn').onchange=e=>post({on:e.target.checked}); $('#recDays').onchange=e=>post({days:parseFloat(e.target.value)},'Saved.');
  $('#recUse').onclick=()=>post({folder:$('#recPath').value},'Recording to that folder from now on. What was recorded before stays where it was.');
  if($('#recDel'))$('#recDel').onclick=async()=>{if(confirm('Delete everything Camdwell has recorded? This cannot be undone. Live pictures are not affected.')){await api('/api/recording/delete',{});again('The recording was deleted.')}};
  // One change at a time: the controls are held while it is saved, so a second change cannot be built on an old view.
  // What is said about it appears beside the folder, where it was asked, and a refused folder stays typed in.
  const full=async(body,msg)=>{dlg.querySelectorAll('#fullPath,#fullUse,#fullOff,#fullDays,[data-full],[data-keep]').forEach(e=>e.disabled=true);
    try{await api('/api/full',body);again(msg||'Saved.',{full:true})}catch(e){again(e.message,{full:true,typed:body.folder!==undefined?body.folder:null})}};
  const fullCams=()=>{const o={};(f.cameras||[]).forEach(c=>{const k={};if(c.days)k.days=c.days;if(c.gb)k.gb=c.gb;o[c.id]=k});return o};
  $('#fullUse').onclick=()=>{const p=$('#fullPath').value.trim();if(!p){again('Type the full path of a folder first.',{full:true,typed:''});return}full({folder:p},'Full-quality recording goes to that folder from now on.')};
  if($('#fullOff'))$('#fullOff').onclick=()=>full({folder:''},'Full-quality recording is off. What was recorded stays in its folder.');
  if($('#fullDays'))$('#fullDays').onchange=e=>full({days:parseFloat(e.target.value)});
  dlg.querySelectorAll('[data-full]').forEach(b=>b.onchange=e=>{const o=fullCams(),id=e.target.dataset.full;if(e.target.checked)o[id]={};else delete o[id];
    full({cameras:o},e.target.checked?'That camera is recorded in full quality from now on.':'That camera is no longer recorded in full quality. What was recorded stays until it ages out.')});
  dlg.querySelectorAll('[data-keep]').forEach(b=>{b.onchange=e=>{const o=fullCams(),id=e.target.dataset.keep;o[id]=o[id]||{};
    if(e.target.value)o[id].days=parseFloat(e.target.value);else delete o[id].days;full({cameras:o})}});
  const hk=async(body,msg)=>{dlg.querySelectorAll('[id^=hk],[data-hk-on],[data-hk-pic],[data-hk-hook],[data-hk-new],[data-hk-del]').forEach(e=>e.disabled=true);
    try{await api('/api/hooks',body);again(msg||'Saved.',{hooks:true})}catch(e){again(e.message,{hooks:true})}};
  if($('#hkAdd'))$('#hkAdd').onclick=()=>hk({add:{camera:$('#hkCam').value,label:$('#hkLabel').value||'person'}},'Rule added. Copy its address into the program that sends detections.');
  dlg.querySelectorAll('[data-hk-on]').forEach(b=>b.onchange=e=>hk({update:{id:e.target.dataset.hkOn,on:e.target.checked}}));
  dlg.querySelectorAll('[data-hk-pic]').forEach(b=>b.onchange=e=>hk({update:{id:e.target.dataset.hkPic,snapshot:e.target.checked}}));
  dlg.querySelectorAll('[data-hk-hook]').forEach(b=>b.onchange=e=>hk({update:{id:e.target.dataset.hkHook,webhook:e.target.value.trim()}}));
  dlg.querySelectorAll('[data-hk-new]').forEach(b=>b.onclick=()=>{if(confirm('Give this rule a new address? The old one stops working at once.'))hk({newToken:b.dataset.hkNew},'The rule has a new address. Copy it into the program that sends detections.')});
  dlg.querySelectorAll('[data-hk-del]').forEach(b=>b.onclick=()=>{if(confirm('Delete this rule? Its address stops working.'))hk({delete:b.dataset.hkDel},'Rule deleted.')});
  dlg.querySelectorAll('[data-hk-copy]').forEach(b=>b.onclick=async()=>{try{await navigator.clipboard.writeText(b.dataset.hkCopy);b.textContent='Copied'}catch(e){prompt('Copy this address:',b.dataset.hkCopy)}});
  const sn=async body=>{dlg.querySelectorAll('#snDays,#snGB').forEach(e=>e.disabled=true);
    try{await api('/api/snapshots',body);again('Saved. Pictures beyond the new limits are deleted within a minute.',{snaps:true})}catch(e){again(e.message,{snaps:true})}};
  if($('#snMore'))$('#snMore').onclick=()=>{snapN=Math.min(snapN+48,500);again('',{snaps:true})};
  if($('#snDays')){$('#snDays').onchange=e=>sn({days:parseFloat(e.target.value)});$('#snGB').onchange=e=>sn({gb:parseFloat(e.target.value)})}
  $('#pwForm').onsubmit=async e=>{e.preventDefault();if($('#pwNew').value!==$('#pwNew2').value){again('The two new passwords are not the same.');return}
    try{await api('/api/password',{old:$('#pwOld').value,new:$('#pwNew').value});again('The password was changed.')}catch(e){again(e.message)}};
  $('#vwForm').onsubmit=async e=>{e.preventDefault();const n=$('#vwNew').value;if(!n){again('Type the watching password to set.',{access:'viewer'});return}
    try{await api('/api/viewer',{current:$('#vwCur').value,password:n});again('The watching password was set. Anyone who watched with the old one is signed out.',{access:'viewer'})}catch(e){again(e.message,{access:'viewer'})}};
  if($('#vwOff'))$('#vwOff').onclick=async()=>{if(!$('#vwCur').value){again('Type your own password first.',{access:'viewer'});return}
    try{await api('/api/viewer',{current:$('#vwCur').value,password:''});again('The watching password was removed.',{access:'viewer'})}catch(e){again(e.message,{access:'viewer'})}};
  const alp=async(body,msg)=>{try{await api('/api/alerts',body);again(msg,{access:'alerts'})}catch(e){again(e.message,{access:'alerts'})}};
  $('#alSave').onclick=()=>alp({address:$('#alAddr').value},$('#alAddr').value.trim()?'Saved.':'No address will be told.');
  $('#alTest').onclick=()=>alp({test:true},'A test was sent. What came of it is in the list below in a few seconds.');
  $('#hkNew').onclick=()=>{if(!al.healthToken||confirm('Make a new key? The monitor using the old one stops getting answers until it is given the new one.'))alp({healthToken:true},'A new key was made.')};
  if($('#hkOff'))$('#hkOff').onclick=()=>{if(confirm('Switch the key off? A monitor using it stops getting answers.'))alp({healthToken:false},'The key was switched off.')};
  $('#skNew').onclick=()=>{if(!al.stillToken||confirm('Make a new key? Whatever uses the old one gets no pictures until it is given the new one.'))alp({stillToken:true},'A new key was made.')};
  if($('#skOff'))$('#skOff').onclick=()=>{if(confirm('Switch the key off? Whatever uses it gets no more pictures.'))alp({stillToken:false},'The key was switched off.')};
  if($('#skCopy'))$('#skCopy').onclick=async()=>{const a=location.origin+'/still/'+encodeURIComponent($('#skCam').value)+'.jpg';
    try{await navigator.clipboard.writeText(a);$('#skCopy').textContent='Copied'}catch(e){prompt('Copy this address:',a)}};
  $('#close').onclick=()=>{dlg.close();refresh()};
}
// Who else may come in, and who is told when something is wrong.
function accessSection(al,note,w){
  const kuma=location.origin+'/api/health', prom=location.origin+'/metrics';
  const hist=(al.history||[]).slice(0,8).map(h=>'<div>'+esc(new Date(h.at*1000).toLocaleString())+' · '+esc(h.what==='raised'?'Wrong: ':h.what==='cleared'?'Right again: ':'')+esc(h.text)+'</div>').join('');
  return '<h3>Someone who only watches</h3><p>A second password, for a person who may watch and look back and change nothing: no settings, no turning a camera, no adding or removing. '+(al.viewer?'<b>A watching password is set.</b>':'None is set.')+'</p>'+
    '<form id="vwForm"><input type="text" name="username" value="camdwell-watching" autocomplete="username" tabindex="-1" aria-hidden="true" style="position:absolute;left:-9999px;opacity:0"><div class="field"><label for="vwCur">Your own password</label><input type="password" id="vwCur" autocomplete="current-password" required></div>'+
    '<div class="field"><label for="vwNew">Watching password</label><input type="password" id="vwNew" autocomplete="new-password" minlength="8" placeholder="8 or more characters"><button type="submit">'+(al.viewer?'Change':'Set')+'</button>'+(al.viewer?'<button type="button" id="vwOff">Remove</button>':'')+'</div></form>'+
    '<div class="note">'+esc(w==='viewer'?note:'')+'</div>'+
    '<h3>When something goes wrong</h3>'+((al.problems||[]).length?'<p style="color:var(--warn)">'+al.problems.map(x=>esc(x.text)).join('<br>')+'</p>':'<p>Nothing is wrong now.</p>')+
    '<div class="field"><span>Tell this address</span><input type="text" id="alAddr" placeholder="http://homeassistant.local:8123/api/webhook/camdwell" value="'+esc(al.address||'')+'" style="flex:1"><button id="alSave">Save</button><button id="alTest" '+(al.address?'':'disabled')+'>Send a Test</button></div>'+
    '<p>Camdwell tells this address when a camera has been offline for three minutes, when a recording stops, when a recording disk is nearly full and when a recording folder is not there, and again when it is right. It sends a POST with JSON: what (raised or cleared), kind, camera, text and time. A Home Assistant or n8n webhook takes that as it is.</p>'+
    '<div class="field"><span>A key for a monitor</span><button id="hkNew">'+(al.healthToken?'New Key':'Make a Key')+'</button>'+(al.healthToken?'<button id="hkOff">Switch Off</button>':'')+'</div>'+
    (al.healthToken?'<p>For Uptime Kuma, an HTTP monitor on this address answers 200 while all is well, and 503 with the reasons when not. Set the request header <b>Authorization: Bearer '+esc(al.healthToken)+'</b>. <button data-hk-copy="'+esc(kuma)+'">Copy Address</button> <button data-hk-copy="'+esc('Bearer '+al.healthToken)+'">Copy Bearer Value</button></p><p>For Prometheus, the figures are at /metrics; set its <b>Authorization</b> bearer token to the same key. <button data-hk-copy="'+esc(prom)+'">Copy Address</button> <button data-hk-copy="'+esc(al.healthToken)+'">Copy Bearer Token</button></p>':
      '<p>A key lets Uptime Kuma or Prometheus ask Camdwell how it is, without your password. Without a key those addresses answer no one.</p>')+
    '<div class="field"><span>A key for pictures</span><button id="skNew">'+(al.stillToken?'New Key':'Make a Key')+'</button>'+(al.stillToken?'<button id="skOff">Switch Off</button>':'')+'</div>'+
    (al.stillToken?'<p>Each camera has an address that answers with a picture of the camera as it is now (a JPEG), for Home Assistant or any other system. Send the key in <b>Authorization: Bearer '+esc(al.stillToken)+'</b>; the copied address does not include it. It opens these pictures and nothing else.</p>'+
      (((state&&state.cameras)||[]).length?'<div class="field"><span>The address for</span><select id="skCam">'+state.cameras.map(c=>'<option value="'+esc(c.id)+'">'+esc(c.name)+'</option>').join('')+'</select><button id="skCopy">Copy Address</button></div>':''):
      '<p>A key lets another system ask for a picture of a camera as it is now, without your password. Without a key only someone signed in gets one.</p>')+
    (al.waiting?'<p style="color:var(--warn)">'+al.waiting+(al.waiting==1?' piece of news is':' pieces of news are')+' waiting for the address to answer. Camdwell tries again every half minute.</p>':'')+
    (hist?'<p style="color:var(--dim)">Lately:</p><div style="color:var(--dim);font-size:13px">'+hist+'</div>':'')+
    '<div class="note">'+esc(w==='alerts'?note:'')+'</div>';
}
let bigCam=null,sound=null,soundWanted=false,bigTurn=0,wantQ=['hd','sd'].includes(localStorage.getItem('q'))?localStorage.getItem('q'):'',nowQ='';
// what is said about the stream now playing: "HD · 1920×1080 · 3.2 Mbit/s"
function rateWords(i){const v=$('#bigVideo'),b=i.bps;return[i.quality?i.quality.toUpperCase():'',v.readyState&&v.videoWidth?v.videoWidth+'×'+v.videoHeight:'',b<0?'':b>=1e6?(b/1e6).toFixed(1)+' Mbit/s':Math.round(b/1e3)+' kbit/s'].filter(Boolean).join(' · ')}
function bigMsg(t){$('#bigMsg').textContent=t}
function holdWall(){Object.keys(players).filter(k=>k.startsWith('wall')).forEach(k=>{players[k].stop();delete players[k]});wallHeld=true}
// opened by hand while looking back: the camera goes on from the moment the picture had reached
function openFrom(cam){if(mode.past&&!mode.paused)mode.t=nowShown();openBig(cam);timeline()}
function openBig(cam){
  queueMicrotask(syncBoxes);
  const fmt=$('#liveFormat'),record=$('#recordNow');
  fmt.hidden=record.hidden=mode.past;
  fmt.onchange=()=>openBig(cam);
  $('#bigFloat').disabled=!mode.past&&fmt.value==='mjpeg';
  record.onclick=async()=>{const pick=fmt.value||'h264';record.disabled=true;
    try{if(await downloadConverted('/live/'+encodeURIComponent(cam.id)+'.mp4?record=10&format='+pick))toast('Recording 10 seconds of standard video · no audio')}finally{record.disabled=false}};
  record.textContent='Record 10 s · '+(({h265:'H.265',mjpeg:'MJPEG'})[fmt.value]||'H.264');

  if(mode.past){holdWall();if(cam.liveOnly)mode.rate=1}
  bigPlayer&&bigPlayer.stop(); soundOff(); bigCam=cam; bigMsg(mode.paused?'Paused':'');
  $('#big').style.display='flex';$('#bigName').textContent=cam.name;{const many=wallCams().length>1;$('#bigPrev').style.display=$('#bigNext').style.display=many?'':'none'}$('#bigInfo').textContent=[cam.maker,cam.model,cam.ip].filter(Boolean).join(' · ');
  // a full-quality stream that never arrives gives way to the lighter one, and the words beside the name say so
  let lost=false;
  const again=()=>{if(bigCam!==cam||mode.paused)return;bigPlayer&&bigPlayer.stop();$('#bigRate').textContent='';const v=$('#bigVideo'),mine=++bigTurn,hd=!fmt.value&&!mode.past&&wantQ==='hd'&&cam.hd&&!lost;
    const fall=()=>{if(mine!==bigTurn||bigCam!==cam||!hd||v.currentTime>0.1)return false;lost=true;again();return true};
    if(hd)setTimeout(fall,10000);
    bigMsg(mode.past?'Loading…':'Connecting…');
    // what the player says (no picture yet, nothing recorded then, cannot play) is shown over the picture, and cleared when pictures arrive
    bigPlayer=play(v,cam,(s,why)=>{if(mine!==bigTurn)return;
      if(!mode.past&&fmt.value&&s==='retry'){$('#bigRate').textContent='';bigMsg((why?why+' ':'')+'Reconnecting…');setTimeout(()=>{if(mine===bigTurn)again()},why?6000:3000);return}
      if(s!=='retry'){bigMsg(s);return}
      if(!mode.past&&!fall()){if(!$('#bigMsg').textContent)bigMsg('Reconnecting…');setTimeout(()=>{if(mine===bigTurn)again()},3000)}},{sd:lost,info:i=>{if(bigCam!==cam||mine!==bigTurn)return;nowQ=i.quality;qLabel();
      // a recording that does not hold the stream asked for plays the other, and that is said
      $('#bigRate').textContent=(lost?'HD is not arriving · ':mode.past&&wantQ&&i.quality&&wantQ!==i.quality?'No '+wantQ.toUpperCase()+' footage of this time · ':'')+rateWords(i)}})};
  // the full-quality stream or the lighter one: offered for a live camera that has both, and for any recording (the
  // server plays the other when it does not hold the one asked for, and says which)
  // (until one has been chosen, a live camera shows its lighter stream and a recording plays as the server gives it)
  nowQ='';const qb=$('#bigQ'),qLabel=()=>{const cur=(nowQ||wantQ||'sd');
    [['hd',$('#qHd')],['sd',$('#qSd')]].forEach(([q,b])=>{b.setAttribute('aria-pressed',String(cur===q));b.classList.toggle('on',cur===q);
      b.title=cur===q?(q==='hd'?'The full-quality stream is playing.':'The lighter stream is playing, which uses less data.'):(q==='hd'?'Play the full-quality stream.':'Play the lighter stream, which uses less data.')})};
  {qb.style.display=(cam.hd&&!fmt.value)||mode.past?'':'none';qLabel();
   const pick=q=>{if((nowQ||wantQ||'sd')===q)return;wantQ=q;localStorage.setItem('q',wantQ);const v=$('#bigVideo');if(mode.past&&v._start){mode.t=Math.max(mode.t,v._start+v.currentTime);v._start=0}openBig(cam)};
   $('#qHd').onclick=()=>pick('hd');$('#qSd').onclick=()=>pick('sd')}
  bigPlayer=null;again();ptzControls(cam);
  const b=$('#bigSound'); b.style.display=cam.audio?'':'none';
  const label=()=>{b.textContent=soundWanted?'🔊 Sound on':'🔈 Sound off';b.title=mode.past&&mode.rate!=1?'Sound plays at normal speed only':''};
  b.onclick=()=>{soundWanted=!soundWanted;label();if(soundWanted){unlockSound();soundOn(cam)}else soundOff()}; label();
  if(soundWanted&&cam.audio)soundOn(cam);
  // the enhancer's switch and its sliders, for sound the server sends as plain samples (not AAC, which the browser plays itself)
  const e=$('#bigEnh'),ea=$('#bigEnhAdj'),can=cam.audio==='pcm';
  const eLabel=()=>{const show=can&&soundWanted,on=enhIsOn(cam);e.style.display=show?'':'none';ea.style.display=show&&on?'':'none';e.textContent=on?'🎙 Enhance on':'🎙 Enhance off';e.setAttribute('aria-pressed',on)};
  e.onclick=()=>{enhSetOn(cam,!enhIsOn(cam));eLabel();if(soundWanted)soundOn(cam)};
  ea.onclick=()=>enhPanel(cam);
  const was=b.onclick; b.onclick=()=>{was();eLabel()}; eLabel();
}
// the arrow keys (and the two buttons) move to the camera before or after this one on the wall; past the last comes the first
function wallCams(){return state.cameras.filter(c=>(c.group||'Home')===curWall)}
function stepBig(by){if(!bigCam)return;const l=wallCams(),i=l.findIndex(c=>c.id===bigCam.id);if(i<0||l.length<2)return;openFrom(l[((i+by)%l.length+l.length)%l.length])}
function closeBig(){queueMicrotask(syncBoxes);const wasOpen=!!bigCam;if(wallHeld&&mode.past&&!mode.paused)mode.t=nowShown();if(document.pictureInPictureElement)document.exitPictureInPicture().catch(()=>{});bigTurn++;ptzRelease&&ptzRelease();bigMsg('');$('#big').style.display='none';bigPlayer&&bigPlayer.stop();bigPlayer=null;bigCam=null;soundOff();$('#bigCtl').innerHTML='';
  // the wall that waited behind the camera goes on again (after whatever closed it has finished)
  if(wasOpen&&!wallHeld&&state?.signedIn)timeline();
  if(wallHeld){wallHeld=false;setTimeout(()=>{if(!bigCam&&!Object.keys(players).some(k=>k.startsWith('wall')))wall()},0)}}
// ---- sound: G.711 arrives as plain samples and is played through Web Audio; AAC goes to the browser's own player
// Phones only allow sound that starts inside a tap. The tap on the speaker button therefore creates the audio
// output once and wakes it; everything played later goes through it. "playback" keeps an iPhone's silent switch from muting it.
let actx=null,aacEl=null;
function unlockSound(){
  try{if(navigator.audioSession)navigator.audioSession.type='playback'}catch(e){}
  try{if(!actx)actx=new (window.AudioContext||window.webkitAudioContext)();if(actx.state!=='running')actx.resume()}catch(e){}
  try{if(!aacEl){aacEl=new Audio();aacEl.disableRemotePlayback=true;aacEl.playsInline=true}aacEl.play().catch(()=>{})}catch(e){}
}
function soundOff(){if(sound){sound.stop();sound=null}}
function soundOn(cam){
  soundOff(); if(mode.paused||(mode.past&&mode.rate!=1))return;
  const q=mode.past?'?t='+nowShown():'', ctl=new AbortController(); let stop=false, gain=null, el=null, url=null, msx=null;
  sound={stop(){stop=true;ctl.abort();try{gain&&gain.disconnect()}catch(e){}if(el){try{el.pause()}catch(e){}drop(el,msx,url)}}};
  if(cam.audio==='aac'){
    const MS=window.ManagedMediaSource||window.MediaSource, mime='audio/mp4; codecs="mp4a.40.2"'; if(!MS||!MS.isTypeSupported(mime))return;
    el=aacEl||new Audio(); el.disableRemotePlayback=true; const ms=msx=new MS(); url=URL.createObjectURL(ms); el.src=url; el.play().catch(()=>{});
    ms.addEventListener('sourceopen',async()=>{let r;try{r=await fetch('/audio/'+cam.id+'.m4a'+q,{signal:ctl.signal})}catch(e){return} if(!r.ok)return;
      const sb=ms.addSourceBuffer(mime),qq=[];const pump=()=>{if(stop||sb.updating||!qq.length)return;try{sb.appendBuffer(qq.shift())}catch(e){qq.length=0}};
      sb.addEventListener('updateend',()=>{try{const b=el.buffered;if(b.length){const end=b.end(b.length-1);if(end-el.currentTime>1.5)el.currentTime=end-.3;if(!sb.updating&&b.start(0)<el.currentTime-20){sb.remove(b.start(0),el.currentTime-10);return}}}catch(e){}pump()});
      try{const rd=r.body.getReader();for(;;){const{done,value}=await rd.read();if(done||stop)break;qq.push(value);pump();if(el.paused)el.play().catch(()=>{})}}catch(e){}},{once:true});
    return}
  const eq=[q.slice(1),enhQuery(cam)].filter(Boolean).join('&');
  (async()=>{let r;try{r=await fetch('/audio/'+cam.id+'.pcm'+(eq?'?'+eq:''),{signal:ctl.signal})}catch(e){return} if(!r.ok)return;
    const rate=parseInt(r.headers.get('X-Rate'))||8000, up=Math.max(1,Math.ceil(24000/rate));     // some browsers refuse very low sample rates, so samples are spread out
    const ctx=actx||(actx=new (window.AudioContext||window.webkitAudioContext)()); if(ctx.state!=='running')ctx.resume().catch(()=>{});
    gain=ctx.createGain(); gain.connect(ctx.destination); let next=0,left=new Uint8Array(0),last=0;
    try{const rd=r.body.getReader();for(;;){const{done,value}=await rd.read();if(done||stop)break;
      const buf=new Uint8Array(left.length+value.length);buf.set(left);buf.set(value,left.length);const n=buf.length>>1;left=buf.slice(n*2);if(!n)continue;
      const ab=ctx.createBuffer(1,n*up,rate*up),ch=ab.getChannelData(0),dv=new DataView(buf.buffer,0,n*2);
      for(let i=0;i<n;i++){const v=dv.getInt16(i*2,true)/32768;for(let k=0;k<up;k++)ch[i*up+k]=last+(v-last)*(k+1)/up;last=v}
      const src=ctx.createBufferSource();src.buffer=ab;src.connect(gain);const now=ctx.currentTime;if(next<now+.03||next>now+1.2)next=now+.12;src.start(next);next+=n/rate}}catch(e){}})();
}
// ---- the sound enhancer. The server cleans the sound on its way here (the same enhancer as in the apps), told how
// much of each by the address the sound is asked at. The amounts are kept in this browser: the usual ones, and a
// camera's own once one of its sliders has been moved.
const ENH=[['noise','Noise Reduction','Turns down hiss, hum, fans and steady traffic. Too much muffles voices.',15],['echo','Room Echo','Turns down the ring of the room that makes a voice sound hollow.',25],['voice','Voice Clarity','Brings out the words and takes out boxiness.',70],['boost','Loudness','Brings quiet sound up, and holds loud sound back.',45],['rumble','Rumble Cut','Removes wind and low rumble.',50]];
let enhTimer=0;
const enhRead=k=>{try{const v=JSON.parse(localStorage.getItem(k)||'{}');return v&&typeof v==='object'?v:{}}catch(e){return{}}};
const enhClean=o=>{const a={};for(const e of ENH){const v=+o[e[0]];a[e[0]]=Number.isFinite(v)?Math.min(100,Math.max(0,Math.round(v))):e[3]}return a};
function enhUsual(){return enhClean(enhRead('enh'))}
function enhFor(cam){const own=enhRead('enhCams')[cam.id];return own?enhClean(Object.assign(enhUsual(),own)):enhUsual()}
// each camera has a switch of its own; one that was never switched follows the usual switch (the one there was before)
function enhIsOn(cam){const own=enhRead('enhOnCams')[cam.id];return typeof own==='boolean'?own:localStorage.getItem('enhOn')==='1'}
function enhSetOn(cam,on){const all=enhRead('enhOnCams');all[cam.id]=!!on;localStorage.setItem('enhOnCams',JSON.stringify(all))}
function enhQuery(cam){if(!enhIsOn(cam)||cam.audio!=='pcm')return'';const a=enhFor(cam);return 'enh='+ENH.map(e=>a[e[0]]).join(',')}
function enhPanel(cam){
  const my=openDlg();
  const draw=()=>{if(my!==dlgSeq)return;const a=enhFor(cam),own=!!enhRead('enhCams')[cam.id];
    dlg.innerHTML='<h2>Enhance Sound</h2><p>Camera microphones are small and far from whoever is speaking. Adjust these while the camera is playing until it sounds right. Each change is heard after a moment.</p>'+
      ENH.map(e=>'<label style="display:block;margin:10px 0 2px"><span style="display:flex"><b>'+e[1]+'</b><span class="sp" style="flex:1"></span><span id="ev_'+e[0]+'" style="font-variant-numeric:tabular-nums">'+a[e[0]]+'%</span></span><input type="range" min="0" max="100" step="1" value="'+a[e[0]]+'" data-k="'+e[0]+'" style="width:100%"></label><p style="margin:0;color:var(--dim);font-size:.9em">'+e[2]+'</p>').join('')+
      '<p style="color:var(--dim)">'+(own?'These amounts are for '+esc(cam.name)+' only.':esc(cam.name)+' uses the usual amounts. Move a slider to give it its own.')+'</p>'+
      '<div class="line"><button id="eUsual"'+(own?'':' disabled')+'>Use the Usual</button><button id="eMake"'+(own?'':' disabled')+'>Make These the Usual</button><span class="sp"></span><button id="close">Done</button></div>';
    const again=()=>{clearTimeout(enhTimer);enhTimer=setTimeout(()=>{if(bigCam&&bigCam.id===cam.id&&soundWanted)soundOn(cam)},350)};
    dlg.querySelectorAll('input[type=range]').forEach(i=>{
      i.oninput=()=>{$('#ev_'+i.dataset.k).textContent=i.value+'%'};
      i.onchange=()=>{const all=enhRead('enhCams'),mine=enhFor(cam);mine[i.dataset.k]=+i.value;all[cam.id]=mine;localStorage.setItem('enhCams',JSON.stringify(all));again();draw()}});
    $('#eUsual').onclick=()=>{const all=enhRead('enhCams');delete all[cam.id];localStorage.setItem('enhCams',JSON.stringify(all));again();draw()};
    $('#eMake').onclick=()=>{localStorage.setItem('enh',JSON.stringify(enhFor(cam)));const all=enhRead('enhCams');delete all[cam.id];localStorage.setItem('enhCams',JSON.stringify(all));draw()};
    $('#close').onclick=()=>dlg.close()};
  draw();
}
// a double click, or a double tap on a phone, on the large picture goes back to all cameras
for(const v of [$('#bigVideo'),$('#jpegLive')]){let lastTap=0;v.addEventListener('dblclick',()=>closeBig());
 v.addEventListener('touchend',e=>{if(e.touches.length||e.changedTouches.length!==1)return;const now=Date.now();if(now-lastTap<350){e.preventDefault();lastTap=0;closeBig()}else lastTap=now},{passive:false})}
// Escape closes the dialog that is open (the browser does that itself); only with none open does it close the large view
addEventListener('keydown',e=>{if(e.key==='Escape'){if(!dlg.open)closeBig()}
 else if((e.key==='ArrowLeft'||e.key==='ArrowRight')&&bigCam&&!e.altKey&&!e.ctrlKey&&!e.metaKey&&!e.shiftKey&&!dlg.open&&!/^(INPUT|SELECT|TEXTAREA)$/.test(document.activeElement&&document.activeElement.tagName||'')){e.preventDefault();stepBig(e.key==='ArrowLeft'?-1:1)}}); addEventListener('click',e=>document.querySelectorAll('.menu.open').forEach(m=>{if(!m.contains(e.target))m.classList.remove('open')}));
function relayout(){const g=$('#grid');if(g)g.style.gridTemplateColumns='repeat('+cols(Math.max(wallCams().length,1))+',1fr)'}
addEventListener('resize',relayout);

function passwordScreen(first){
  stopAll();
  app.innerHTML='<form class="center" id="pwForm"><h1>'+(first?'Welcome to Camdwell':'Camdwell')+'</h1><p>'+(first?'Create a password for Camdwell. Next, you’ll connect your cameras using their own logins.':'Type the password for this page.')+'</p>'+
    '<input type="text" name="username" value="camdwell" autocomplete="username" tabindex="-1" aria-hidden="true" style="position:absolute;left:-9999px;opacity:0">'+
    '<label for="pw">'+(first?'New password (8 characters or more)':'Password')+'</label><input id="pw" name="password" type="password" autocomplete="'+(first?'new-password':'current-password')+'" required autofocus>'+(first?'<label for="pw2">The same password again</label><input id="pw2" type="password" autocomplete="new-password" required>':'')+
    '<button class="primary" id="go" type="submit">'+(first?'Continue':'Sign In')+'</button><div class="note" id="note" role="alert"></div></form>';
  $('#pwForm').onsubmit=async e=>{e.preventDefault();const p=$('#pw').value; if(first&&p!==$('#pw2').value){$('#note').textContent='The two passwords are not the same.';return}
    $('#go').disabled=true;try{await api(first?'/api/setup':'/api/signin',{password:p,remember:true});refresh()}catch(x){$('#note').textContent=x.message;$('#go').disabled=false}};
  $('#pw').focus();
}
async function signOut(){stopAll();try{await api('/api/signout',{})}catch(e){}refresh()}

// ---- finding cameras
const kindWord=d=>d.kind==='recorder'?'Recorder':d.kind==='possible'?'Might be a camera':'Camera';
// A device already in Camdwell can be ticked and signed in to again (its password may have changed): it is only left out of "Tick All".
function deviceRows(){return devices.map((d,i)=>'<label class="row"><input type="checkbox" data-i="'+i+'" '+(d.sel?'checked':'')+' '+(d.res==='ok'||d.res==='trying'?'disabled':'')+'><span><b>'+esc([d.maker,d.model].filter(Boolean).join(' ')||kindWord(d))+'</b><small>'+esc(d.ip)+'</small>'+deviceLink(d.ip,d.onvif,d.kind==='recorder')+'</span>'+
  '<span class="st '+(d.res==='ok'?'ok':d.res&&d.res!=='trying'?'bad':'')+'">'+(d.res==='ok'?'connected'+(d.pictures>1?' · '+d.pictures+' pictures':''):d.res==='wrong'?'wrong username or password':d.res==='novideo'?'no video found':d.res==='unreachable'?'did not answer':d.res==='trying'?'<span class="spin"></span> signing in…':d.have?'already in Camdwell · tick to sign in again':kindWord(d)==='Might be a camera'?'might be a camera':'found')+'</span></label>').join('')}
// what was typed into the sign-in lines is kept when the dialog is drawn again (ticking a device must not empty them)
let typed={};
dlg.addEventListener('close',()=>{typed={};for(const k of ['url','streamUser','streamPass'])if($('#'+k))$('#'+k).value=''});
function keepTyped(){for(const k of ['url','streamUser','streamPass'])if($('#'+k))typed[k]=$('#'+k).value;if($('#allowBasic'))typed.basic=$('#allowBasic').checked;const u=$('#u'),p=$('#p');if(u)window._u=u.value;if(p)window._p=p.value;}
let tried=null;       // the login last tried: {u, p}; the ones that refused it are not asked again until it is changed
function manualCamera(){openDlg();devices=[];tried=null;showDevices('',true);$('#url').focus()}
function showDevices(note,manual=false){
  keepTyped();
  const pending=devices.filter(d=>d.sel&&d.res!=='ok'), trying=devices.some(d=>d.res==='trying'), refused=devices.filter(d=>d.sel&&d.res==='wrong').length;
  const changed=!tried||tried.u!==(window._u||'admin')||tried.p!==(window._p||'');
  // when only refused devices are ticked, the same login would be refused again: something must have been changed first
  const ready=pending.length>0&&!trying&&(changed||pending.some(d=>d.res!=='wrong'));
  dlg.innerHTML='<h2>'+(manual?'Add a camera':devices.length?'Found '+devices.filter(d=>d.kind!=='possible').length+' cameras and recorders':'No cameras found')+'</h2>'+
    '<div'+(manual?' hidden':'')+'><p>'+(devices.length?'Select cameras that share a login. Enter their camera username and password below. Open camera takes you to the device on your network.':'Check that this machine is on the same network as the cameras. You can also add a camera by its stream address below.')+'</p>'+
    (devices.length>3?'<div class="line"><button class="link" id="all">Tick All</button><button class="link" id="none">Untick All</button><span style="color:var(--dim)">'+pending.length+' ticked</span></div>':'')+
    '</div><div'+(devices.length?'':' hidden')+'><div class="rows">'+deviceRows()+'</div>'+
    '<div class="line"><label for="u" style="color:var(--dim)">Username</label><input type="text" id="u" autocomplete="username" value="'+esc(window._u||'admin')+'" style="width:150px"><label for="p" style="color:var(--dim)">Password</label><input type="password" id="p" autocomplete="current-password" value="'+esc(window._p||'')+'" style="width:190px"><button class="primary" id="sign" '+(ready?'':'disabled')+'>'+(refused?'Try On the Ones That Refused':'Sign In')+'</button></div>'+
    (refused?'<p>'+refused+' refused that login. If some cameras have a different password, change the user name or password and press the button again: only the ones that refused are tried.</p>':'')+
    '</div><div class="note" id="cameraNote" role="alert">'+esc(note||'')+'</div>'+
    '<h3>Add by stream address</h3><select id="cameraFormat" aria-label="Camera stream format"><option value="auto">Auto · RTSP</option><option value="h264">H.264 · RTSP</option><option value="h265">H.265 · RTSP</option><option value="mjpeg">MJPEG · HTTP(S)</option></select>'+
    '<p id="formatHelp">Enter the RTSP address without a username or password. Leave Auto selected unless you know the codec.</p>'+
    '<label for="url">Stream address</label><input type="password" id="url" autocomplete="off" spellcheck="false" style="width:100%;box-sizing:border-box;margin:6px 0 12px">'+
    '<div class="line"><label>Camera username<br><input id="streamUser" placeholder="Optional" autocomplete="off" style="max-width:100%"></label><label>Camera password<br><input id="streamPass" type="password" placeholder="Optional" autocomplete="new-password" style="max-width:100%"></label></div>'+
    '<p id="basicChoice"><label><input type="checkbox" id="allowBasic"> Allow Basic login for this camera</label><br>Only if required on a trusted network. Basic can send your camera password without encryption.</p>'+
    '<button class="primary" id="addurl">Add camera</button><div class="note" role="alert" id="streamError"></div>'+
    '<div class="line"><button id="again">Look Again</button><span class="sp"></span><button id="close">'+(devices.some(d=>d.res==='ok')?'Show My Cameras':'Close')+'</button></div>';
  dlg.querySelectorAll('input[type=checkbox][data-i]').forEach(c=>c.onchange=()=>{devices[c.dataset.i].sel=c.checked;showDevices()});
  const set=v=>{devices.forEach(d=>{if(!d.have&&d.res!=='ok')d.sel=v});showDevices()}; if($('#all')){$('#all').onclick=()=>set(true);$('#none').onclick=()=>set(false)}
  // the button follows what is typed: a changed login makes the refused devices worth trying again
  const follow=()=>{keepTyped();const c=!tried||tried.u!==(window._u||'admin')||tried.p!==(window._p||'');$('#sign').disabled=!(pending.length&&!devices.some(d=>d.res==='trying')&&(c||pending.some(d=>d.res!=='wrong')))};
  $('#u').oninput=follow;$('#p').oninput=follow;
  $('#again').onclick=scan; $('#close').onclick=()=>{window._p='';dlg.close();refresh()};
  const mine=dlgSeq;
  const cf=$('#cameraFormat');
  cf.value=window._cameraFormat||'auto';
  cf.onchange=()=>{
    window._cameraFormat=cf.value;
    const jpeg=cf.value==='mjpeg';
    $('#basicChoice').hidden=jpeg;$('#allowBasic').checked=false;
    $('#url').placeholder=jpeg?'https://camera-ip/video.mjpg':'rtsp://camera-ip/stream';
    $('#formatHelp').textContent=jpeg?'Use a local numeric address for multipart JPEG. Use the optional camera login below. Use HTTPS for private logins. Camdwell converts video to H.264 at 10 fps without audio.':'Enter the RTSP address without a username or password. Leave Auto selected unless you know the codec.'
  };{const basic=typed.basic;cf.onchange();$('#allowBasic').checked=!!basic&&cf.value!=='mjpeg'}
  for(const k of ['url','streamUser','streamPass'])$('#'+k).value=typed[k]||'';
  const fields=['#streamUser','#streamPass','#url'].map(id=>$(id));const clearManual=()=>{typed={};fields.forEach(el=>el.value='')};
  $('#addurl').onclick=async()=>{
    const b=$('#addurl'),error=$('#streamError'),url=$('#url').value.trim(),user=$('#streamUser').value,password=$('#streamPass').value;
    error.textContent='';
    let address;try{address=new URL(url)}catch{error.textContent='Enter a complete stream address, including the protocol.';return}
    if(address.username||address.password){error.textContent='Remove the login from the address and enter it in the separate fields.';return}
    if(password&&!user){error.textContent='Enter the camera username.';return}
    if(cf.value==='mjpeg'&&user&&address.protocol!=='https:'&&!confirm('HTTP sends the camera login without encryption. Continue on this trusted network?'))return;
    b.disabled=true;
    try{await api('/api/add-address',{url,format:cf.value,user,password,allowBasic:cf.value==='mjpeg'?!!user&&address.protocol==='http:':$('#allowBasic').checked});if(mine===dlgSeq){clearManual();dlg.close();refresh()}}
    catch(e){if(mine===dlgSeq){error.textContent=e.message;b.disabled=false}}
  };
  $('#sign').onclick=async()=>{keepTyped();const user=window._u||'',password=window._p||'';if(devices.some(d=>d.res==='trying'))return;
    const same=tried&&tried.u===user&&tried.p===password;
    const pick=devices.filter(d=>d.sel&&d.res!=='ok'&&d.res!=='novideo'&&!(same&&d.res==='wrong'));if(!pick.length)return;
    tried={u:user,p:password};pick.forEach(d=>d.res='trying');showDevices();
    try{const r=await api('/api/connect',{user,password,devices:pick});if(mine!==dlgSeq)return;for(const x of r.results){const d=devices.find(y=>y.ip===x.ip);if(d){d.res=x.result;d.pictures=x.pictures;d.why=x.why}}showDevices()}catch(e){if(mine!==dlgSeq)return;pick.forEach(d=>d.res=undefined);showDevices(e.message)}};
}
async function scan(){const my=openDlg();tried=null;dlg.innerHTML='<h2>Looking for cameras on your network…</h2><p><span class="spin"></span> This usually takes ten to twenty seconds.</p>';
  try{const r=await api('/api/scan',{});if(my!==dlgSeq)return;devices=r.devices.map(d=>({...d,sel:!d.have&&d.kind!=='possible'&&d.maker!=='go2rtc'}));showDevices()}catch(e){if(my!==dlgSeq)return;devices=[];showDevices(e.message)}}
function addCameras(){scan()}

function watchOnly(st){document.body.classList.toggle('viewer',!!st.viewer);if(st.viewer)(st.cameras||[]).forEach(c=>{c.ptz=false;c.ptzRecorderCan=false})}
// ---- a floating camera: the large picture in a small window over other windows, where the browser can do that
function floatBig(){const v=$('#bigVideo');
  if(document.pictureInPictureElement){document.exitPictureInPicture().catch(()=>{});return}
  if(!v.videoWidth){toast('The camera cannot float yet. Try again once it is playing.');return}
  v.requestPictureInPicture().catch(()=>toast('The camera could not float. Try again.'))}
{const v=$('#bigVideo'),b=$('#bigFloat');
 if(document.pictureInPictureEnabled&&v.requestPictureInPicture){b.style.display='';
  const set=on=>{b.textContent=on?'Floating':'Float';b.title=on?'The camera is floating. Bring it back':'Float this camera in a small window over your other windows'};
  v.addEventListener('enterpictureinpicture',()=>set(true));v.addEventListener('leavepictureinpicture',()=>set(false))}}

// ---- monitor mode: a screen left showing a wall, such as a spare tablet or a display on the wall. The wall's buttons go
// away until someone touches the screen or moves the pointer, the walls can take turns, the screen is kept on where the
// browser allows it, and the picture can be darkened at night. The rules are the apps' own (MonitorMode in CamKit); the
// choices are kept in this browser, because they belong to this screen and not to the server.
const MON={turns:[0,15,30,60,300],hideAfter:10,touchHold:30,touchLight:60,levels:[[0.85,'Lowest'],[0.7,'Low'],[0.5,'Medium']],from:1320,to:360,level:0.7};
const monGet=(k,d)=>{const v=localStorage.getItem(k);return v===null||v===''||!isFinite(+v)?d:+v};
const monOn=()=>localStorage.getItem('monitorMode')==='1';
let monTouched=Date.now()/1000,monShown=Date.now()/1000,monHidden=false,monWaking=false,monLock=null,monAsking=false;
const monNext=(cur,walls)=>{const i=walls.indexOf(cur);if(i<0)return walls.length?walls[0]:null;return walls.length>1?walls[(i+1)%walls.length]:null};
const monDue=(now,shown,touched,every)=>every>0&&now-shown>=every&&now-touched>=Math.max(every,MON.touchHold);
const monNight=(m,a,b)=>a===b?false:a<b?(m>=a&&m<b):(m>=a||m<b);
const monWalls=()=>{const w=[];state.cameras.forEach(c=>{const g=c.group||'Home';if(!w.includes(g))w.push(g)});return w};
const monEvery=s=>s<=0?'Never':s<60?'Every '+s+' seconds':s===60?'Every minute':'Every '+(s/60)+' minutes';
const monClock=m=>pad2(Math.floor(m/60))+':'+pad2(m%60), monMinute=v=>{const p=String(v).split(':');return (+p[0]||0)*60+(+p[1]||0)};
function monSetHidden(h){monHidden=h;document.body.classList.toggle('monhide',h);relayout()}
function monTouch(){monTouched=Date.now()/1000;if(monHidden)monSetHidden(false);$('#mondim').style.opacity=0}
async function monWake(want){
  if(!('wakeLock' in navigator)||monAsking)return;
  if(want&&!monLock){monAsking=true;try{const l=await navigator.wakeLock.request('screen');monLock=l;l.addEventListener('release',()=>{if(monLock===l)monLock=null})}catch(e){}monAsking=false}
  else if(!want&&monLock){const l=monLock;monLock=null;try{await l.release()}catch(e){}}}
function monLook(){
  const on=monOn()&&!document.hidden&&!!$('#grid')&&state.cameras.length>0, now=Date.now()/1000;
  // a dialog, a camera opened large, or looking back: someone is using the page, so it is left as it is
  const busy=dlg.open||!!bigCam||mode.past;
  const hide=on&&!busy&&now-monTouched>=MON.hideAfter;
  if(hide!==monHidden){monSetHidden(hide);
    if(hide&&!localStorage.getItem('monitorHinted')){localStorage.setItem('monitorHinted','1');toast('Touch the screen or move the pointer to bring the buttons back.')}}
  if(on&&!busy&&monDue(now,monShown,monTouched,monGet('monitorTurn',0))){monShown=now;const n=monNext(curWall,monWalls());if(n&&n!==curWall){curWall=n;wall()}}
  const d=new Date(), dim=on&&localStorage.getItem('monitorDim')==='1'&&monNight(d.getHours()*60+d.getMinutes(),monGet('monitorDimFrom',MON.from),monGet('monitorDimTo',MON.to))&&now-monTouched>=MON.touchLight;
  $('#mondim').style.opacity=dim?monGet('monitorDimLevel',MON.level):0;
  monWake(on);
}
setInterval(monLook,1000);
// someone is here: a touch, a key, the wheel or a move of the pointer. The touch that brings the buttons back does that and
// nothing else: the wall moves as they return, so what the finger came down on is not what it was aimed at.
['pointerdown','keydown','wheel'].forEach(n=>addEventListener(n,e=>{if(monHidden&&n==='pointerdown'&&e.pointerType!=='mouse'){monWaking=true;setTimeout(()=>monWaking=false,500)}monTouch()},{capture:true,passive:true}));
addEventListener('pointermove',e=>{if(e.pointerType==='mouse'&&!e.movementX&&!e.movementY)return;monTouch()},{capture:true,passive:true});
addEventListener('click',e=>{if(monWaking){e.stopPropagation();e.preventDefault()}},true);
document.addEventListener('visibilitychange',()=>{if(!document.hidden)monShown=Date.now()/1000;monLook()});
function monitorPanel(){
  openDlg();
  const walls=monWalls(), secure=window.isSecureContext, canWake='wakeLock' in navigator;
  dlg.innerHTML='<h2>Monitor mode</h2><p>For a screen left showing your cameras, such as a spare tablet or a display on the wall. After a few seconds without a touch or a move of the pointer, the wall\'s buttons go away until you touch the screen or move the pointer. These choices are kept in this browser only.</p>'+
    '<div class="field"><label><input type="checkbox" id="mOn"> Monitor mode</label></div>'+
    '<div id="mMore"><div class="field"><label for="mTurn">Show the next wall</label><select id="mTurn">'+MON.turns.map(t=>'<option value="'+t+'">'+monEvery(t)+'</option>').join('')+'</select></div>'+
    '<div class="field"><label><input type="checkbox" id="mDim"> Dim at night</label></div>'+
    '<div id="mNight"><div class="field"><label for="mFrom">Dim from</label><input type="time" id="mFrom"><label for="mTo">Dim until</label><input type="time" id="mTo"></div>'+
    '<div class="field"><label for="mLevel">Brightness at night</label><select id="mLevel">'+MON.levels.map(l=>'<option value="'+l[0]+'">'+l[1]+'</option>').join('')+'</select></div></div>'+
    '<p id="mWords" style="color:var(--dim)"></p></div>'+
    '<div class="line">'+(document.fullscreenEnabled?'<button id="mFull">Fill the Screen</button>':'')+'<span class="sp"></span><button class="primary" id="close">Done</button></div>';
  const on=$('#mOn'),turn=$('#mTurn'),dim=$('#mDim'),from=$('#mFrom'),to=$('#mTo'),level=$('#mLevel');
  on.checked=monOn(); turn.value=String(MON.turns.includes(monGet('monitorTurn',0))?monGet('monitorTurn',0):0); dim.checked=localStorage.getItem('monitorDim')==='1';
  from.value=monClock(monGet('monitorDimFrom',MON.from)); to.value=monClock(monGet('monitorDimTo',MON.to));
  level.value=String(MON.levels.some(l=>l[0]===monGet('monitorDimLevel',MON.level))?monGet('monitorDimLevel',MON.level):MON.level);
  const draw=()=>{$('#mMore').style.display=on.checked?'':'none';$('#mNight').style.display=dim.checked?'':'none';
    const w=[];
    if(+turn.value>0)w.push(walls.length<2?'There is one wall, so it stays. Walls take turns once there are two or more.':'A wall stays for at least 30 seconds after the screen is touched.');
    if(dim.checked)w.push('At night the picture is darkened, because a web page cannot turn the screen itself down. A touch brings it back for a minute.');
    w.push(canWake&&secure?'The screen is kept on while this page is in front.':'This browser does not keep the screen on for this page'+(secure?'':', which it does only at an https address')+'. Set the device itself not to sleep.');
    $('#mWords').innerHTML=w.map(esc).join('<br>')};
  const keep=()=>{localStorage.setItem('monitorMode',on.checked?'1':'0');localStorage.setItem('monitorTurn',turn.value);localStorage.setItem('monitorDim',dim.checked?'1':'0');
    if(from.value)localStorage.setItem('monitorDimFrom',monMinute(from.value));if(to.value)localStorage.setItem('monitorDimTo',monMinute(to.value));localStorage.setItem('monitorDimLevel',level.value);
    monShown=Date.now()/1000;draw();monLook()};
  [on,turn,dim,from,to,level].forEach(e=>e.onchange=keep); draw();
  const full=$('#mFull'); if(full)full.onclick=()=>{(document.fullscreenElement?document.exitFullscreen():document.documentElement.requestFullscreen()).catch(()=>{})};
  $('#close').onclick=()=>dlg.close();
}
async function refresh(){try{state=await api('/api/state');watchOnly(state)}catch(e){app.innerHTML='<div class="center"><h1>Camdwell is not answering</h1><p>'+esc(e.message)+'</p><button onclick="refresh()">Try Again</button></div>';return}
  if(state.needsSetup)passwordScreen(true);else if(!state.signedIn)passwordScreen(false);else wall()}
refresh();
</script></body></html>
"""#
}

extension Web {
    /// The page's small picture in a browser's tab: the same one as camdwell.com's.
    static let icon = #"""
<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1024 1024">
<rect width="1024" height="1024" rx="224" fill="#0a1230"/>
<g transform="translate(512 512) scale(1.12) translate(-512 -538)">
<polygon points="145,455 330,200 700,410 510,665" fill="#132a5e"/>
<polygon points="145,455 510,665 510,875 145,660" fill="#1a3876"/>
<polygon points="510,665 700,410 880,455 880,665 510,875" fill="#152f66"/>
<polygon points="211,435 344,252 432,302 299,486" fill="#f5a623"/><polygon points="321,498 454,315 541,365 408,549" fill="#f5a623"/><polygon points="430,561 563,378 651,428 518,612" fill="#f5a623"/>
<g fill="none" stroke="#5cc0ff" stroke-width="34" stroke-linejoin="round" stroke-linecap="round">
<polygon points="145,455 330,200 700,410 510,665"/>
<polyline points="700,410 880,455 880,665 510,875 145,660 145,455"/>
<line x1="510" y1="665" x2="510" y2="875"/>
</g>
<circle cx="510" cy="748" r="46" fill="#ff8528"/>
</g>
</svg>
"""#
}
