const {webkit}=require('playwright');
const http=require('http'),fs=require('fs'),path=require('path');
const T='Title.\n\nFirst line.\n\nMore below.\n\nLast words\n';
const docs={p:T,h:'# Title\n\nFirst line.\n\nMore below.\n\nLast words\n',l:'Title.\n\n- First line.\n- More below.\n\nLast words\n',q:'Title.\n\n> First line.\n>\n> More below.\n\nLast words\n',c:'Title.\n\n```js\nFirst line.\nMore below.\n```\n\nLast words\n',t:'| a | b |\n| - | - |\n| c | d |\n\nFirst line.\n\nLast words\n',s:'Title.\nFirst line.\nMore below.\n\nLast words\n',b:'Title.\n\n**First** line.\n\nLast words\n'};
// [name, doc, edit?, select from, to, key, expected change]
const C=[];
for(const d in docs)for(const e of [0,1])C.push([d,e,'First','First','Backspace',x=>x.replace('First','')]);
for(const e of [0,1])C.push(
['p',e,'irst','irst','Backspace',x=>x.replace('First','F')],
['p',e,'irst line.','irst line.','Backspace',x=>x.replace('First line.','F')],
['p',e,'First line.','First line.','Backspace',x=>x.replace('First line.','')],
['p',e,'First line.\n\nMore','x','Backspace',x=>x.replace('First line.\n\nMore','')],
['p',e,'line.\n\nMore','x','Backspace',x=>x.replace('line.\n\nMore','')],
['p',e,'Title.\n\nFirst','x','Backspace',x=>x.replace('Title.\n\nFirst','')],
['p',e,'First line.\n\n','x','Backspace',x=>x.replace('First line.\n\n','')],
['l',e,'First line.\n- More','x','Backspace',x=>x.replace('First line.\n- More','')],
['c',e,'line.\nMore','x','Backspace',x=>x.replace('line.\nMore','')],
['t',e,'d |\n\nFirst','x','Backspace',x=>x.replace('d |\n\nFirst','')],
['p',e,'Title','x','Backspace',x=>x.replace('Title','')],
['p',e,'Last','x','Backspace',x=>x.replace('Last','')],
['p',e,'line','x','Backspace',x=>x.replace('line','')],
['p',e,'First','x','Delete',x=>x.replace('First','')],
['p',e,'First','x','z',x=>x.replace('First','z')],
['c',e,'More','x','Backspace',x=>x.replace('More','')],
['c',e,'```js\nFirst line.\nMore below.\n```','x','Backspace',x=>x.replace('```js\nFirst line.\nMore below.\n```','')],
['l',e,'More','x','Backspace',x=>x.replace('More','')],
['p',e,'|First','x','Backspace',x=>x.replace('\n\nFirst','\nFirst')],
['p',e,'F|irst','x','Backspace',x=>x.replace('First','irst')]);
(async()=>{const srv=http.createServer((q,r)=>{const p=process.env.ROOT+decodeURIComponent(q.url.split('?')[0]);try{const b=fs.readFileSync(p);r.setHeader('content-type',{'.html':'text/html','.js':'text/javascript','.css':'text/css'}[path.extname(p)]||'application/octet-stream');r.end(b)}catch{r.statusCode=404;r.end()}}).listen(0);
const b=await webkit.launch({timeout:300000});const tot={};
for(const v of ['main','p387']){const pg=await b.newPage({viewport:{width:1000,height:640}});pg.on('pageerror',e=>console.log('ERR',e.message));
await pg.addInitScript(()=>{Object.defineProperty(window,'webkit',{value:{messageHandlers:{ouro:{postMessage(){}}}}})});
await pg.goto(`http://localhost:${srv.address().port}/${v}/index.html`);await pg.waitForFunction(()=>window.__ouroEditor);
const sel=w=>pg.evaluate(w=>{const e=window.__ouroEditor.vditor.sv.element;e.focus();let bar=w.indexOf('|');const t=w.replace('|','');const ns=[];let all='';const k=document.createTreeWalker(e,4);while(k.nextNode()){ns.push([k.currentNode,all.length]);all+=k.currentNode.data}
const at=all.indexOf(t);if(at<0)return 'none '+JSON.stringify(all);const f=(o,end)=>{for(const [n,s] of ns)if(end?o>s&&o<=s+n.length:o>=s&&o<s+n.length)return [n,o-s]};
if(bar>=0){const p=f(at+bar,bar>0);getSelection().collapse(...p);return}
getSelection().setBaseAndExtent(...f(at),...f(at+t.length,true))},w);
const get=()=>pg.evaluate(()=>window.ouro.getValue());
const load=async doc=>{await pg.evaluate(async doc=>{const P=x=>new Promise(d=>setTimeout(d,x));window.ouro.setMode('ir');await P(250);window.ouro.setValue(doc);await P(500);window.ouro.setMode('sv');await P(700)},doc)};
const edit=async()=>{await sel('Last words|');await pg.keyboard.type('X');await pg.waitForTimeout(900)};
const n=s=>s.replace(/\n+$/,'');
const say=(name,got,want)=>{const ok=n(got)===n(want);const k=v+(ok?' ok':' BAD');tot[k]=(tot[k]||0)+1;console.log(`D387 ${v} ${ok?'ok ':'BAD'} ${name} ${JSON.stringify(got)}${ok?'':' want '+JSON.stringify(want)}`)};
for(const [d,e,w,,key,f] of C){await load(docs[d]);if(e)await edit();const was=await get();const no=await sel(w);if(no)console.log('NOSEL',w,no);await pg.keyboard.press(key);await pg.waitForTimeout(900);
const name=`${d} ${e?'edited':'fresh '} ${JSON.stringify(w)} ${key}`;say(name,await get(),f(was));
await pg.evaluate(()=>window.ouro.undo());await pg.waitForTimeout(500);say(name+' undo',await get(),was);
if(d==='p'&&w==='First'&&key==='Backspace'){await load(docs[d]);if(e)await edit();await sel(w);await pg.keyboard.press(key);await pg.keyboard.type('New');await pg.waitForTimeout(900);say(name+' then type',await get(),was.replace('First','New'))}}
for(const bl of ['```js\nx\n```','- a\n- b','> a\n> b','<div>\nhi\n</div>','$$\nx\n$$','1. a\n2. b','# H','| a | b |\n| --- | --- |\n| 1 | 2 |'])for(const e of [0,1]){const D='Title.\n\nPara one.\n\n'+bl+'\n\nPara.\n\nLast words\n';await load(D);if(e)await edit();const was=await get();await sel('Para one.\n\n');await pg.keyboard.press('Backspace');await pg.waitForTimeout(900);const nm='block '+JSON.stringify(bl)+(e?' edited':' fresh');say(nm,await get(),was.replace('Para one.\n\n',''));await pg.keyboard.type('Zed ');await pg.waitForTimeout(900);const g=await get();say(nm+' type',String(g.includes('Zed '+bl.split('\n')[0])),'true');await pg.evaluate(()=>window.ouro.undo());await pg.evaluate(()=>window.ouro.undo());await pg.waitForTimeout(500);console.log('   UNDO',v,nm,(await get())===was)}
{const L='Top\n\n'+Array.from({length:120},(_,i)=>'Line number '+i+'.').join('\n\n')+'\n';await load(L);await pg.evaluate(()=>{const e=window.__ouroEditor.vditor.sv.element,k=document.createTreeWalker(e,4);let a,z;while(k.nextNode()){if(k.currentNode.data==='Line number 3.')a=k.currentNode;if(k.currentNode.data==='Line number 80.')z=k.currentNode}e.focus();getSelection().setBaseAndExtent(a,5,z,5);z.parentElement.scrollIntoView({block:'center'})});await pg.keyboard.press('Backspace');await pg.waitForTimeout(900);const y=await pg.evaluate(()=>{const s=getSelection().getRangeAt(0),r=s.getClientRects()[0]||s.startContainer.parentElement.getBoundingClientRect();return Math.round(r.top)});say('long delete shows the cursor '+y,String(y>0&&y<640),'true')}
await pg.evaluate(()=>{window.__t2=[];for(const c of [true,false])for(const t of ['beforeinput','input'])document.addEventListener(t,ev=>window.__t2.push(t+c+' '+ev.inputType+' '+window.__ouroEditor.vditor.sv.element.innerHTML),c)});
for(const w of ['line.\n\nMore','Title.\n\nFirst']){await load(T);await edit();await pg.evaluate(()=>window.__t2.length=0);await sel(w);await pg.keyboard.press('Backspace');await pg.waitForTimeout(900);for(const x of await pg.evaluate(()=>window.__t2))console.log('   T2',v,x.replace(/<span data-type="newline"><br><span style="display: none">\n<\/span><\/span>/g,'<NL>').replace(/\n/g,'\\n'))}
// a paragraph just typed
await load(T);await sel('Last words|');await pg.keyboard.press('Enter');await pg.keyboard.press('Enter');await pg.keyboard.type('Fresh para');await pg.waitForTimeout(900);let was=await get();await sel('Fresh');await pg.keyboard.press('Backspace');await pg.waitForTimeout(900);say('new paragraph',await get(),was.replace('Fresh',''));
// drags
for(const e of [0,1])for(const [w,to,off,opt] of [['First line.\n\n','Last words',0],['First line.','Last words',4],['First','More below.',5,'alt'],['First line.','rst line.',2,'same'],['Title.\n\nFirst','Last words',4],['First','Title.',3],['First','More below.',4],['More','First line.',5],['line','Title.',3],['Last','More below.',4],['First','First line.',11],['First','line.',0],['line','First line.',5]]){await load(T);if(e)await edit();was=await get();
await pg.evaluate(()=>{if(!window.__tr){window.__tr=[];for(const t of ['beforeinput','input'])document.addEventListener(t,ev=>{if(/Drag|Drop|delete/.test(ev.inputType))window.__tr.push(t+' '+ev.inputType+' '+window.__ouroEditor.vditor.sv.element.innerHTML)},true);for(const t of ['dragstart','drop','dragend'])document.addEventListener(t,()=>window.__tr.push(t),true)}window.__tr.length=0});
await sel(w);const box=await pg.evaluate(()=>{const r=getSelection().getRangeAt(0).getClientRects()[0];return [r.x+r.width/2,r.y+r.height/2]});
const dst=await pg.evaluate(([to,off])=>{const k=document.createTreeWalker(window.__ouroEditor.vditor.sv.element,4);while(k.nextNode()){const at=k.currentNode.data.indexOf(to);if(at>=0){const r=document.createRange();r.setStart(k.currentNode,at+off);r.setEnd(k.currentNode,at+off);const q=r.getClientRects()[0]||r.getBoundingClientRect();return [q.x,q.y+q.height/2]}}},[to,off]);
if(!dst||!box){console.log('NODST',v,w,to,await pg.evaluate(()=>window.__ouroEditor.vditor.sv.element.innerHTML));continue}await pg.mouse.move(...box);await pg.mouse.down();await pg.waitForTimeout(400);await pg.mouse.move(box[0]+4,box[1]+4,{steps:3});await pg.mouse.move(dst[0],dst[1],{steps:8});await pg.waitForTimeout(200);if(opt==='alt')await pg.keyboard.down('Alt');await pg.mouse.move(dst[0]+1,dst[1]);await pg.mouse.up();if(opt==='alt')await pg.keyboard.up('Alt');await pg.waitForTimeout(1200);
const i=was.indexOf(w),j=was.indexOf(to)+off;const alt=opt==='alt';let bi=was.slice(0,i),af=was.slice(i+w.length),J=j;if(!alt){if(/(^|\s)$/.test(bi)&&/^ \S/.test(af)&&/^\S.*\S$/s.test(w)){af=af.slice(1);if(J>i)J-=1}else if(/\w $/.test(bi)&&/^[.\n]/.test(af)){bi=bi.slice(0,-1);if(J>i)J-=1}if(J>i)J-=w.length}
const L=alt?was.slice(0,j):(bi+af).slice(0,J),R=alt?was.slice(j):(bi+af).slice(J),one=!w.includes('\n');const want=opt==='same'?was:L+(one&&/[\w.]$/.test(L)?' ':'')+w+(one&&/^\w/.test(R)?' ':'')+R;
const got=await get();say(`drag ${e?'edited':'fresh '} ${JSON.stringify(w)} into ${to} ${opt||''}`,got,want);
if(!e||v==='p387')for(const x of await pg.evaluate(()=>window.__tr))console.log('   TR',x.replace(/<span data-type="newline"><br><span style="display: none">\n<\/span><\/span>/g,'<NL>').replace(/\n/g,'\\n'));
await pg.evaluate(()=>window.ouro.undo());await pg.waitForTimeout(500);say(`drag undo`,await get(),was)}
await pg.close()}console.log(tot);await b.close();srv.close()})().catch(e=>{console.log(e);process.exit(1)});
