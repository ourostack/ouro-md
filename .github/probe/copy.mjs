import { webkit } from 'playwright';
const docs = ['1. **ab** c\n2. d **ef**\n','> q **ab c** d\n\n**e** f\n','- [ ] **ab** c\n','Some **loud words** here.\n','*one* and **two *three* four** end\n','a ~~gone now~~ b ***all of it*** c\n','__under__ _line_ x\n','| A | B |\n| --- | --- |\n| x **bold it** y | *i* |\n','- **one** two\n- three *four*\n','p **a**\n\n**b c** q\n','see [**bold** link](https://e.com) and `co de` **x `y` z**\n','# Big **head** end\n','한국어 **굵은 글** 끝, **bold**text\n','***a b*** c\n','~~a *b c* d~~ e\n','**a ~~b c~~ d** e\n','x ``a ``` b`` y\n','x `` `a` `` y\n','> **ab c**\n','- **ab c**\n','a ~b c~ d\n','a __b c__ _d e_ f\n','~~[a b](u) c~~ d\n','**a \\* b** c\n'];
const b = await webkit.launch();
async function run(url) {
  const p = await b.newPage(); const out = [];
  await p.addInitScript(() => { window.sent = []; Object.defineProperty(window, 'webkit', { value: { messageHandlers: { ouro: { postMessage: m => window.sent.push(m) } } } }); });
  p.on('pageerror', e => console.log('PAGEERROR', String(e).slice(0,200)));
  await p.goto(url); await p.waitForFunction(() => window.__ouroEditor, null, { timeout: 30000 });
  for (const doc of docs) out.push(...await p.evaluate(async doc => {
    window.ouro.setValue(doc); await new Promise(d => setTimeout(d, 400));
    const page = document.querySelector('.vditor-ir .vditor-reset'), walk = document.createTreeWalker(page, NodeFilter.SHOW_TEXT), at = [], res = [];
    while (walk.nextNode()) for (let i = 0; i <= walk.currentNode.data.length; i++) at.push([walk.currentNode, i]);
    page.focus();
    const lute = window.__ouroEditor.vditor.lute, flat = s => s.replace(/[\s\u200b]+/g, '');
    for (let i = 0; i < at.length; i++) for (let j = i + 1; j < at.length; j++) {
      getSelection().setBaseAndExtent(at[i][0], at[i][1], at[j][0], at[j][1]);
      const data = new DataTransfer(), clone = document.createElement('div'); clone.append(getSelection().getRangeAt(0).cloneContents());
      clone.querySelectorAll('.vditor-ir__marker').forEach(m => m.remove());
      const seen = clone.textContent;
      const spots = []; for (let k = i; k < j; k++) { const [n, o] = at[k]; if (at[k + 1][0] === n && n.data[o] !== '\u200b' && !n.parentElement.closest('.vditor-ir__marker')) spots.push(k); }
      page.dispatchEvent(new ClipboardEvent('copy', { clipboardData: data, bubbles: true, cancelable: true }));
      const md = data.getData('text/plain'), drawn = document.createElement('div'); drawn.innerHTML = lute.Md2HTML(md);
      res.push([i + '-' + j, seen, md, flat(drawn.textContent) === flat(seen), doc + '|' + spots[0] + '-' + spots[spots.length - 1]]);
    }
    return res;
  }, doc));
  await p.close(); return out;
}
const uneven = (rows, name) => { const by = new Map(); rows.forEach(r => { if (r[4].endsWith('|undefined-undefined')) return; if (!by.has(r[4])) by.set(r[4], new Map()); by.get(r[4]).set(r[2], r[1]); });
  const bad = [...by].filter(([, m]) => m.size > 1); console.log(`SAME WORDS ${name}: ${by.size} selections, ${bad.length} copied more than one way`);
  if (name === 'now') bad.slice(0, 60).forEach(([k, m]) => console.log('UNEVEN', JSON.stringify(k), JSON.stringify([...m]))); };
const old = await run(process.argv[2]), now = await run(process.argv[3]);
uneven(old, 'before'); uneven(now, 'now');
let better = 0, worse = 0; const seen = new Set();
now.forEach(([w, s, md, ok], i) => { const o = old[i]; if (ok && !o[3]) better++; if (!ok && o[3]) { worse++; console.log('WORSE', JSON.stringify(s), JSON.stringify(o[2]), JSON.stringify(md)); }
  const k = s + md; if (!ok && !seen.has(k) && seen.size < 60) { seen.add(k); console.log('STILL', JSON.stringify(s), JSON.stringify(o[2]), JSON.stringify(md)); }
  if (ok && o[3] && md !== o[2] && !seen.has('c' + k) ) { seen.add('c' + k); if (seen.size < 160) console.log('CHANGED', JSON.stringify(s), JSON.stringify(o[2]), JSON.stringify(md)); } });
console.log(`COPIES ${now.length}, right before ${old.filter(x => x[3]).length}, right now ${now.filter(x => x[3]).length}, better ${better}, worse ${worse}`);
for (const [name, url] of [['before', process.argv[2]], ['now', process.argv[3]]]) {
  const p = await b.newPage(); await p.addInitScript(() => { Object.defineProperty(window, 'webkit', { value: { messageHandlers: { ouro: { postMessage: () => {} } } } }); });
  await p.goto(url); await p.waitForFunction(() => window.__ouroEditor, null, { timeout: 30000 });
  for (const n of [500, 5000]) console.log('TIME', name, n, 'paragraphs', JSON.stringify(await p.evaluate(async n => {
    window.ouro.setValue('a **b c** d ~~e f~~ g\n\n'.repeat(n)); await new Promise(d => setTimeout(d, 4000));
    const page = document.querySelector('.vditor-ir .vditor-reset'), blocks = page.children, out = {}; page.focus();
    const time = (k, a, b) => { getSelection().setBaseAndExtent(a.firstChild, 0, b.lastChild, 1); const t = performance.now(); page.dispatchEvent(new ClipboardEvent('copy', { clipboardData: new DataTransfer(), bubbles: true, cancelable: true })); out[k] = Math.round(performance.now() - t); };
    for (const [k, i] of [['start', 0], ['middle', n >> 1], ['end', n - 2]]) time(k, blocks[i], blocks[i + 1]);
    time('all', blocks[0], blocks[n - 1]); return out; }, n)));
  await p.close(); }
await b.close();
