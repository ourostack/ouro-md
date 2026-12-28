const {webkit}=require('playwright');
const http=require('http'),fs=require('fs'),path=require('path');
const D={plain:'---\n\nBoat harbour here\n\nAfter\n',tight:'---\nBoat harbour here\n\nAfter\n',crlf:'---\r\n\r\nBoat harbour here\r\n\r\nAfter\r\n',spaces:'---  \n\nBoat harbour here\n\nAfter\n',long:'-----\n\nBoat harbour here\n\nAfter\n',list:'---\n\n- Boat harbour here\n- two\n\nAfter\n',heading:'---\n\n# Boat harbour here\n\nAfter\n',table:'---\n\n| a \\| b | c |\n| --- | --- |\n| Boat harbour here | d |\n\nAfter\n',closed:'---\ntitle: Boat\n---\n\nBoat harbour here\n\nAfter\n',later:'---\n\nBoat harbour here\n\n---\n\nAfter\n',words:'---x marks\n\nBoat harbour here\n\nAfter\n',tab:'\n \n---\t\n\nBoat harbour here\n\nAfter\n',only:'---\n\nharbour Boat After\n',blankfirst:'\n---\n\nBoat harbour here\n\nAfter\n'};
const A=['paste','type','enter','undo','typeAtTop','svType','svBack'];
(async()=>{const srv=http.createServer((q,r)=>{const p=process.env.ROOT+decodeURIComponent(q.url.split('?')[0]);try{const b=fs.readFileSync(p);r.setHeader('content-type',{'.html':'text/html','.js':'text/javascript','.css':'text/css'}[path.extname(p)]||'application/octet-stream');r.end(b)}catch{r.statusCode=404;r.end()}}).listen(0);
const b=await webkit.launch({timeout:300000});
for(const v of ['main','p411']){const pg=await b.newPage({viewport:{width:1000,height:640}});pg.on('pageerror',e=>console.log('ERR',e.message));
await pg.addInitScript(()=>{Object.defineProperty(window,'webkit',{value:{messageHandlers:{ouro:{postMessage(){}}}}})});
await pg.goto(`http://localhost:${srv.address().port}/${v}/index.html`);await pg.waitForFunction(()=>window.__ouroEditor);
const put=(w,sv)=>pg.evaluate(async([w,sv])=>{const i=window.__ouroEditor.vditor,e=i[sv?'sv':'ir'].element;(sv?e:e.querySelector('.vditor-reset')||e).focus();const k=document.createTreeWalker(e,4);while(k.nextNode()){const at=k.currentNode.data.indexOf(w);if(at>=0){getSelection().collapse(k.currentNode,at);return}}},[w,sv]);
const get=()=>pg.evaluate(()=>window.ouro.getValue());
for(const d in D)for(const a of A){const doc=D[d];
await pg.evaluate(async doc=>{const P=x=>new Promise(d=>setTimeout(d,x));window.ouro.setMode('ir');await P(300);window.ouro.setValue(doc);await P(700)},doc);
const sv=a.startsWith('sv');let note='';
if(sv){await pg.evaluate(()=>window.ouro.setMode('sv'));await pg.waitForTimeout(800);note=' preview '+JSON.stringify(await pg.evaluate(()=>document.querySelector('.vditor-preview .vditor-reset')?.innerHTML.slice(0,110)))}
await put('harbour',sv);await pg.waitForTimeout(200);
if(a==='paste'||a==='undo')await pg.evaluate(()=>{const d=new DataTransfer();d.setData('text/plain','x');const n=getSelection().anchorNode;(n.nodeType===1?n:n.parentElement).dispatchEvent(new ClipboardEvent('paste',{bubbles:true,cancelable:true,clipboardData:d}))});
else if(a==='enter')await pg.keyboard.press('Enter');else if(a==='typeAtTop'){await put('Boat',false);await pg.keyboard.type('x')}else await pg.keyboard.type('x');
await pg.waitForTimeout(1200);
if(a==='undo'){await pg.evaluate(()=>window.ouro.undo());await pg.waitForTimeout(700)}
if(a==='svBack'){await pg.evaluate(()=>window.ouro.setMode('ir'));await pg.waitForTimeout(700);await put('After',false);await pg.keyboard.type('y');await pg.waitForTimeout(1200)}
const got=await get(),head=doc.trimStart().split(/\r?\n/)[0].trim().replace(/^-+$/,'---');console.log(`R409 ${v} ${d} ${a} ${d==='closed'||d==='later'?'':got.trimStart().startsWith(head+'\n\n')&&(got.match(/^---$/gm)||[]).length===(d==='words'?0:1)?'ok':'BAD'} ${JSON.stringify(await get())} fm ${await pg.evaluate(()=>!!document.querySelector('.vditor-ir [data-type="yaml-front-matter"]'))}${note}`)}
await pg.evaluate(async()=>{const P=x=>new Promise(d=>setTimeout(d,x));window.ouro.setMode('ir');await P(300);window.ouro.setValue('Boat harbour here\n\nAfter\n');await P(700)});await put('Boat',false);
await pg.evaluate(()=>{const d=new DataTransfer();d.setData('text/plain','---\n\nTop\n\n');const n=getSelection().anchorNode;(n.nodeType===1?n:n.parentElement).dispatchEvent(new ClipboardEvent('paste',{bubbles:true,cancelable:true,clipboardData:d}))});await pg.waitForTimeout(1200);const p1=await get();await put('harbour',false);await pg.keyboard.type('x');await pg.waitForTimeout(1200);console.log(`R409 ${v} pasteTop ${JSON.stringify(p1)} then ${JSON.stringify(await get())}`);

for(const m of ['sv','ir'])for(const [k,t] of [['fm','---\ntitle: Boat\n---\n\nWords'],['fmgap','---\ntitle: Boat\n\ntags: x\n---\n\nWords'],['rule','---\n\nWords']]){await pg.evaluate(async m=>{const P=x=>new Promise(d=>setTimeout(d,x));window.ouro.setMode(m);await P(700);window.ouro.setValue('');await P(700);const i=window.__ouroEditor.vditor,e=i[i.currentMode].element;e.focus();getSelection().selectAllChildren(e);getSelection().collapseToEnd()},m);
for(const c of t){await pg.keyboard.press(c==='\n'?'Enter':c===' '?'Space':c);await pg.waitForTimeout(60)}await pg.waitForTimeout(1200);console.log(`R409 ${v} typed ${m} ${k} ${JSON.stringify(await get())} preview fm ${await pg.evaluate(()=>!!document.querySelector('.vditor-preview .vditor-yml-front-matter'))} fm ${await pg.evaluate(()=>!!document.querySelector('.vditor-ir [data-type="yaml-front-matter"]'))}`)}
await pg.close()}await b.close();srv.close()})().catch(e=>{console.log(e);process.exit(1)});
