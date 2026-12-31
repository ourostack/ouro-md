import { webkit } from 'playwright';
const table = '| Boat | Colour |\n| --- | --- |\n| Swift | Green |\n';
const T = '\tone\n\ttwo', cases = [], add = (n, plain, html, o = {}) => cases.push({ n, plain, html, doc: table + '\nAfter\n', from: 'Green', a: 0, to: null, b: 0, ev: 'paste', ...o });
const pre = '<pre>\tone\n\ttwo</pre>';
const kinds = { pre: [T, pre], 'pre end': [T + '\n', '<pre><code>\tone\n\ttwo\n</code></pre>'], untabbed: ['one\ntwo', '<pre>one\ntwo</pre>'], crlf: ['one\r\ntwo\r\n', '<pre>one\r\ntwo</pre>'],
  vscode: [T, '<meta charset="utf-8"><div style="font-family: Menlo, monospace; white-space: pre;"><div>\tone</div><div>\ttwo</div></div>'],
  xcode: [T, '<html><body>\n<p class="p1">\tone</p>\n<p class="p1">\ttwo</p>\n</body></html>'], line: ['one', '<pre>one</pre>'], 'vscode line': ['one', '<div style="font-family: monospace"><span>one</span></div>'],
  source: ['one\ntwo', '<table><tbody><tr><td class="line-number"></td><td class="line-content">one</td></tr><tr><td class="line-number"></td><td class="line-content">two</td></tr></tbody></table>'],
  fence: ['```js\none\n```', '<pre>```js\none\n```</pre>'], entities: ['a < b && c | d\n---\nx', '<pre>a &lt; b &amp;&amp; c | d\n---\nx</pre>'], blanks: ['\n\none\n\n\ntwo\n\n', '<pre>\n\none\n\n\ntwo\n\n</pre>'],
  'pre in div': [T, '<div><p></p>' + pre + '</div>'], 'two pres': ['a\nb', '<pre>a</pre><pre>b</pre>'], 'words and pre': ['hi\none\ntwo', '<p>hi</p><pre>one\ntwo</pre>'], 'not code': ['one\ntwo', '<p>one</p><p>two</p>'] };
for (const [k, [p, h]] of Object.entries(kinds)) for (const [w, o] of Object.entries({ start: {}, mid: { a: 2 }, end: { a: 5 }, over: { to: 'Green', b: 5 }, header: { from: 'Colour' }, 'two cells': { from: 'Swift', a: 2, to: 'Green', b: 3 }, 'to after': { from: 'Green', a: 2, to: 'After', b: 2 }, 'para': { from: 'After', a: 5 } }))
  add(k + ' ' + w, p, h, o);
for (const [w, doc] of Object.entries({ quote: '> | A | B |\n> | --- | --- |\n> | Swift | Green |\n\nAfter\n', list: '- | A | B |\n  | --- | --- |\n  | Swift | Green |\n- next\n', bold: '| A | B |\n| --- | --- |\n| Swift | **Green** x |\n', code: '| A | B |\n| --- | --- |\n| Swift | `Green` x |\n', last: table })) for (const a of [0, 2, 5]) add('in ' + w + ' ' + a, T, pre, { doc, a });
for (const k of ['pre', 'vscode', 'not code']) add('drop ' + k, ...kinds[k], { ev: 'drop', a: 2 }); add('drop own', T, pre, { ev: 'drop', a: 2, own: 1 });
const D='| Boat | Colour | Size |\n| --- | --- | --- |\n| Swift | `Green` | Last |\n\nAfter\n\nUse `make` then stop.\n\nOther\n',C='<pre>one\ntwo</pre>',R='<p>Run:</p>'+C;
for (const [f,t,at,h,ev] of [['Green','Last','Green',C,'paste'],['Swift','Swift','Green',C],['Green','Green','Swift',C],['After','After','Green',C],['Last','After','Green',C],['Last','After','Green',R],['Last','After','Swift',C],['Green','Last','Green',R,'paste'],['Swift','Swift','Green',R],['Green','Green','Green',R],['Swift','Swift','Green','<pre>one</pre><pre>two</pre>'],['After','After','Green','<p>one</p><p>two</p>'],['After','After','Swift',C],['Last','After','After',C]])
  add('CELLCODE '+(ev||'drop')+' '+f+'-'+t+' at '+at+' '+h.replace(/\n/g,' '), (h===R?'Run:\n':'')+'one\ntwo', h, {doc:D,from:f,a:2,to:t,b:2,at,ev:ev||'drop'});
const N='<p>one</p><p>two</p>', L='<div style="font-family: Menlo, monospace; white-space: pre;"><div>one</div></div>';
for (const [f,t] of [['After','After'],['Swift','Swift'],['Last','After'],['After','Last'],['Green','Green']]) for (const at of ['Swift','Green','Other','make']) for (const [k,h,plain] of [['code',C,'one\ntwo'],['caption',R,'Run:\none\ntwo'],['words',N,'one\ntwo'],['line',L,'one'],['plain','','one\ntwo']])
  add('POINT '+f+'-'+t+' at '+at+' '+k, plain, h, {doc:D,from:f,a:2,to:t,b:t===f?4:2,at,point:1,ev:'drop'});
cases.splice(0, cases.length, ...cases.filter(c => /CELLCODE|POINT|^drop/.test(c.n)));
const b = await webkit.launch();
async function run(url) { let doing = ''; const which = url.includes('/main/') ? 'MAIN' : 'FIX'; const out = [], p = await b.newPage();
  await p.addInitScript(() => { Object.defineProperty(window, 'webkit', { value: { messageHandlers: { ouro: { postMessage: () => {} } } } }); });
  p.on('pageerror', e => console.log('PAGEERROR', which, 'during', doing, String(e).slice(0, 200)));
  await p.goto(url); await p.waitForFunction(() => window.__ouroEditor, null, { timeout: 30000 });
  for (const c of cases) { doing = c.n; out.push(await p.evaluate(async c => { const pause = ms => new Promise(d => setTimeout(d, ms)), v = window.__ouroEditor.vditor;
    window.ouro.setValue(c.doc); await pause(150); v.undo.clearStack(v); v.undo.addToUndoStack(v);
    const page = document.querySelector('.vditor-ir .vditor-reset');
    const find = t => { const w = document.createTreeWalker(page, 4); while (w.nextNode()) if (w.currentNode.data.includes(t)) return w.currentNode; };
    page.focus(); const f = find(c.from), t = c.to ? find(c.to) : f; const at = f.data.indexOf(c.from) + c.a;
    getSelection().setBaseAndExtent(f, at, t, c.to ? t.data.indexOf(c.to) + c.b : at);
    const d = new DataTransfer(); d.setData('text/plain', c.plain); if (c.html) d.setData('text/html', c.html); if (c.own) d.setData('application/editor', 'application/editor');
    let spot = {}; if (c.point) { const r = document.createRange(), n = find(c.at), i = n.data.indexOf(c.at) + 2; r.setStart(n, i); r.setEnd(n, i + 1); const q = r.getBoundingClientRect(); spot = { clientX: q.left + 1, clientY: q.top + q.height / 2 }; }
    (c.at ? find(c.at) : f).parentElement.dispatchEvent(c.ev === 'drop' ? new DragEvent('drop', { ...spot, dataTransfer: d, bubbles: true, cancelable: true }) : new ClipboardEvent('paste', { clipboardData: d, bubbles: true, cancelable: true }));
    await pause(250); const got = window.ouro.getValue(); await pause(1000); document.execCommand('insertText', false, 'Z'); await pause(100); const typed = window.ouro.getValue(); await pause(1000);
    window.ouro.undo(); await pause(80); window.ouro.undo(); await pause(80); return [got, typed, window.ouro.getValue() === c.doc]; }, c)); }
  await p.close(); return out; }
const old = await run(process.argv[2]), now = await run(process.argv[3]);
cases.forEach((c, i) => { const s = JSON.stringify, o = old[i], n = now[i]; console.log((s(o) === s(n) ? 'SAME ' : 'DIFF ') + c.n + '\n   old ' + s(o[0]) + ' undo ' + o[2] + '\n   new ' + s(n[0]) + ' undo ' + n[2] + '\n   typed ' + s(n[1])); });
await b.close();
