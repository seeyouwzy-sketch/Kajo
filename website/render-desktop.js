// Macintosh 桌面演示的两张原创壁纸。在 Chromium 中离线调用 renderDesktop(false / true)。
function renderDesktop(night) {
 const w=2880,h=1800,canvas=document.createElement('canvas')
 canvas.width=w;canvas.height=h
 const ctx=canvas.getContext('2d'),im=ctx.createImageData(w,h)
 const {min,max,sin,cos,exp,pow,sqrt}=Math,clamp=t=>max(0,min(1,t))
 const gauss=v=>exp(-v*v)
 let seed=804
 const random=()=> (seed=seed*16807%2147483647)/2147483647
 for(let X=0;X<w;X++){
  const x=X/w
  for(let Y=0;Y<h;Y++){
   const y=Y/h
   let r=0,g=0,b=0
   function tone(R,G,B,a=1){
    a=clamp(a)
    r+=(R-r)*a;g+=(G-g)*a;b+=(B-b)*a
   }
   function bloom(u,v,rx,ry){return gauss((x-u)/rx)*gauss((y-v)/ry)}
   if(!night){
    tone(43,90,224)
    tone(117,191,255,bloom(.68,-.03,.54,.5))
    tone(227,222,255,bloom(.94,.25,.59,.42))
    tone(255,251,231,bloom(.8,.48,.4,.24))
    const z=y-.26-.31*sin(3.32*x+.22)+.18*x
    tone(149,214,255,.48*gauss((z+.106)/.126))
    tone(227,249,255,.74*gauss(z/.009))
    tone(143,169,255,.67*clamp(z*600)*gauss(z/.18))
    tone(57,71,227,.87*bloom(.04,.35,.36,.32))
    // 偏轴的明暗曲面，交叠处模拟透射和窄边的反射。
    const a=y-(.57+.16*sin(4.1*x+.24)-.15*x)
    tone(255,170,164,.58*gauss((a+.04)/.14))
    tone(255,241,213,.84*gauss(a/.012))
    if(a>0){
     tone(255,187,129)
     tone(255,221,169,.99*gauss(a/.095))
     tone(255,128,137,.94*gauss((a-.19)/.23))
     tone(255,83,102,.84*bloom(.88,.71,.26,.27))
     tone(240,105,179,bloom(.45,.74,.27,.17))
    }
    const f=y-(.22+1.53*x-.98*x*x+.13*sin(5.86*x+.34))
    tone(139,78,215,.34*gauss((f+.028)/.07))
    if(f>0){
     tone(79,59,210)
     tone(194,135,255,gauss((f-.06)/.099))
     tone(253,192,255,.96*gauss(f/.023))
     tone(75,132,255,bloom(.024,.85,.32,.48))
     tone(60,42,185,.8*bloom(.4,.82,.27,.15))
     tone(214,46,164,.8*bloom(.9,.94,.33,.27))
    }
    const t=y-.69-.235*sin(3.7*x-.82)
    tone(249,187,232,.8*gauss(t/.011))
    if(t>0){
     tone(15,43,157)
     tone(77,127,254,gauss((t-.035)/.15))
     tone(134,208,255,.8*gauss(t/.025))
     tone(32,20,131,bloom(.53,1,.36,.26))
     tone(123,49,214,bloom(.95,1,.31,.29))
    }
   }else{
    tone(5,7,25)
    tone(24,32,105,bloom(.64,.28,.5,.36))
    tone(88,31,116,bloom(.94,.84,.55,.27))
    for(let j=0;j<4;j++){
     const d=y-(.03+j*.21+.38*sin(x*3.55+j*.45+.38)-.20*x+.32*x*x)
     const light=.5+.45*cos(x*6.4+j*2.34)
     tone(82,73,238,gauss(d/.105)*.72)
     tone(113,202,255,gauss(d/.022)*light)
     if(d>0){
      tone(9,9,35,.91)
      tone(68,38,191,gauss(d/.16)*light)
      tone(182,98,255,gauss(d/.044)*light)
      tone(220,243,255,gauss(d/.005)*light)
      tone(245,77,174,gauss((d-.16)/.11)*bloom(.77,.69,.24,.27))
     }
    }
    tone(39,144,255,bloom(.04,.45,.17,.46)*.58)
   }
   const n=(random()+random()-1)*4,off=4*(Y*w+X)
   im.data[off]=r+n;im.data[off+1]=g+n;im.data[off+2]=b+n;im.data[off+3]=255
  }
 }
 ctx.putImageData(im,0,0)
 return canvas.toDataURL('image/webp',.945).split(',')[1]
}
