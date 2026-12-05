const browserPage =
    r'''<!doctype html><html lang="zh-CN"><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>YanYi快传 · 网页助手</title>
<style>*{box-sizing:border-box}body{margin:0;background:#edf2ef;color:#17342e;font:16px system-ui,sans-serif}main{max-width:820px;margin:auto;min-height:100dvh;background:white;display:flex;flex-direction:column}header,footer{padding:18px 24px}header{border-bottom:1px solid #dce5e1;display:flex;align-items:center;justify-content:space-between}h1{margin:0;font-size:22px}small{color:#586d64}button,.action{font:inherit;background:#176d59;color:white;border:0;border-radius:8px;padding:8px 14px;cursor:pointer}header button,.action{background:#e5f2ec;color:#175747}#items{flex:1;padding:20px;display:flex;flex-direction:column;gap:10px}.entry{max-width:80%;background:#edf2ef;padding:10px 14px;border-radius:12px;overflow-wrap:anywhere;white-space:pre-wrap}.mine{align-self:flex-end;background:#d8f2dd}.entry a{color:inherit}footer{border-top:1px solid #dce5e1;display:flex;gap:8px;flex-wrap:wrap}input[type=text]{font:inherit;min-width:100px;flex:1;padding:8px;border:1px solid #baccc3;border-radius:8px}#status{width:100%;font-size:14px;color:#496456}</style>
<main><header><div><h1>YanYi快传</h1><small id="peer">正在连接手机…</small></div><button id="move" hidden>沿用此会话的固定链接</button><button id="rename">设置电脑型号</button></header><section id="items" aria-live="polite"></section><footer><label class="action">选择文件<input type="file" id="files" multiple hidden></label><input type="text" id="msg" placeholder="输入消息" maxlength="4000"><button id="send">发送</button><span id="status" role="status"></span></footer></main>
<script>
const $=id=>document.getElementById(id), status=s=>{$('status').textContent=s};
const [linkInvite,ticket]=location.hash.slice(1).split('~');
const invite=linkInvite||localStorage.yyInvite||'';if(invite)localStorage.yyInvite=invite;
if(!ticket)history.replaceState(null,'',location.pathname);
let key=localStorage.yyBrowser;
if(!key){key=Array.from(crypto.getRandomValues(new Uint8Array(24)),b=>b.toString(16).padStart(2,'0')).join('');localStorage.yyBrowser=key}
let useDiscovery=false;async function model(){useDiscovery=false;if(localStorage.yyModel)return localStorage.yyModel;
try{const m=(await navigator.userAgentData.getHighEntropyValues(['model'])).model;if(m)return m}catch{}
useDiscovery=true;const ua=navigator.userAgent;return /Windows/.test(ua)?'Windows 电脑':/Macintosh/.test(ua)?'Mac 电脑':/Linux/.test(ua)?'Linux 电脑':'网页设备'}
let migration=ticket;
async function join(){
  if(migration){
    const transfer=await fetch('/resume',{method:'POST',headers:{'x-invite':invite,'x-ticket':migration}});
    if(!transfer.ok)throw Error('固定链接已过期，请返回原页面重新生成');
    const previous=await transfer.json();key=localStorage.yyBrowser=previous.key;localStorage.yyModel=previous.model;
    migration=null;history.replaceState(null,'',location.pathname);
  }
  const response=await fetch('/join?name='+encodeURIComponent(await model())+'&auto='+(useDiscovery?'1':'0'),{method:'POST',headers:{'x-invite':invite,'x-browser':key}});if(!response.ok)throw Error('请重新打开手机上显示的完整链接');$('peer').textContent=await response.json()}
const database = new Promise((resolve,reject)=>{
  const request=indexedDB.open('YanYi-mail-'+invite,1);
  request.onupgradeneeded=()=>{for(const name of ['incoming','outgoing'])request.result.createObjectStore(name,{keyPath:'id'})};
  request.onsuccess=()=>resolve(request.result);request.onerror=()=>reject(request.error);
});
async function storage(store,method,value){
  const db=await database;
  return new Promise((resolve,reject)=>{
    const tx=db.transaction(store,method==='getAll'?'readonly':'readwrite');
    const request=method==='getAll'?tx.objectStore(store).getAll():tx.objectStore(store)[method](value);
    tx.oncomplete=()=>resolve(request.result);tx.onabort=tx.onerror=()=>reject(tx.error);
  });
}
const objectUrls=new Map();
let online=false,working=false,cachedName=localStorage.yyLastName||'电脑';
function msgId(){return Array.from(crypto.getRandomValues(new Uint8Array(24)),b=>b.toString(16).padStart(2,'0')).join('')}
async function render(){
  const [saved,outgoing]=await Promise.all([storage('incoming','getAll'),storage('outgoing','getAll')]);
  const all=new Map(saved.map(i=>[i.id,i]));
  for(const item of outgoing)if(!all.has(item.id))all.set(item.id,item);
  $('peer').textContent=cachedName+' · '+(online?'在线':'离线');
  $('items').replaceChildren(...[...all.values()].sort((a,b)=>a.time-b.time).map(i=>{
    const row=document.createElement('div');row.className='entry'+(i.mine?' mine':'');
    if(i.file){const a=document.createElement('a');
      if(i.blob){if(!objectUrls.has(i.id))objectUrls.set(i.id,URL.createObjectURL(i.blob));a.href=objectUrls.get(i.id);a.download=i.name}
      else a.href='/file?id='+encodeURIComponent(i.id);
      a.textContent='↓ '+i.name;row.append(a);
    }else row.textContent=i.name;
    if(i.pending){const small=document.createElement('small');small.textContent=' · 待投递';row.append(small)}
    return row;
  }));
}
async function sync(){
  if(working)return;working=true;
  try{
    if(!online)await join();
    let r=await fetch('/items');
    if(r.status===403){await join();r=await fetch('/items')}
    if(!r.ok)throw Error();
    const data=await r.json();online=true;cachedName=data.name;localStorage.yyLastName=cachedName;
    const old=new Map((await storage('incoming','getAll')).map(i=>[i.id,i]));
    const ack=[];
    for(const [index,i] of data.items.entries()){
      if(!old.has(i.id)){
        let blob=null;
        if(i.file&&!i.mine){const response=await fetch('/file?id='+encodeURIComponent(i.id));if(!response.ok)throw Error();blob=await response.blob()}
        await storage('incoming','put',{...i,blob,time:i.time||Date.now()+index});
      }
      if(!i.mine&&!i.delivered)ack.push(i.id);
    }
    while(ack.length){const response=await fetch('/ack?ids='+ack.splice(0,40).join(','),{method:'POST',headers:{'x-yanyi':'1'}});if(!response.ok)throw Error()}
    for(const i of (await storage('outgoing','getAll')).sort((a,b)=>a.time-b.time)){
      const response=await fetch(i.file?'/upload?name='+encodeURIComponent(i.name):'/text',{method:'POST',headers:{'x-yanyi':'1','x-operation':i.id},body:i.file?i.blob:i.name});
      if(!response.ok)throw Error();
      await storage('incoming','put',{...i,pending:false});await storage('outgoing','delete',i.id);
    }
    $('move').hidden=!data.stableHost || data.stableHost===location.hostname;
    status('已同步');
  }catch(e){online=false;status('连接中断或暂未同步，待投递内容保存在此浏览器')}
  finally{working=false;await render()}
}
async function enqueue(name,blob){
  await storage('outgoing','put',{id:msgId(),name,blob,file:!!blob,mine:true,pending:true,time:Date.now()});await render();
}
$('move').onclick=async()=>{
  if(working || (await storage('outgoing','getAll')).length){status('请等待当前内容同步完成');return}
  try{
    const r=await fetch('/move',{method:'POST',headers:{'x-yanyi':'1'}});
    if(!r.ok)throw Error();location.assign(await r.json());
  }catch{status('固定链接暂不可用，请继续使用当前地址')}
};
$('send').onclick=async()=>{const value=$('msg').value.trim();if(!value)return;
try{await enqueue(value,null);$('msg').value='';await sync()}catch(e){status('无法保存待投递消息：'+e.message)}};
$('msg').onkeydown=e=>{if(e.key==='Enter'&&!e.isComposing)$('send').click()};
$('files').onchange=async()=>{try{for(const f of $('files').files)await enqueue(f.name,f);await sync()}catch(e){status('无法保存待投递文件：'+e.message)}finally{$('files').value=''}};
$('rename').onclick=async()=>{const n=prompt('电脑型号',await model());if(n&&n.trim()){localStorage.yyModel=n.trim().slice(0,80);online=false;await sync()}};
render().then(sync).catch(e=>status('浏览器存储不可用：'+e.message));setInterval(()=>sync().catch(e=>status(e.message)),3000);window.addEventListener('online',sync);

</script></html>''';
