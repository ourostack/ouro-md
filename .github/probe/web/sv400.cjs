const {webkit}=require('playwright');
const http=require('http'),fs=require('fs'),path=require('path');
const doc=Array.from({length:40},(_,i)=>`Paragraph ${i+1}.`).join('\n\n')+'\n';
const H=Array.from({length:30},(_,i)=>`Harbour ${i+1}`).concat('zebra');
const T={code:'\n\n```\n'+H.join('\n')+'\n```',lines:'\n\n'+H.join('\n\n')};
(async()=>{const srv=http.createServer((q,r)=>{const p=process.env.ROOT+decodeURIComponent(q.url.split('?')[0]);try{const b=fs.readFileSync(p);r.setHeader('content-type',{'.html':'text/html','.js':'text/javascript','.css':'text/css'}[path.extname(p)]||'application/octet-stream');r.end(b)}catch{r.statusCode=404;r.end()}}).listen(0);
const b=await webkit.launch({timeout:300000});
for(const size of [[1000,640],[900,500]])for(const k in T){const pg=await b.newPage({viewport:{width:size[0],height:size[1]}});pg.on('pageerror',e=>console.log('ERR',e.message));
await pg.addInitScript(()=>{Object.defineProperty(window,'webkit',{value:{messageHandlers:{ouro:{postMessage(){}}}}})});
await pg.goto(`http://localhost:${srv.address().port}/fix/index.html`);await pg.waitForFunction(()=>window.__ouroEditor);
await pg.evaluate(async doc=>{const P=x=>new Promise(d=>setTimeout(d,x));window.ouro.setMode('sv');await P(700);window.ouro.setValue(doc);await P(1000);const i=window.__ouroEditor.vditor,e=i[i.currentMode].element;e.focus();getSelection().selectAllChildren(e);getSelection().collapseToEnd();await P(1200)},doc);
const see=w=>pg.evaluate(w=>{const p=document.querySelector('.vditor-preview'),k=document.createTreeWalker(p,4);let n;while(k.nextNode())if(k.currentNode.data.includes('zebra'))n=k.currentNode;if(!n)return w+' none';const s=p.getBoundingClientRect(),a=document.createRange(),z=document.createRange();a.selectNodeContents(n);const i=n.data.lastIndexOf('zebra');z.setStart(n,i);z.setEnd(n,i+5);const f=r=>{const q=r.getBoundingClientRect();return [q.top|0,q.bottom|0]};const c=n.parentElement.closest('pre > code'),q=c&&c.getBoundingClientRect();return `${w} box ${q?[q.top|0,q.bottom|0,c.scrollTop|0]:'-'} preview ${[s.top|0,s.bottom|0]} node ${f(a)} (${n.data.length} chars) word ${f(z)} scroll ${p.scrollTop|0}/${p.scrollHeight-p.clientHeight}`},w);
await pg.evaluate(t=>{const d=new DataTransfer();d.setData('text/plain',t);const n=getSelection().anchorNode;(n.nodeType===1?n:n.parentElement).dispatchEvent(new ClipboardEvent('paste',{bubbles:true,cancelable:true,clipboardData:d}))},T[k]);
await pg.waitForTimeout(3000);console.log(`SEE ${size} ${k} `+await see('paste'));
await pg.evaluate(()=>window.ouro.undo());await pg.waitForTimeout(1500);await pg.evaluate(()=>window.ouro.redo());await pg.waitForTimeout(3000);console.log(`SEE ${size} ${k} `+await see('redo'));await pg.keyboard.type('Q');await pg.waitForTimeout(2500);console.log(`SEE ${size} ${k} `+await see('typed'));await pg.close()}
await b.close();srv.close()})().catch(e=>{console.log(e);process.exit(1)});
