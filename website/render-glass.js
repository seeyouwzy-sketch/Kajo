function renderGlass() {
 // 在两倍分辨率下绘制，再将结果静态交付，页面加载时不执行渲染。
 const W=3200,H=2000,c=document.createElement('canvas')
 c.width=W;c.height=H
 const ctx=c.getContext('2d'),buf=ctx.createImageData(W,H),pixels=buf.data
 const {sin,cos,exp,min,max}=Math
 const clamp=t=>max(0,min(1,t))
 const gauss=x=>exp(-x*x)
 let seed=3524
 const rng=()=> (seed=seed*16807%2147483647)/2147483647
 for(let i=0;i<W;i++){
  const x=i/2,u=x/1600
  let red,green,blue
  function tint(r,g,b,k){
   red+=(r-red)*k; green+=(g-green)*k; blue+=(b-blue)*k
  }
  // 从远到近的三条曲面轮廓。
  const sheets=[
    727+259*sin(u*5.1-1.22)-210*u,
    1090-315*cos(u*4.45+1.95)-441*u,
    790+108*sin(5.35*u-.4)-63*u,
  ]
  for(let j=0;j<H;j++){
   const y=j*.5
   red=248;green=250;blue=255
   tint(167,210,255,gauss((x-50)/470)*gauss((y-410)/400)*.75)
   tint(183,173,250,gauss((x-1560)/540)*gauss((y-580)/435)*.73)
   tint(255,204,204,gauss((x-1260)/338)*gauss((y-480)/205)*.46)
   tint(255,255,255,gauss((x-760)/590)*gauss((y-380)/520)*.9)
   tint(95,146,251,gauss((y-1000)/310)*.6)
   tint(208,229,255,gauss((y-4)/234)*.42)
   function surface(index,thick,width,strength,r,g,b,prism){
    // d 是到轮廓的竖直距离。让高光、色散和厚度阴影随轮廓变化。
    const d=y-sheets[index],t=d/thick, w=width*(.65+.65*gauss((x-1260)/240))
    if(d<-130)return
    const s=strength;prism*=.58
    const reflect=(a,b,c,k)=>tint(a,b,c,clamp(k*s))
    reflect(48,92,186,.2*gauss((d+11)/38))
    reflect(255,255,255,.7*gauss((d+5)/8))
    if(d<0)return
    reflect(r,g,b,.74*gauss((t-.28)/.87))
    reflect(255,255,255,.55*gauss((t-.78)/.56))
    reflect(253,253,255,.5*gauss((t-.05)/.16))
    reflect(44,98,213,.36*gauss((t-.018)/.035))
    reflect(236,248,255,.81*gauss((t-.009)/.008))
    reflect(255,255,255,.94*gauss((t-.26)/.19)*prism)
    reflect(204,145,255,.55*gauss((d-w*2.8)/(w*.75))*prism)
    reflect(255,178,157,.72*gauss((d-w*2.05)/(w*.7))*prism)
    reflect(255,255,221,.94*gauss((d-w*1.47)/(w*.4))*prism)
    reflect(65,202,255,.67*gauss((d-w)/(w*.41))*prism)
    reflect(30,78,200,.64*gauss((d-w*.4)/(w*.36)))
    reflect(255,255,255,.99*gauss(d/(1.6+2*prism)))
    reflect(255,255,255,.72*gauss((d-w*.77)/(1+prism*3)))
    reflect(255,255,255,.8*gauss((d-w*.03)/1.35))
    reflect(207,255,255,.72*gauss((t-.42)/.36)*gauss((x-1014)/245))
    reflect(225,224,255,.63*gauss((t-.49)/.41)*gauss((x-265)/438))
    reflect(26,78,191,.39*gauss((d-w*1.18)/(w*.45))*gauss((x-1475)/210))
    reflect(255,255,255,.75*gauss((d-w*.54)/1.2))
    reflect(255,255,255,.4*gauss((t-.06)/.16)*gauss((x-85)/190))
    reflect(255,255,255,.82*gauss((t-.89)/.36)*gauss((x-640)/620))
   }
   surface(0,355,9+16*sin(u*6+1.1)**2,.88,82,145,252,gauss((x-100)/280))

   surface(1,370,5+23*sin(u*6)**2,.9,83,78,228,gauss((x-1240)/270))
   surface(2,320,6+17*sin(u*6)**2,.85,60,155,251,gauss((x-665)/470))
   const off=(j*W+i)*4,noise=(rng()+rng()-1)*2.1
   pixels[off]=red+noise;pixels[off+1]=green+noise;pixels[off+2]=blue+noise;pixels[off+3]=255
  }
 }
 ctx.putImageData(buf,0,0)
 return c.toDataURL('image/webp',.95).split(',')[1]
}
