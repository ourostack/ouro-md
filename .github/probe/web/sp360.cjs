const {webkit}=require('playwright');
const http=require('http'),fs=require('fs'),path=require('path');
const D={one:[' line one\n\nAfter\n','line one'],three:['Top\n\n   line one\n\nAfter\n','line one'],elsewhere:[' line one\n\nAfter\n','After'],underlist:['- item\n\n  line one\n\nAfter\n','line one'],nested:['- item\n    - inner one\n\nAfter\n','inner one'],code4:['Top\n\n    code one\n    code two\n\nAfter\n','code one'],tab:['Top\n\n\tcode one\n\nAfter\n','code one'],codefar:['Top\n\n    code one\n\nAfter\n','After']};
const A=['type','paste','delete','enter','mid'];
(async()=>{const srv=http.createServer((q,r)=>{const p=process.env.ROOT+decodeURIComponent(q.url.split('?')[0]);try{const b=fs.readFileSync(p);r.setHeader('content-type',{'.html':'text/html','.js':'text/javascript','.css':'text/css'}[path.extname(p)]||'application/octet-stream');r.end(b)}catch{r.statusCode=404;r.end()}}).listen(0);
const b=await webkit.launch({timeout:300000});let bad={};
for(const v of ['main','p392']){bad[v]=0;const pg=await b.newPage({viewport:{width:1000,height:640}});pg.on('pageerror',e=>console.log('ERR',e.message));
await pg.addInitScript(()=>{Object.defineProperty(window,'webkit',{value:{messageHandlers:{ouro:{postMessage(){}}}}})});
await pg.goto(`http://localhost:${srv.address().port}/${v}/index.html`);await pg.waitForFunction(()=>window.__ouroEditor);
for(const d in D)for(const a of A){const [doc,w]=D[d];
await pg.evaluate(async([doc,w,mid])=>{const P=x=>new Promise(d=>setTimeout(d,x));window.ouro.setMode('ir');await P(400);window.ouro.setValue(doc);await P(900);window.ouro.setMode('sv');await P(900);const i=window.__ouroEditor.vditor,e=i.sv.element;e.focus();const k=document.createTreeWalker(e,4);while(k.nextNode()){const at=k.currentNode.data.indexOf(w);if(at>=0){getSelection().collapse(k.currentNode,at+(mid?2:w.length));break}}await P(300)},[doc,w,a==='mid']);
if(a==='type'||a==='mid')await pg.keyboard.type('X');if(a==='delete')await pg.keyboard.press('Backspace');if(a==='enter')await pg.keyboard.press('Enter');
if(a==='paste')await pg.evaluate(()=>{const d=new DataTransfer();d.setData('text/plain','mine');const n=getSelection().anchorNode;(n.nodeType===1?n:n.parentElement).dispatchEvent(new ClipboardEvent('paste',{bubbles:true,cancelable:true,clipboardData:d}))});
await pg.waitForTimeout(1300);const got=await pg.evaluate(()=>window.ouro.getValue());
const n=doc.indexOf(w)+w.length,m=n-w.length+2;const want={type:doc.slice(0,n)+'X'+doc.slice(n),paste:doc.slice(0,n)+'mine'+doc.slice(n),delete:doc.slice(0,n-1)+doc.slice(n),enter:null,mid:doc.slice(0,m)+'X'+doc.slice(m)}[a];
await pg.evaluate(()=>window.ouro.undo());await pg.waitForTimeout(900);const un=await pg.evaluate(()=>window.ouro.getValue());
const lead=want===null?got.startsWith(doc.slice(0,n)):got.trimEnd()===want.trimEnd(),back=un.trimEnd()===doc.trimEnd();if(!lead||!back)bad[v]++;
console.log(`S360 ${v} ${d} ${a} ${lead?'ok':'BAD'} undo ${back?'ok':'BAD'} ${lead&&want!==null?'':JSON.stringify(got)}${back?'':' undone '+JSON.stringify(un)}`)}
await pg.close()}console.log('S360 total bad',JSON.stringify(bad));await b.close();srv.close()})().catch(e=>{console.log(e);process.exit(1)});
