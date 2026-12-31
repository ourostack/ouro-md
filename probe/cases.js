const {paste}=require('./paste.js');
const N=x=>`<b style="font-weight:normal">${x}</b>`,Q=N('q'),A=x=>`<a href="https://e.com">${x}</a>`;
const T='| Boat | Colour |\n| --- | --- |\n| Swift | Green |\n';
const C=[
 '<p><b>注意：</b>文字</p>','<p><b>Note:</b>text</p>','<p>a<b>(x)</b>b</p>',
 `<b>${A('One')}</b><b>${A('Two')}</b><p>text</p>`,A('<h3><b>One</b></h3>')+A('<h3><b>Two</b></h3>')+`<p>text ${Q}</p>`,
 '<p>&gt; quote</p>',`<p>&gt; quote ${Q}</p>`,`<p>${N('use <b>&lt;</b>div<b>&gt;</b>.')}</p>`,`<p>${N('<b>&gt;</b>quote')}</p>`,`<p>${N('<b>&lt;</b>div')}</p>`,
 `<p><span style="font-weight:600">By ${A('One')}</span><del>old</del> x</p><p>${Q}</p>`,`<p><span style="font-weight:600">By ${A('One')}</span><!-- x -->text</p><p>${Q}</p>`,
 `<p><b>By ${A('One')}</b><del>old</del> x</p>`,`<p><b>By ${A('One')}</b><!-- x -->text</p>`,
 'one<p>two</p>','<div>one<div>two</div></div>','<ul><li>one<p>two</p></li><li>x</li></ul>','one<hr>two','one<br><p>two</p>','<dl><dt><b>a:</b></dt><dd>b</dd></dl>',
 '<p>a &lt;div&gt; b &amp;amp; c :smile: [b](c) # d</p>','<p># head</p>','<p>- item</p>','<h2>C #</h2>','<p>one<br>===</p>',`<p>${A('a]b')} x!${A('y')}</p>`,
 '<p><b><code>x</code></b>text</p>','<p><b>a<img src="https://e.com/a.png" alt="i"></b>text</p>','<p><b><u>x</u></b>text</p>','<p><b><i>x:</i></b>text</p>','<p><b>one</b><b>two</b>three</p>','<p><b>a:</b><del>b:</del>c</p>','<p><del><b>x:</b></del>text</p>','<p><b>one</b><i>two</i><b>three</b></p>','<p><b>a👩‍👩‍👧</b>x</p>','<p><b>C++</b>is <b>50%</b>off</p>',
 `<p>${Q}</p><table><tr><td><b>a:</b>b</td><td>&gt; c</td></tr><tr><td>1</td><td><b>x|</b>y</td></tr></table>`,
 '<blockquote>one<p><b>two:</b>x</p></blockquote>','<pre>a &lt;div&gt; <b>x:</b>y</pre>','<p><code>&lt;div&gt;</code> &lt;div&gt;</p>',
];
// #501's own cases: [html, saved]
const K=[["<p>Press <strong style=\"font-weight:500\">Save</strong> now</p>","First.Press **Save** now"],
[`<p><b><span>one ${N("two")} three</span>, four</b></p>`,"First.**one** two **three, four**"],[`<p><b><i>one ${N("two")} three</i>, four</b></p>`,"First.***one** two* ***three*, four**"],
[`<p><b>Note:${N("text")}</b></p>`,"First.**Note**:text"],["<strong><a href=\"https://e.com\"><div>Title</div><div>Sub</div></a></strong>","First.[**Title Sub**](https://e.com)"],
[`<h2>a <strong><span style="font-weight:700">x</span></strong></h2><p>${Q}</p>`,"First.\n\n## a **x**\n\nq"],[`<p>run <code>${N("ls -l")}</code> now</p>`,"First.run `ls -l` now"],
["<p><i><span style=\"font-style:normal\">plain</span> it</i></p>","First.plain *it*"],[`<p>${N("<b><i>one</i></b><i>two</i><b><i>three</i></b>")}</p>`,"First.**one**two**three**"],
[`<p>${N("<b><i>one</i></b><i> two</i><b><i>three</i></b>")}</p>`,"First.***one*** two**three**"],[`<p>${N("<b>one</b><i>two</i>")}</p>`,"First.**one***two*"],
["<strong><a href=\"https://e.com\"><h3>Title</h3><p>Sub</p></a></strong>","First.[**Title Sub**](https://e.com)"],[`<p>${N("<a name=\"top\">one</a>")}</p>`,"First.one"],["<p>one <a name=\"top\">two</a> three</p>","First.one two three"],
[`<a href="https://e.com"><h3>One</h3></a><p>${Q}</p>`,"First.\n\n[One](https://e.com)\n\nq"],["<strong><a href=\"https://e.com\"><h3 style=\"font-weight:400\">One</h3></a></strong>","First.[One](https://e.com)"],
[`<p>${N("<i><b>one</b> <a href=\"https://e.com\">two</a> three<b>four</b></i>")}</p>`,"First.***one** [two](https://e.com)* three**four**"],
[`<p>${N("<i>これは<b>重要</b>な本で<b>注意</b>してください。</i>")}</p>`,"First.*これ*は**重要**な*本*で**注意**し*てください。*"],[`<p>${N("<i>これは<b>重要</b>な「本」で<b>注意</b>して</i>")}</p>`,"First.*これ*は**重要**な「本」で**注意**し*て*"],
[`<p>${N("<i><b>東京</b>は「首都」で、<b>大阪</b>は違う。</i>")}</p>`,"First.**東京**は「首都」で、**大阪**は*違う。*"],[`<p>${N("<i>我们<b>必须</b>在《合同》中<b>注明</b>日期。</i>")}</p>`,"First.*我*们**必须**在《合同》中**注明**日*期。*"],
[`<p>${N("<i>มากครับ<b>ระวัง</b>ด้วย<b>ระวัง</b></i>")}</p>`,"First.*มากครั*บ**ระวัง**ด้*ว*ย**ระวัง**"],[`<p>${N("<i>น้ำ<b>ดื่ม</b>ได้ เก่า<b>น้ำ</b>ำมาก</i>")}</p>`,"First.น้ำ**ดื่ม**ไ*ด้ เก่*า**น้ำ**ำ*มาก*"],
[`<p>Type <b><code>git</code></b><code>status</code> ${Q}</p>`,"First.Type **`git`**`status` q"],[`<h3>Usage</h3><b><code>npm i</code></b> ${N("works")}`,"First.\n\n### Usage\n\n**`npm i`** works"],
[`<p>${N("Look<b>!</b><a href=\"https://e.com\">here</a>")}</p>`,"First.Look\\![here](https://e.com)"],[`<p><span style="font-weight:600">By ${A('One')}</span><small>3h</small> ${Q}</p>`,"First.**By** [**One**](https://e.com)3h q"],
[`<p>${N("use <b>&lt;</b>div<b>&gt;</b>.")}</p>`,"First.use \\<div>."],
["<b><table><tr><td>H</td><td>K</td></tr><tr><td>a "+N("x")+" z</td><td>c</td></tr></table></b>","First.\n\n\n| **H**         | **K** |\n| ------------- | ----- |\n| **a** x **z** | **c** |"],
[`<b><ol><li>one</li><li>${N("two")}</li><li>three</li></ol></b>`,"First.\n\n1. **one**\n2. two\n3. **three**"],[`<b><h2>a ${N("x")} z</h2></b>`,"First.\n\n## a x z"],["<b><p>one</p><p>two</p></b>","First.\n\n**one**\n\n**two**"],
[`<span style="font-weight:700"><p>one ${N("two")} three</p><p>four</p></span>`,"First.\n\n**one** two **three**\n\n**four**"],[`<p><b>go <del>${N("old")}</del> now</b></p>`,"First.**go** ~~old~~ **now**"],
[`<p><b><span style="font-weight:400">a ${N("b")} c</span> d</b></p>`,"First.a b c **d**"],[`<p><b><i>one${N(", two")}</i></b></p>`,"First.***one**, two*"]];
module.exports=async p=>{
 const go=async(html,o)=>{const plain=await p.evaluate(h=>{const d=document.createElement('div');d.innerHTML=h;document.body.append(d);const t=d.innerText;d.remove();return t.trim()||'x'},html);return (await paste(p,{plain,html,...o})).saved};
 for(const h of C){console.log(h);const x=await go(h,{md:'Thefirst.\n',at:'first'});
  const stars=await p.evaluate(()=>{const c=document.querySelector('.vditor-ir .vditor-reset').cloneNode(true);c.querySelectorAll('.vditor-ir__marker,.vditor-ir__preview').forEach(m=>m.remove());return c.innerText});
  console.log('   PAGE',JSON.stringify(x),/[*~]/.test(stars)?'STARS '+JSON.stringify(stars):'');
  console.log('   CELL',JSON.stringify((await go(h,{md:T,at:'Green'})).split('\n').slice(2).join('\n')))}
 console.log('=== #501');
 for(const [h,w] of K){const x=(await go(h,{md:'First.\n',at:'First.',after:6})).trim();console.log(x===w?'same':'DIFF '+h+'\n   want '+JSON.stringify(w)+'\n   got  '+JSON.stringify(x))}
 console.log('=== Source mode');await p.evaluate(()=>window.ouro.setMode('sv'));await p.waitForTimeout(800);
 for(const h of C)console.log(h+'\n   SV',JSON.stringify(await go(h,{md:'Thefirst.\n',at:'first'})));
};
