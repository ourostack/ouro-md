module.exports=async p=>{
 for(const [caret,simple] of [[false,true],[true,true],[false,false],[true,false]]){
 await p.evaluate(()=>window.ouro.setValue('leftright\n'));await p.waitForTimeout(400);
 if(caret)await p.evaluate(()=>{const w=document.createTreeWalker(document.querySelector('.vditor-ir .vditor-reset'),4);while(w.nextNode())if(w.currentNode.data.includes('leftright')){document.querySelector('.vditor-ir .vditor-reset').focus();getSelection().collapse(w.currentNode,w.currentNode.data.indexOf('right'));break}});
 else await p.evaluate(()=>getSelection().removeAllRanges());
 const r=await p.evaluate(([COUNT,caret,simple])=>{
  const l=window.__ouroEditor.vditor.lute;let seed=caret?11:7;
  const rnd=n=>{seed=(seed+0x6D2B79F5)|0;let t=Math.imul(seed^(seed>>>15),1|seed);t=(t+Math.imul(t^(t>>>7),61|t))^t;return ((t^(t>>>14))>>>0)%n},of=a=>a[rnd(a.length)];
  const W=['one','two','word ',' x','a b',' ','文字','本','注意：','Note:','(see)','“ok”','!','.',', ','<','>','<div>','&lt;','#','# h','> q','[b](c)','[',']',':','smile',':smile:','50%','$5','C++','*','_','`','~','\\','👍','👩‍👧','™','é','1. ','- ','|','é','مرحبا','ด้วย'];
  const esc=t=>t.replace(/&/g,'&amp;').replace(/</g,'&lt;').replace(/>/g,'&gt;');
  const inl=d=>{let s='';for(let n=1+rnd(4);n--;){const k=rnd(d>(simple?0:2)?5:simple?12:14);const x=()=>inl(d+1);
   s+=k<5?esc(of(W)):k<8?`<b>${x()}</b>`:k<9?`<i>${x()}</i>`:k<10?`<del>${x()}</del>`:k<11?(d&&s.includes('<a')?esc(of(W)):`<a href="https://e.com">${esc(of(W))}${rnd(2)?'<b>'+esc(of(W))+'</b>':''}</a>`):k<12?`<code>${of(['x','f()','a b'])}</code>`:k<13?`<span style="${of(['font-weight:700','font-weight:400','font-style:italic','color:red'])}">${x()}</span>`:of([`<u>${x()}</u>`,`<sup>${esc(of(W))}</sup>`,'<!-- n -->'])}return s};
  const blk=()=>{const k=rnd(10);return k<4?`<p>${inl(0)}</p>`:k<5?`<div>${inl(0)}</div>`:k<6?inl(0):k<7?`<div>${inl(0)}<div>${inl(0)}</div></div>`:k<8?`<ul><li>${inl(0)}</li><li>${inl(0)}<p>${inl(0)}</p></li></ul>`:k<9?`<h3>${inl(0)}</h3>`:`<blockquote>${inl(0)}<p>${inl(0)}</p></blockquote>`};
  const B='p,div,li,h1,h2,h3,h4,h5,h6,blockquote,ul,ol,td,th,tr,table,hr,pre';
  const words=root=>{const out=[''];const flush=()=>{if(out[out.length-1])out.push('')};(function v(n){if(n.nodeType===3){n.data.split(n.parentElement.closest('li')?'\n':'\u0000').forEach((x,i)=>{if(i)flush();out[out.length-1]+=x.replace(/[\s\u200b]/g,'')});return}if(n.nodeType!==1)return;const b=n.matches(B);if(b)flush();n.childNodes.forEach(v);if(b)flush()})(root);if(!out[out.length-1])out.pop();return out};
  const boldOf=(root,style)=>{let s='';const w=document.createTreeWalker(root,4);while(w.nextNode()){const t=w.currentNode;let b=false;for(let e=t.parentElement;e&&e!==root.parentElement;e=e.parentElement){const f=style&&e.style&&e.style.fontWeight;if(f){b=f!=='400'&&f!=='normal';break}if(/^(B|STRONG)$/.test(e.tagName)){b=true;break}if(/^H3$/.test(e.tagName)){break}}if(!t.parentElement.closest('code'))s+=[...t.data].filter(c=>/[\p{L}\p{N}]/u.test(c)).map(c=>b?c+'!':c).join('')}return s};
  const t={n:0,text:0,blocks:0,bold:0,wrong:0,ms:0,T:[],K:[],B:[],R:[]};
  for(let i=0;i<COUNT;i++){
   const wrap=rnd(3)===0;let h='';for(let n=1+rnd(3);n--;)h+=blk();if(rnd(2))h=`<p>${inl(0)}</p>`;if(wrap)h+='<p><b style="font-weight:normal">q</b></p>';
   const src=new DOMParser().parseFromString(h,'text/html').body;const plain=src.textContent;if(!plain.trim())continue;if([...src.querySelectorAll('p,div,li,h3,blockquote'),src].some(e=>/^\s*(?:[-*+]|\d+\.)(?:\s|$)/.test(e.textContent)))continue;t.n++;
   const dt={getData:k=>k==='text/html'?h:plain};let md,page,want,got;
   const at=performance.now();
   try{let o=window.__clean(dt,false);if(o.wrong){const a=window.__clean(dt,true);if(a.wrong<o.wrong)o=a}if(o.wrong)t.wrong++;
    let saved=l.HTML2Md('<body>'+o.body.innerHTML).replace(/\u200b/g,'').trim();
    const one=caret&&words(src).length===1&&src.querySelectorAll('li,h3,blockquote').length===0;
    if(one)saved='left'+(/^\s/.test(plain)?' ':'')+saved+(/\s$/.test(plain)?' ':'')+'right';
    md=saved;page=new DOMParser().parseFromString(l.Md2VditorIRDOM(saved),'text/html').body;page.querySelectorAll('.vditor-ir__marker,.vditor-ir__preview').forEach(x=>x.remove());
    want=words(src);got=words(page);if(one){want[0]='left'+want[0]+'right'}
   }catch(e){t.R.push(h+' '+e.message);continue}
   t.ms=Math.max(t.ms,performance.now()-at);
   const strip=a=>a.map(x=>x.replace(/^(?:[-+]|\d+[.)])(?!$)/,''));
   const j=strip(want).join(''),k=strip(got).join('');
   if(j!==k){t.text++;t.T.push(h+'\n      MD '+JSON.stringify(md)+'\n      WANT '+j+'\n      GOT  '+k)}
   else if(JSON.stringify(strip(want))!==JSON.stringify(strip(got))){t.blocks++;t.K.push(h+'\n      MD '+JSON.stringify(md)+'\n      '+JSON.stringify(want)+' '+JSON.stringify(got))}
   else if(!/font-weight:[47]00|<p>1\. /.test(h)){let a=boldOf(src,wrap),b=boldOf(page,false);if(caret&&b.startsWith('left')&&b.endsWith('right')&&!a.startsWith('left'))b=b.slice(4,-5);if(a!==b){t.bold++;t.B.push(h+'\n      MD '+JSON.stringify(md))}}
  }
  for(const k of ['T','K','B','R'])t[k]=t[k].sort((a,b)=>a.length-b.length).slice(0,k==='T'?30:14);
  return t},[+(process.env.COUNT||3000),caret,simple]);
 console.log('CARET',caret,'SIMPLE',simple,JSON.stringify({...r,T:0,K:0,B:0,R:0}));for(const k of ['R','T','K','B']){console.log('--',k);r[k].forEach(x=>console.log(x))}
 }};
