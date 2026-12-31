const pw=require('playwright-core'),path=require('path'),fs=require('fs'),http=require('http');
(async()=>{
 const web=path.resolve(process.argv[2]);
 const srv=http.createServer((q,s)=>{const f=path.join(web,decodeURIComponent(q.url.split('?')[0]));
  try{const b=fs.readFileSync(f);s.writeHead(200,{'content-type':{'.html':'text/html','.js':'text/javascript','.css':'text/css','.json':'application/json'}[path.extname(f)]||'application/octet-stream'});s.end(b)}catch(e){s.writeHead(404);s.end()}}).listen(0,'127.0.0.1');
 await new Promise(r=>srv.on('listening',r));
 const b=await pw.chromium.launch({channel:'chrome'});let bad=0;
 try{const p=await b.newPage();p.setDefaultTimeout(600000);
 p.on('pageerror',e=>console.log('PAGEERROR',e.message));
 await p.addInitScript(()=>{window.__msgs=[];window.webkit={messageHandlers:{ouro:{postMessage:m=>window.__msgs.push(m)}}}});
 await p.goto('http://127.0.0.1:'+srv.address().port+'/index.html');
 await p.waitForFunction(()=>window.__ouroEditor&&window.__ouroEditor.vditor&&window.__ouroEditor.vditor.lute);
 await p.waitForTimeout(800);
 await require(path.resolve(process.argv[3]))(p);
 }catch(e){console.log('ERR',e.message.slice(0,1500));bad=1}finally{await b.close();process.exit(bad)}
})();
