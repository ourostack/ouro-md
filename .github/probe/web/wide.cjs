const {webkit}=require('playwright');
const http=require('http'),fs=require('fs'),path=require('path');
const L=Array.from({length:60},(_,i)=>`Harbour ${i+1} `+'word '.repeat(22)).concat('zebra').join('\n');
const T={wrapped:'\n\n<pre><code style="white-space: pre-wrap">'+L+'</code></pre>',fenced:'\n\n```\n'+L+'\n```'};
(async()=>{const srv=http.createServer((q,r)=>{const p=process.env.ROOT+decodeURIComponent(q.url.split('?')[0]);try{const b=fs.readFileSync(p);r.setHeader('content-type',{'.html':'text/html','.js':'text/javascript','.css':'text/css'}[path.extname(p)]||'application/octet-stream');r.end(b)}catch{r.statusCode=404;r.end()}}).listen(0);
const b=await webkit.launch({timeout:300000});
for(const root of ['before','fix'])for(const k in T)for(const up of [false,true]){const pg=await b.newPage({viewport:{width:900,height:600}});pg.on('pageerror',e=>console.log('ERR',e.message));
await pg.addInitScript(()=>{Object.defineProperty(window,'webkit',{value:{messageHandlers:{ouro:{postMessage(){}}}}})});
await pg.goto(`http://localhost:${srv.address().port}/${root}/index.html`);await pg.waitForFunction(()=>window.__ouroEditor);
await pg.evaluate(async()=>{const P=x=>new Promise(d=>setTimeout(d,x));window.ouro.setMode('sv');await P(700);window.ouro.setValue('Before.\n');await P(1000);const i=window.__ouroEditor.vditor,e=i[i.currentMode].element;e.focus();getSelection().selectAllChildren(e);getSelection().collapseToEnd();await P(1200)});
const see=w=>pg.evaluate(w=>{const c=[...document.querySelectorAll('.vditor-preview pre > code')].pop(),p=document.querySelector('.vditor-preview');return `${w}: code ${c.scrollTop|0}/${c.scrollHeight-c.clientHeight} preview ${p.scrollTop|0}/${p.scrollHeight-p.clientHeight}`},w);
await pg.evaluate(t=>{const d=new DataTransfer();d.setData('text/plain',t);const n=getSelection().anchorNode;(n.nodeType===1?n:n.parentElement).dispatchEvent(new ClipboardEvent('paste',{bubbles:true,cancelable:true,clipboardData:d}))},T[k]);
await pg.waitForTimeout(3000);const out=[await see('paste')];
if(up){await pg.evaluate(()=>{[...document.querySelectorAll('.vditor-preview pre > code')].pop().scrollTop=5});await pg.waitForTimeout(300)}
for(const w of [1300,800]){await pg.setViewportSize({width:w,height:600});await pg.waitForTimeout(1500);out.push(await see('at '+w))}
console.log(`WIDE ${root} ${k}${up?' scrolled up':''} | `+out.join(' | '));await pg.close()}
await b.close();srv.close()})().catch(e=>{console.log(e);process.exit(1)});
