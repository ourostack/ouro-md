const {webkit}=require('playwright');
const http=require('http'),fs=require('fs'),path=require('path');
const para=n=>Array.from({length:14},(_,i)=>`Paragraph ${n}-${i+1} by the water.`).join('\n\n');
const DOC=`# Paper \`Boats\` and **loud** things

${para(1)}

## The [river](https://example.com/riverbank) {#riv}

- [x] pack lunch
- [ ] call harbour
- plain oar
  1. nested rope
  2. nested sail

${para(2)}

Under lined
-----------

Some **bold walrus** and *thin heron* and \`code otter\` and [linkword](https://example.com/a "Titled") end.

| Boat | Place |
| --- | --- |
| skiff | cove |
| canoe | delta |

\`\`\`js
const anchor = 1;
// 1. numbered comment
- dashed line
let mooring = 2;
\`\`\`

${para(3)}

> quoted pelican
> second gull

Odd :smile: emoji &amp; entity then marmot.

<h3>Raw heading</h3>

Note here[^1] and puffin.

[^1]: footed cormorant

### Same words

Same words again here.

${para(4)}

Same words again here.

$$
x^2
$$

${para(5)}

last kestrel
`;
const W=['Paragraph 1-9','lunch','harbour','oar','rope','sail','Paragraph 2-7 by','lined','walrus','heron','otter','linkword','skiff','delta','mooring','anchor','dashed','Paragraph 3-3','pelican','gull','marmot','puffin','cormorant','### Same','kestrel','river','water.'];
(async()=>{const srv=http.createServer((q,r)=>{const p=process.env.ROOT+decodeURIComponent(q.url.split('?')[0]);try{const b=fs.readFileSync(p);r.setHeader('content-type',{'.html':'text/html','.js':'text/javascript','.css':'text/css'}[path.extname(p)]||'application/octet-stream');r.end(b)}catch{r.statusCode=404;r.end()}}).listen(0);
const b=await webkit.launch({timeout:300000});const tot={};const say=(v,ok,m)=>{const k=v+(ok?' ok':' BAD');tot[k]=(tot[k]||0)+1;console.log(`D394 ${v} ${ok?'ok ':'BAD'} ${m}`)};
for(const v of ['main','p394']){const pg=await b.newPage({viewport:{width:1000,height:640}});pg.on('pageerror',e=>console.log('ERR',v,e.message));
await pg.addInitScript(()=>{Object.defineProperty(window,'webkit',{value:{messageHandlers:{ouro:{postMessage(m){if(m.type==='outline')window.__ol=m.items.map(i=>i.text);if(m.type==='ready')setTimeout(()=>window.ouro.focus(),5)}}}}})});
await pg.goto(`http://localhost:${srv.address().port}/${v}/index.html`);await pg.waitForFunction(()=>window.__ouroEditor);await pg.evaluate(()=>document.documentElement.style.setProperty('--ouro-header-inset','52px'));
const load=async(m,doc=DOC)=>{await pg.evaluate(async([m,doc])=>{const P=x=>new Promise(d=>setTimeout(d,x));window.ouro.setMode('ir');await P(300);window.ouro.setValue(doc);await P(500);if(m==='sv'){window.ouro.setMode('sv');await P(2300)}},[m,doc])};
const put=(w,y)=>pg.evaluate(([w,y])=>{const i=window.__ouroEditor.vditor,e=i[i.currentMode].element;e.focus({preventScroll:true});let ns=[],all='';const k=document.createTreeWalker(e,4);while(k.nextNode()){if(k.currentNode.parentElement.closest('.vditor-ir__preview'))continue;ns.push([k.currentNode,all.length]);all+=k.currentNode.data}
let t=w,at=all.indexOf(t);if(at<0){t=w.replace(/^#+ /,'');at=all.lastIndexOf(t)}if(at<0)return 'none';const o=at+t.length;const [n,s]=ns.find(([n,s])=>o>s&&o<=s+n.length);for(let x=n.parentElement;x&&x!==e;x=x.parentElement)if(x.classList.contains('vditor-ir__node'))x.classList.add('vditor-ir__node--expand');getSelection().collapse(n,o-s);const r=document.createRange();r.setStart(n,o-s-1);r.setEnd(n,o-s);const sc=i.currentMode==='sv'?e:document.scrollingElement;sc.scrollTop+=r.getBoundingClientRect().top-y;return Math.round(r.getBoundingClientRect().top)},[w,y]);
const top=()=>pg.evaluate(()=>{const s=getSelection();if(!s.rangeCount)return null;const n=s.focusNode,o=s.focusOffset;if(n.nodeType!==3)return 'el '+n.nodeName+' '+o;const r=document.createRange();r.setStart(n,Math.max(0,o-1));r.setEnd(n,Math.min(n.length,Math.max(o,1)));return Math.round(r.getBoundingClientRect().top)});
const get=()=>pg.evaluate(()=>window.ouro.getValue());const sq=s=>s.replace(/\s+/g,'');
for(const m of ['sv','ir'])for(const w of W){await load(m);const y0=await put(w,350);if(y0==='none'){console.log('NOWORD',v,m,w);continue}
const o=m==='sv'?'ir':'sv';await pg.evaluate(o=>window.ouro.setMode(o),o);await pg.waitForTimeout(1000);const y1=await top();const was=await get();await pg.keyboard.type('zebra');await pg.waitForTimeout(900);const now=await get();
const t=w.replace(/^#+ /,'');const want=w.startsWith('#')?was.replace(w,w+'zebra'):was.replace(t,t+'zebra');const tidy=x=>sq(x).replace(/-{3,}/g,'---').replace(/={3,}/g,'===');const inPlace=tidy(now)===tidy(want);if(!inPlace){const A=tidy(now),B=tidy(want);let q=0;while(A[q]===B[q])q++;console.log('   DIFF',JSON.stringify([A.slice(q-10,q+30),B.slice(q-10,q+30)]))}const near=typeof y1==='number'&&Math.abs(y1-y0)<40||(typeof y1==='number'&&y1>52&&y1<620&&/kestrel|Paragraph 1-|river/.test(w));
const i=now.indexOf('zebra');say(v,inPlace&&near,`${m}->${o} ${w} y ${y0}->${y1} ${inPlace?'':JSON.stringify(now.slice(Math.max(0,i-30),i+20))}`)}
// cursor out of view: reading place stays, cursor stays
for(const m of ['sv','ir']){await load(m);await put('Paragraph 1-3',350);const ln=await pg.evaluate(()=>{const i=window.__ouroEditor.vditor,e=i[i.currentMode].element,sc=i.currentMode==='sv'?e:document.scrollingElement;sc.scrollTop=2600;return new Promise(d=>setTimeout(()=>{const r=e.getBoundingClientRect();d(document.caretRangeFromPoint(r.left+parseFloat(getComputedStyle(e).paddingLeft)+30,250).startContainer.data)},300))});
await pg.evaluate(o=>window.ouro.setMode(o),m==='sv'?'ir':'sv');await pg.waitForTimeout(2300);
const at=await pg.evaluate(ln=>{const i=window.__ouroEditor.vditor,e=i[i.currentMode].element,k=document.createTreeWalker(e,4);while(k.nextNode())if(k.currentNode.data.trim()&&k.currentNode.data.includes(ln.trim())){const r=document.createRange();r.selectNodeContents(k.currentNode);return Math.round(r.getBoundingClientRect().top)}},ln);
await pg.keyboard.type('zebra');await pg.waitForTimeout(900);say(v,at>60&&at<560&&(await get()).includes('Paragraph 1-3zebra'),`${m} reading ${JSON.stringify(ln)} now at ${at}`)}
// untouched document stays at the top
for(const m of ['sv','ir']){await load(m);await pg.evaluate(o=>window.ouro.setMode(o),m==='sv'?'ir':'sv');await pg.waitForTimeout(1200);say(v,await pg.evaluate(()=>{const i=window.__ouroEditor.vditor;return (i.currentMode==='sv'?i.sv.element:document.scrollingElement).scrollTop===0}),`${m} fresh stays at top`)}
// there and back twice, fast
await load('ir');const ya=await put('puffin',300);await pg.evaluate(()=>{window.ouro.setMode('sv');window.ouro.setMode('ir')});await pg.waitForTimeout(1200);say(v,Math.abs(await top()-ya)<40,`fast there and back ${ya} -> ${await top()}`);
await load('ir');const yb=await put('puffin',300);for(let i=0;i<6;i++){await pg.evaluate(o=>window.ouro.setMode(o),i%2?'ir':'sv');await pg.waitForTimeout(700)}say(v,Math.abs(await top()-yb)<40,`six switches ${yb} -> ${await top()}`);
// scrolling at once is not fought
await load('ir');await put('puffin',300);await pg.evaluate(()=>window.ouro.setMode('sv'));await pg.waitForTimeout(200);await pg.mouse.move(250,300);await pg.mouse.wheel(0,-900);await pg.waitForTimeout(300);const s1=await pg.evaluate(()=>window.__ouroEditor.vditor.sv.element.scrollTop);await pg.waitForTimeout(1800);const s2=await pg.evaluate(()=>window.__ouroEditor.vditor.sv.element.scrollTop);say(v,s1>0&&Math.abs(s1-s2)<2,`wheel ${s1} ${s2}`);
// a click on the outline right after
await load('ir');await put('puffin',300);await pg.evaluate(()=>window.ouro.setMode('sv'));await pg.waitForTimeout(250);await pg.evaluate(()=>window.ouro.scrollToHeading(1));await pg.waitForTimeout(2200);say(v,await pg.evaluate(()=>{const k=document.createTreeWalker(window.__ouroEditor.vditor.sv.element,4);while(k.nextNode())if(k.currentNode.data.includes('river')){const t=k.currentNode.parentElement.getBoundingClientRect().top;return t>40&&t<200}}),'outline click right after');
// preview beside it
await load('ir');await put('puffin',300);await pg.evaluate(()=>window.ouro.setMode('sv'));await pg.waitForTimeout(2300);console.log('PREV',v,await pg.evaluate(()=>{const p=document.querySelector('.vditor-preview');const k=document.createTreeWalker(p,4);while(k.nextNode())if(k.currentNode.data.includes('puffin'))return Math.round(k.currentNode.parentElement.getBoundingClientRect().top)+' of '+p.clientHeight}));
// unedited stays unedited, empty document
await load('ir');const w0=await get();await put('puffin',300);await pg.evaluate(()=>window.ouro.setMode('sv'));await pg.waitForTimeout(900);await pg.evaluate(()=>window.ouro.setMode('ir'));await pg.waitForTimeout(900);say(v,await get()===w0,'text unchanged');
await load('ir','');await pg.evaluate(()=>window.ouro.setMode('sv'));await pg.waitForTimeout(500);await pg.keyboard.type('hi');await pg.waitForTimeout(900);say(v,(await get()).trim()==='hi','empty document');
// outline
await load('ir');const o1=await pg.evaluate(()=>window.__ol);await pg.evaluate(()=>window.ouro.setMode('sv'));await pg.waitForTimeout(1500);await put('puffin',300);await pg.keyboard.type('x');await pg.waitForTimeout(1500);const o2=await pg.evaluate(()=>window.__ol);await pg.evaluate(()=>window.ouro.setMode('ir'));await pg.waitForTimeout(1200);const o3=await pg.evaluate(()=>window.__ol);say(v,JSON.stringify(o1)===JSON.stringify(o2)&&JSON.stringify(o2)===JSON.stringify(o3),`outline ${JSON.stringify([o1,o2,o3])}`);
// big document
const big=Array.from({length:9000},(_,i)=>`Line ${i} of a very long book about boats and harbours.`).join('\n\n');await load('ir',big);await put('Line 8000 of',300);const t0=Date.now();const js=await pg.evaluate(()=>{const t=performance.now();window.ouro.setMode('sv');return performance.now()-t});await pg.waitForTimeout(500);await pg.waitForFunction(()=>window.__ouroEditor.vditor.currentMode==='sv');console.log('BIG',v,Math.round(js),Date.now()-t0,await top());

// what the reader found
const flip=async o=>{await pg.evaluate(o=>window.ouro.setMode(o),o);await pg.waitForTimeout(1200)};
const typed=async()=>{await pg.keyboard.type('zebra');await pg.waitForTimeout(900);return get()};
const start=()=>pg.evaluate(()=>{const i=window.__ouroEditor.vditor,e=i[i.currentMode].element;e.focus({preventScroll:true});getSelection().collapse(e,0)});
for(const m of ['sv','ir']){await load(m);await start();await flip(m==='sv'?'ir':'sv');const t=await typed();say(v,t.startsWith('# zebraPaper'),`start ${m} ${JSON.stringify(t.slice(0,30))}`)}
await load('ir');await start();await flip('sv');await flip('ir');{const t=await typed();say(v,t.startsWith('# zebraPaper'),`start twice ${JSON.stringify(t.slice(0,30))}`)}
await load('ir');await start();await pg.evaluate(()=>window.ouro.setOutline&&window.ouro.setOutline(true));await pg.waitForTimeout(1200);{const t=await typed();say(v,t.startsWith('# zebraPaper'),`start outline ${JSON.stringify(t.slice(0,30))}`)}await pg.evaluate(()=>window.ouro.setOutline&&window.ouro.setOutline(false));await pg.waitForTimeout(500);
const FN='Boat one.[^mill]\n\nNext walrus.\n\nBoat two.[^2]\n\nThen gull.\n\nBoat three.\n\n⛵️🌊\n\nLast one.\n\n[^mill]: foot\n[^2]: toe\n';
const at=(w,after)=>pg.evaluate(([w,after])=>{const i=window.__ouroEditor.vditor,e=i[i.currentMode].element;e.focus({preventScroll:true});let ns=[],all='';const k=document.createTreeWalker(e,4);while(k.nextNode()){if(k.currentNode.parentElement.closest('.vditor-ir__preview,.vditor-ir__marker--hide'))continue;ns.push([k.currentNode,all.length]);all+=k.currentNode.data}const o=all.indexOf(w)+(after?w.length:0);const [n,s]=ns.find(([n,s])=>after?o>s&&o<=s+n.length:o>=s&&o<s+n.length);getSelection().collapse(n,o-s)},[w,after]);
for(const m of ['sv','ir'])for(const [w,after,want] of [['one.[^mill]',true,'one.[^mill]zebra'],['Next walrus',false,'zebraNext walrus'],['two.[^2]',true,'two.[^2]zebra'],['Then gull',false,'zebraThen gull'],['🌊',true,'🌊zebra']]){await load(m,FN);await at(w,after);await flip(m==='sv'?'ir':'sv');const t=await typed();say(v,t.includes(want),`foot ${m} ${w} ${JSON.stringify(t.slice(0,110))}`)}
const CODE='# Top\n\nPut it here.\n\n```js\n'+Array.from({length:200},(_,i)=>`let boat${i} = ${i};`).join('\n')+'\n```\n\nEnd.\n';
const codeLine=()=>pg.evaluate(()=>{const i=window.__ouroEditor.vditor,e=i[i.currentMode].element,k=document.createTreeWalker(e,4);let out=[];const r=document.createRange();let line='';while(k.nextNode()){const n=k.currentNode;if(!/boat\d+/.test(n.data))continue;for(const x of n.data.matchAll(/boat\d+/g)){r.setStart(n,x.index);r.setEnd(n,x.index+4);const y=r.getBoundingClientRect();if(y.height&&y.top>60)return x[0]+' '+Math.round(y.top)}}return 'none'});
for(const m of ['sv','ir']){await load(m,CODE);await at('it here.',true);await pg.evaluate(()=>{const i=window.__ouroEditor.vditor,e=i[i.currentMode].element;(i.currentMode==='sv'?e:document.scrollingElement).scrollTop=2000});await pg.waitForTimeout(300);const c0=await codeLine();await flip(m==='sv'?'ir':'sv');await pg.waitForTimeout(1200);const c1=await codeLine();const n=x=>+(/boat(\d+)/.exec(x)||[0,-99])[1];say(v,Math.abs(n(c0)-n(c1))<3,`code ${m} ${c0} -> ${c1}`)}
await load('ir');await put('puffin',300);await pg.evaluate(()=>window.ouro.setMode('sv'));await pg.waitForTimeout(500);const e1=await pg.evaluate(()=>{const s=window.__ouroEditor.vditor.sv.element;s.scrollTop=s.scrollHeight;return s.scrollTop});await pg.waitForTimeout(2000);const e2=await pg.evaluate(()=>window.__ouroEditor.vditor.sv.element.scrollTop);say(v,Math.abs(e1-e2)<2,`jump to the end ${e1} ${e2}`);
const list=Array.from({length:9000},(_,i)=>`- item ${i} boats`).join('\n');await load('ir',list);await pg.waitForTimeout(3000);
for(const o of ['sv','ir']){await put('item 8000 boats',300);console.log('LIST',v,o,await pg.evaluate(o=>{const t=performance.now();window.ouro.setMode(o);return Math.round(performance.now()-t)},o));await pg.waitForTimeout(6000);console.log('LIST at',v,await top())}
await pg.close()}console.log(tot);await b.close();srv.close()})().catch(e=>{console.log(e);process.exit(1)});
