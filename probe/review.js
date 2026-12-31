const {paste}=require('./paste.js');
const T='| Boat | Colour |\n| --- | --- |\n| Swift | Green |\n';
module.exports=async p=>{
 const look=()=>p.evaluate(()=>{const d=document.querySelector('.vditor-ir .vditor-reset').cloneNode(true);d.querySelectorAll('.vditor-ir__marker,.vditor-ir__preview').forEach(x=>x.remove());return {rows:[...d.querySelectorAll('tr')].map(r=>r.innerHTML.replace(/ (class|data-\w+)="[^"]*"/g,'').replace(/<\/?span>|\u200b|<wbr>/g,'')),text:d.textContent.replace(/\u200b/g,'').trim()}});
 const set=async md=>{await p.evaluate(m=>window.ouro.setValue(m),md);await p.waitForTimeout(200)};
 console.log('== CELLS READ');
 for(const c of ['**Price:** \\$5','**Note:** \\*required','*(new)* \\$5','~~$9.~~ \\$5','**注意：** \\*x','**"a"** \\<b>','**Path:** \\\\\\\\server\\\\x','**Price** \\$5','a: \\$5','**a.** \\| b','`x` \\$5','[l](https://e.com) \\$5','a  \\$5','Look **bold** x','Look! [here](https://e.com)','He said **"hi"** and left']){
  const md='| h | k |\n| --- | --- |\n| '+c+' | z |\n';await set(md);const a=await look();
  const saved=await p.evaluate(()=>{const n=[...document.querySelectorAll('.vditor-ir td')].pop();const t=n.firstChild;getSelection().collapse(t,1);document.execCommand('insertText',false,'q');return new Promise(r=>setTimeout(()=>r(window.ouro.getValue()),900))});
  const b=await look();await set(saved);const d=await look();
  const s=saved.split('\n')[2];const same=s==='| '+c+' | zq |'&&a.rows[1].replace('>z<','>zq<')===b.rows[1]&&b.rows[1]===d.rows[1];
  console.log(same?'SAME':'DIFF',JSON.stringify(c),a.rows[1],'\n     ',s,same?'':'\n      '+b.rows[1]+'\n      '+d.rows[1]);
 }
 console.log('== CELLS PASTED');
 for(const h of ['<b>-</b> none','<b>+</b> x','<b>Price:</b> $5','<b>Total (USD)</b> ~5','<b>x:</b> \\$5','<b>-</b>','-','<b>注意：</b>*x','<p>- <b>“Hi”</b> there</p>','<p>1. <b>(a)</b> there</p>','<p>5. <i>(x)</i></p>','<p>- <b>Hi</b> there</p>'])for(const after of [2,5]){
  const o=await paste(p,{md:T,at:'Swift',after,plain:h.replace(/<[^>]*>/g,''),html:h});const a=await look();await set(o.saved);const b=await look();
  console.log(JSON.stringify(a)===JSON.stringify(b)?'SAME':'DIFF',after,h,JSON.stringify(o.saved.split('\n').slice(2)),b.rows[1]);
 }
 {const h='<table><tr><td>A</td><td><b>Price:</b> $5</td><td>-</td></tr></table>',o=await paste(p,{md:'First.\n',at:'First.',after:6,plain:'A',html:h});const a=await look();await set(o.saved);const b=await look();console.log(JSON.stringify(a)===JSON.stringify(b)?'SAME':'DIFF',JSON.stringify(o.saved),b.rows)}
 console.log('== LINES');
 for(const h of ['<b>-</b>','<b>-</b> none','<b>+</b> x','<b>- </b>none','<b>-</b> <i>x</i>','<b>1.</b> x','<ul><li>2019.<b> Year</b></li><li><b>2019.</b> Year</li><li><b>1</b>. y</li></ul>','<ul><li>2019<b>.</b> Year</li><li>2019<b>. Year</b></li><li>2019<!-- -->. Year</li><li><span>2019</span><span>. Year</span></li><li>1.5 km</li><li>1.2. x</li></ul>','<ol><li>2019<!-- -->. Year</li></ol>','<ul><li>Title<br>2019<!-- -->. Next</li><li>a</li></ul>','<ul><li>Title<br><span>2019</span><span>. Next</span></li></ul>','<ul><li><a href="https://e.com">2019<!-- -->. Next</a></li><li><a href="https://e.com">2019. Next</a></li></ul>','<ol><li>1<!-- -->. y</li></ol>','<p>- <b>“Hi”</b> there</p>','<p>5. <i>(x)</i></p>','<p>3.<span>&nbsp;&nbsp; </span><b>“Item”</b> words</p>','<p><b>1. Intro:</b>words</p>','<ol><li>1.<b> y</b></li><li>2. z</li></ol>','<b>+</b>','<b>–</b>','<b>*</b>','<b>#</b>','<b>1.</b>','<p>-</p>','<p>+</p>','<p>1.</p>','<p>- dash</p>','<ul><li>2019. Year</li></ul>','<ul><li>1. y</li><li>a <b>2. b</b></li></ul>','<ol><li>1. y</li><li>2. z</li><li>2019. q</li></ol>','<ol start="4"><li>4. y</li></ol>','<p>--- Original message ---</p>','<div>---------- Forwarded message ---------<br>From: Ann</div>','<p>-----Original Message-----</p>','<p>---</p>','<p>a</p><p>---</p><p>b</p>','<p>$$x$$</p>'])for(const [md,at,after] of [['Tf\n','Tf',1],['T  f\n','T',2],['First.\n','First.',6],['\n','',0]]){
  if(!md.trim()){await set('');}
  const o=md.trim()?await paste(p,{md,at,after,plain:h.replace(/<\/(p|li|div)>|<br>/g,'\n').replace(/<[^>]*>/g,'').trim(),html:h}):await p.evaluate(async h=>{const r=document.querySelector('.vditor-ir .vditor-reset');r.focus();const n=r.firstElementChild||r;getSelection().collapse(n,0);const d=new DataTransfer();d.setData('text/plain',h.replace(/<[^>]*>/g,'')+'\n');d.setData('text/html',h);n.dispatchEvent(new ClipboardEvent('paste',{clipboardData:d,bubbles:true,cancelable:true}));await new Promise(r=>setTimeout(r,900));return {saved:window.ouro.getValue()}},h);
  const a=(await look()).text;await set(o.saved);const b=(await look()).text;
  console.log(a===b?'SAME':'DIFF',h,JSON.stringify(o.saved),JSON.stringify(b));
 }
 console.log('== TIME');
 const S={paras:n=>Array.from({length:n},(_,i)=>`<p>Some <b>bold:</b>words <i>and</i> <a href="https://e.com">link ${i}</a> here.</p>`).join(''),one:n=>'<p>'+Array.from({length:n},(_,i)=>`<b>bold ${i}:</b>word <i>it</i> `).join('')+'</p>',br:n=>'<p>'+Array.from({length:n},(_,i)=>`<b>Ann ${i}:</b> hi`).join('<br>')+'</p>',lists:n=>'<ul>'+Array.from({length:n},(_,i)=>`<li>${i}. <b>a:</b>b</li>`).join('')+'</ul>',table:n=>'<table>'+Array.from({length:n},(_,i)=>`<tr><td><b>a:</b>b</td><td>$${i}</td></tr>`).join('')+'</table>',
  wrapped:n=>'<div>'.repeat(12)+S.code(n)+'</div>'.repeat(12),typed:n=>Array.from({length:n},(_,i)=>`<p>- <b>Item:</b> words ${i} here</p>`).join(''),numbered:n=>Array.from({length:n},(_,i)=>`<p>${i+1}. <b>Item:</b> words here</p>`).join(''),divs:n=>Array.from({length:n},(_,i)=>`<div>Some <b>bold:</b>words ${i}</div>`).join(''),
  word:n=>Array.from({length:n},(_,i)=>`<p class="MsoListParagraph"><!--[if !supportLists]--><span><span>${i+1}.<span>&nbsp;&nbsp;&nbsp; </span></span></span><!--[endif]--><b>Item:</b> words here</p>`).join(''),dashes:n=>Array.from({length:n},(_,i)=>`<p>-<b> Item:</b> words ${i} here</p>`).join(''),codes:n=>Array.from({length:n},(_,i)=>`<p>w${i} <b>Note:</b> then <i>x</i> more words</p>`+(i%3===2?'<pre><code>npm i</code></pre>':'')).join(''),
  code:n=>S.paras(n)+'<pre><code>npm install</code></pre>',mixed:n=>S.paras(n>>1)+'<p>1. First</p><p>- dash</p><p>---</p><p>$$x$$</p><ol><li>1. a <b>b</b></li></ol><pre>x</pre>'+S.paras(n>>1),
  onewrong:n=>Array.from({length:n},(_,i)=>`<p>Some <b>bold:</b>words <i>and</i> ${i===3?'<b><code>x</code></b>y':'x'} here.</p>`).join('')};
 for(const k in S)for(const n of [300,900]){const t=await p.evaluate(h=>{window.ouro.setValue('First.\n');const d=new DataTransfer();d.setData('text/plain',h.replace(/<\/p>/g,'\n\n').replace(/<[^>]*>/g,''));d.setData('text/html',h);const t=performance.now();const c=window.__clean(d,false);return [Math.round(performance.now()-t),c.wrong]},S[k](n));console.log(k,n,t)}
};
