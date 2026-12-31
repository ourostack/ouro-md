exports.paste=(p,a)=>p.evaluate(async a=>{
 const pause=ms=>new Promise(r=>setTimeout(r,ms));
 if(a.md!=null){window.ouro.setValue(a.md);await pause(250)}
 const page=document.querySelector(window.__ouroEditor.vditor.currentMode==='sv'?'.vditor-sv':'.vditor-ir .vditor-reset');
 const w=document.createTreeWalker(page,NodeFilter.SHOW_TEXT);let n;while(w.nextNode())if(w.currentNode.data.includes(a.at)){n=w.currentNode;break}
 if(!n)return 'NO TARGET';
 page.focus();const o=n.data.indexOf(a.at)+(a.after||0);getSelection().setBaseAndExtent(n,o,n,o+(a.sel||0));
 const d=new DataTransfer();d.setData('text/plain',a.plain);if(a.html)d.setData('text/html',a.html);
 n.parentElement.dispatchEvent(new ClipboardEvent('paste',{clipboardData:d,bubbles:true,cancelable:true}));
 await pause(1200);
 const out={saved:window.ouro.getValue(),page:page.innerText};
 if(a.undo){window.ouro.undo();await pause(300);out.undo=window.ouro.getValue();window.ouro.redo();await pause(300);out.redo=window.ouro.getValue();out.redoPage=page.innerText}
 return out},a);
