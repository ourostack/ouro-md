const {webkit}=require('playwright');
const http=require('http'),fs=require('fs'),path=require('path');
const list='* item one\n* item two\n* item three\n\nLast line\n';
const long=Array.from({length:40},(_,i)=>`Paragraph ${i+1}, about boats.`).join('\n\n')+'\n';
const L=Array.from({length:30},(_,i)=>`Line ${i+1}`).join('\n\n')+'\n\nzebra';
(async()=>{const srv=http.createServer((q,r)=>{const p=process.env.ROOT+decodeURIComponent(q.url.split('?')[0]);try{const b=fs.readFileSync(p);r.setHeader('content-type',{'.html':'text/html','.js':'text/javascript','.css':'text/css'}[path.extname(p)]||'application/octet-stream');r.end(b)}catch{r.statusCode=404;r.end()}}).listen(0);
const b=await webkit.launch({timeout:300000});
for(const v of (process.argv[2]||'fix').split(',')){const pg=await b.newPage({viewport:{width:1000,height:640}});pg.on('pageerror',e=>console.log('ERR',e.message));pg.on('console',m=>console.log('LOG',m.text()));
await pg.addInitScript(()=>{Object.defineProperty(window,'webkit',{value:{messageHandlers:{ouro:{postMessage(){}}}}})});
const load=async(m,doc)=>{await pg.goto(`http://localhost:${srv.address().port}/${v}/index.html`);await pg.waitForFunction(()=>window.__ouroEditor);await pg.evaluate(async([m,doc])=>{const P=x=>new Promise(d=>setTimeout(d,x));window.ouro.setMode(m);await P(700);window.ouro.setValue(doc);const i=window.__ouroEditor.vditor,e=i[i.currentMode].element;e.focus();getSelection().collapse(e,0);await P(1400)},[m,doc])};
const caret=(w,o)=>pg.evaluate(async([w,o])=>{const i=window.__ouroEditor.vditor,e=i[i.currentMode].element;e.focus();const k=document.createTreeWalker(e,4);while(k.nextNode()){const a=k.currentNode.data.indexOf(w);if(a>=0){getSelection().collapse(k.currentNode,a+o);break}}await new Promise(d=>setTimeout(d,600))},[w,o]);
const paste=t=>pg.evaluate(t=>{const d=new DataTransfer();d.setData('text/plain',t);const n=getSelection().anchorNode;(n.nodeType===1?n:n.parentElement).dispatchEvent(new ClipboardEvent('paste',{bubbles:true,cancelable:true,clipboardData:d}))},t);
const val=()=>pg.evaluate(()=>JSON.stringify(window.ouro.getValue()));
const html=()=>pg.evaluate(()=>{const i=window.__ouroEditor.vditor;return i[i.currentMode].element.innerHTML});
const where=()=>pg.evaluate(()=>{const s=getSelection(),q=s.rangeCount&&s.getRangeAt(0).getBoundingClientRect();return JSON.stringify([(s.focusNode&&s.focusNode.textContent||'').slice(0,40),s.focusOffset,q&&q.top|0,document.scrollingElement.scrollTop|0])});
for(const t of ['- a\n- b\n\nmore text','- a\n- b\n\n| x |\n| --- |\n| y |','- a\n- b']){await load('ir',list);await caret('item two',8);
console.log(`\n${v} LIST ${JSON.stringify(t)} html0`,await html());
await pg.evaluate(t=>{const l=window.__ouroEditor.vditor.lute;console.log('blocks',l.Md2VditorIRDOM(t));const r=document.querySelector('.vditor-ir .vditor-reset');window.__m&&window.__m.disconnect();window.__m=new MutationObserver(x=>x.forEach(y=>y.addedNodes.length&&console.log('ADD',y.target.nodeName,[...y.addedNodes].map(n=>n.outerHTML||n.data).join(' ~ '))));window.__m.observe(r,{childList:true,subtree:true})},t);
await paste(t);await pg.waitForTimeout(30);console.log(' 30ms',await html());await pg.waitForTimeout(1500);await pg.evaluate(()=>window.__m.disconnect());console.log(' value',await val(),await where());await pg.keyboard.type('Q');await pg.waitForTimeout(900);console.log(' typed',await val());await pg.evaluate(()=>window.ouro.undo());await pg.waitForTimeout(500);await pg.evaluate(()=>window.ouro.undo());await pg.waitForTimeout(500);console.log(' undone',await val(),await where())}
for(const m of ['ir','sv'])for(const how of ['end','mid','replace','scrolled','typed']){await load(m,long);await caret(how==='mid'||how==='replace'?'Paragraph 20,':'Paragraph 40, about boats.',how==='mid'||how==='replace'?9:26);
if(how==='replace')await pg.evaluate(()=>{const s=getSelection();s.setBaseAndExtent(s.anchorNode,s.anchorOffset,s.anchorNode,s.anchorOffset+3)});
if(how==='typed')await pg.keyboard.type(' heron');else await paste(how==='mid'||how==='replace'?'a word':'\n\n'+L);await pg.waitForTimeout(1500);
if(how==='scrolled'){await pg.evaluate(()=>{const i=window.__ouroEditor.vditor;document.scrollingElement.scrollTop=0;i[i.currentMode].element.scrollTop=0});await pg.waitForTimeout(500)}
await pg.evaluate(()=>window.ouro.undo());await pg.waitForTimeout(700);const w=await where();await pg.keyboard.type('Q');await pg.waitForTimeout(700);const g=JSON.parse(await val()),k=g.indexOf('Q');console.log(`${v} ${m} UNDO ${how} at ${w} typed ${JSON.stringify(g.slice(Math.max(0,k-40),k+20))} rest-same ${g.replace('Q','').trim()===long.trim()}`)}
await pg.close()}await b.close();srv.close()})().catch(e=>{console.log(e);process.exit(1)});
