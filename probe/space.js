module.exports=async p=>{const r=await p.evaluate(()=>{const l=window.__ouroEditor.vditor.lute;const o=[];
 const t=c=>'| a | b |\n| --- | --- |\n| '+c+' | z |\n';
 for(const c of ['x \\<div> y','x \\> y \\> z','x y \\< z','x **b** \\< z','x\\< z','x \\* y','x  \\* y','x \\\\ y','x &lt;div> y','x \\[a](b)','x `c` \\< d']){const ir=l.Md2VditorIRDOM(t(c));const td=/<td[^>]*>([^]*?)<\/td>/.exec(ir);o.push(c+'\n   READ '+td[1].replace(/ class="[^"]*"/g,'')+'\n   SAVE '+l.VditorIRDOM2Md(ir).split('\n')[2]);
  const spin=l.SpinVditorIRDOM(ir.replace(/(<td[^>]*>)[^]*?(<\/td>)/,(_,a,b)=>a+c.replace(/&/g,'&amp;').replace(/</g,'&lt;')+'<wbr>'+b));o.push('   SPIN '+(/<td[^>]*>([^]*?)<\/td>/.exec(spin)||[,spin])[1].replace(/ class="[^"]*"/g,'')+'\n   SAVE '+l.VditorIRDOM2Md(spin).split('\n')[2])}
 return o});r.forEach(x=>console.log(x))}
