const {webkit}=require('playwright');
const http=require('http'),fs=require('fs'),path=require('path');
const doc='# A heading\n\nBoat harbour here\n\n* item one\n* item two\n* item three\n\n| h |\n| --- |\n| cellword |\n\nBefore code\n\n```js\nlet boat = 1\nlet pier = 2\n```\n\nLast line\n';
const olddoc=Array.from({length:40},(_,i)=>`Paragraph ${i+1}.`).join('\n\n')+'\n';
const T='\n\n| Boat | Colour |\n| --- | --- |\n'+Array.from({length:30},(_,i)=>`| Boat ${i+1} | Green |`).join('\n')+'\n| zebra | Red |';
const K='\n\n```\n'+Array.from({length:30},(_,i)=>`code ${i+1}`).join('\n')+'\nzebra code\n```';
const L=Array.from({length:30},(_,i)=>`Line ${i+1}`).join('\n\n')+'\n\nzebra';
const ST='\n\n| Boat | Colour |\n| --- | --- |\n| zebra | Red |';
const R='one\ntwo\n\nthree';
const C=[['plain','mid para',R],['plain','start para',R],['plain','sel words',R],['plain','sel into code',R],['plain','sel address','www.example.com\n'],['plain','mid address','https://example.com\n'],['plain','li list then words','- a\n- b\n\nmore text'],['paste','li list then words','- a\n- b\n\nmore text'],['paste','li list then table','- a\n- b\n\n| x |\n| --- |\n| y |'],['plain','li words',R],['plain','in heading',R],['plain','in cell',R],['plain','in code',R],['paste','rule','Some words\n\n---'],['paste','rule then words','---\n\nSome words'],['paste','middle table',ST]];
(async()=>{const srv=http.createServer((q,r)=>{const p=process.env.ROOT+decodeURIComponent(q.url.split('?')[0]);try{const b=fs.readFileSync(p);r.setHeader('content-type',{'.html':'text/html','.js':'text/javascript','.css':'text/css'}[path.extname(p)]||'application/octet-stream');r.end(b)}catch{r.statusCode=404;r.end()}}).listen(0);
const b=await webkit.launch({timeout:300000});
for(const v of (process.argv[2]||'fix').split(',')){const pg=await b.newPage({viewport:{width:1000,height:640}});pg.setDefaultTimeout(240000);pg.on('pageerror',e=>console.log('ERR',e.message));
await pg.addInitScript(()=>{window.webkit=window.webkit||{};try{window.webkit.messageHandlers={ouro:{postMessage(){}}}}catch(e){Object.defineProperty(window,'webkit',{value:{messageHandlers:{ouro:{postMessage(){}}}}})}});
await pg.goto(`http://localhost:${srv.address().port}/${v}/index.html`);await pg.waitForFunction(()=>window.__ouroEditor);
for(const m of ['ir','sv'])for(const [how,name,t] of C){
await pg.evaluate(async([m,doc,name])=>{const P=x=>new Promise(d=>setTimeout(d,x));window.ouro.setMode(m);await P(700);window.ouro.setValue(doc);await P(500);const i=window.__ouroEditor.vditor,e=i[i.currentMode].element;e.focus();getSelection().selectAllChildren(e);getSelection().collapseToEnd();const F=x=>{const w=document.createTreeWalker(e,NodeFilter.SHOW_TEXT);let t;while((t=w.nextNode())&&!t.data.includes(x));return [t,t.data.indexOf(x)]};const S=getSelection();const g=(x,k)=>{const [t,i]=F(x);S.collapse(t,i+k)};
if(name=='mid para'||name=='mid address')g('Boat harbour',5);if(name=='start para')g('Boat harbour',0);if(/^sel (words|address)/.test(name)){const [t,i]=F('Boat harbour');S.setBaseAndExtent(t,i+5,t,i+12)}if(name=='sel into code'){const [t,i]=F('Before code'),[u,j]=F('let boat');S.setBaseAndExtent(t,i+7,u,j+4)}if(/^li/.test(name))g('item two',8);if(name=='in heading')g('A heading',9);if(name=='in cell')g('cellword',8);if(name=='in code')g('let boat',8);if(/middle/.test(name))g('Boat harbour',12);await P(1000)},[m,doc,name]);
const st=()=>pg.evaluate(()=>{const s=getSelection(),r=s.rangeCount&&s.getRangeAt(0),q=r&&r.getBoundingClientRect(),n=s.focusNode;const D=(n,o)=>n&&((n.parentElement&&n.parentElement.tagName)+'>'+n.nodeName+' '+JSON.stringify((n.textContent||'').slice(0,25))+'@'+o);const all=(document.scrollingElement.scrollTop|0)+'/'+[...document.querySelectorAll('*')].filter(e=>e.scrollTop>0).map(e=>(e.className||e.tagName)+':'+(e.scrollTop|0)).join();return `collapsed=${s.isCollapsed} rect=${q?[q.top|0,q.height|0]:'-'} a=${D(s.anchorNode,s.anchorOffset)} f=${D(n,s.focusOffset)} scroll=${all}`});
await pg.evaluate(n=>{window.__mid=/middle|url|words/.test(n)},name);const before=await st();
await pg.evaluate(([how,t])=>{const i=window.__ouroEditor.vditor,e=i[i.currentMode].element;if(how==='plain')return window.ouro.insertText(t);const d=new DataTransfer();d.setData('text/plain',t);const n=getSelection().anchorNode;(n.nodeType===1?n:n.parentElement).dispatchEvent(new ClipboardEvent('paste',{clipboardData:d,bubbles:true,cancelable:true}))},[how,t]);
await pg.waitForTimeout(2000);console.log(`\n${v} ${m} ${how} ${name}\n  before ${before}\n  after  ${await st()}`);
const tail=()=>pg.evaluate(()=>{const g=window.ouro.getValue();const z=g.indexOf('Paragraph 19.');return JSON.stringify(g)});
console.log('  value',await tail());await pg.keyboard.type('Q');await pg.waitForTimeout(700);console.log('  typed',await tail());
await pg.evaluate(()=>window.ouro.undo());await pg.waitForTimeout(700);await pg.evaluate(()=>window.ouro.undo());await pg.waitForTimeout(700);console.log('  undone',await tail(),await st())}
await pg.close()}await b.close();srv.close()})().catch(e=>{console.log(e);process.exit(1)});
