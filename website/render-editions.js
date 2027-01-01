// 在 Chromium 中打开 dist/poster/ 后调用 renderEdition(name)。
// glass、polar、grain 返回 WebP，pixel 返回 PNG，均为不含前缀的 base64。
// 仅在修改画面时重新生成 dist/editions/ 中的同名素材。
function renderEdition(edition) {
 if(!['glass','polar','pixel','grain'].includes(edition))throw new Error('未知海报素材')
 const scale=edition==="pixel" ? 1/3 : 2
 const el=document.createElement('canvas'),c=el.getContext('2d')
 const W=el.width=1440*scale,H=el.height=900*scale
 const {sqrt,floor,round,min,max,abs,exp,cos,sin,PI}=Math
 let seed=12871
 function rng(){return (seed=seed*16807%2147483647)/2147483647}
 const clamp=x=>min(1,max(0,x)),g=x=>exp(-x*x),lerp=(x,y,t)=>x+(y-x)*t
 function rect(x,y,w,h,col){c.fillStyle=col;c.fillRect(x,y,w,h)}
 function grad(a,b,colors){const f=c.createLinearGradient(0,a,0,b);colors.forEach((color,i)=>f.addColorStop(i/(colors.length-1),color));return f}
 function glow(x,y,r,color){
  const grad=c.createRadialGradient(x,y,0,x,y,r)
  grad.addColorStop(0,color);grad.addColorStop(1,color.slice(0,7)+'00')
  rect(x-r,y-r,2*r,2*r,grad)
 }
 const noise=new Float32Array(65536).map(()=>rng())
 function n(x){let i=floor(x),u=x-i;return lerp(noise[i&65535],noise[(i+1)&65535],u*u*(3-2*u))}
 if(edition==='glass'){
  // 复用原版海报的字标轮廓。点、任务状态与时钟由页面单独绘制。
  const paths=Array.from(document.querySelectorAll(".monument path"),p=>p.getAttribute("d"))
  if(!paths.length)throw new Error("请在原版海报页生成玻璃字标")
  c.save();c.scale(2,2);c.translate(254,153);c.fillStyle='#fff'
  for(const d of paths)c.fill(new Path2D(d),'evenodd')
  c.restore()
  const mask=c.getImageData(0,0,W,H).data
  // 两次反向扫描估算到字形边缘的距离，平滑后用梯度控制折射。
  const field=new Float32Array(W*H)
  for(let i=0;i<W*H;i++)field[i]=mask[i*4+3]>127?1000:0
  for(let step of [1,-1]){
   for(let j=0;j<W*H;j++){
    let i=step===1?j:W*H-1-j
    if(!field[i])continue
    let b=i-W*step
    field[i]=min(field[i],1+field[b],1+field[i-step],1.41421+field[b+1],1.41421+field[b-1])
   }
  }
  const tmp=new Float32Array(W*H)
  function blur(radius){
   for(let row=0;row<H;row++){
    let v=0
    for(let i=row*W;i<(row+1)*W;i++){
     v+=(field[i+radius]||0)-(field[i-radius-1]||0)
     tmp[i]=v/(2*radius+1)
    }
   }
   for(let x=0;x<W;x++){
    let v=0
    for(let i=x;i<W*H;i+=W){
     v+=(tmp[i+radius*W]||0)-(tmp[i-(radius+1)*W]||0)
     field[i]=v/(2*radius+1)
    }
   }
  }
  blur(4);blur(7);blur(5)
  const out=c.createImageData(W,H)
  for(let X=0;X<W;X++){
   let x=X/2,u=x/1440
   for(let Y=0;Y<H;Y++){
    const y=Y/2,i=Y*W+X,d=field[i]/2
    let r=248,b=255,a=251
    function tint(R,G,B,t){t=clamp(t);r+=(R-r)*t;a+=(G-a)*t;b+=(B-b)*t}
    const band=(y-450-125*sin(4.5*u+.15)+78*u)
    tint(152,200,255,g((x-190)/496)*g((y-413)/382)*.8)
    tint(176,155,255,g((x-1420)/510)*g((y-410)/317)*.61)
    tint(255,193,178,g((x-980)/430)*g((y-404)/220)*.6)
    tint(138,164,255,.4*g(band/150))
    tint(167,247,255,.42*g((band-98)/160))
    tint(255,255,255,.68*g((band-18)/66))
    if(x>172&&x<1260&&y>140&&y<700){
      const s=field[i-55*W-12]/62
      tint(35,67,149,.5*s)
      tint(96,115,194,.2*field[i-97*W-22]/68)
      tint(255,255,255,.9*field[i-79*W-5]/65)
    }
    if(mask[i*4+3]){
      const nx=(field[i+2]-field[i-2])/4,ny=(field[i+W*2]-field[i-W*2])/4
      const curve=1/(1+d*.068)
      const U=u+nx*curve*.38
      const refl=band+ny*curve*315+nx*curve*180
      const f=d+3.4*nx+3*ny+.9*sin(26*u)
      tint(179,213,255,.42)
      tint(40,78,178,.51*g((refl+70)/61))
      tint(106,124,219,.68*g((refl-175)/90))
      tint(101,219,255,.69*g((refl-81)/50))
      tint(255,255,255,.81*g((refl-8)/28))
      tint(255,193,152,.57*g((U-.68)/.11))
      tint(106,104,213,.35*g((U-.26)/.09))
      tint(43,69,142,.68*g((f-6)/4))
      tint(46,88,211,.61*g((f-3.2)/1.8))
      tint(60,231,255,.8*g((f-7.9)/2))
      tint(255,181,146,.84*g((f-10)/1.9))
      tint(240,240,255,.84*g((f-12)/2.6))
      tint(233,253,255,.63*g((d-15)/12))
      tint(255,255,255,.86*g((f-4.5)/1))
      tint(255,255,255,.87*g((d-3.35)/1.4))
      tint(255,255,255,.65*g((d-2)/1))
      tint(27,52,102,.71*g((d-1.1)/.77))
      tint(255,255,255,.88*g((nx+.7*ny-.95)/.16))
      tint(255,255,255,.9*g((refl-129)/10))
    }
    const v=(rng()-.5)*3
    out.data[i*4]=r+v;out.data[i*4+1]=a+v;out.data[i*4+2]=b+v;out.data[i*4+3]=255
   }
  }
  c.putImageData(out,0,0)
 }else if(edition==='polar'){
  const img=c.createImageData(W,H)
  for(let X=0;X<W;X++){
   let x=X/W
   for(let Y=0;Y<H;Y++){
    let y=Y/H
    // 湖面翻转极光，并随距离增加横向扰动。
    const lake=y>.695,delta=lake?y-.695:0
    const ripple=(n(Y*.89+x*4)+.45*n(Y*.24+x*31)-.71)*delta
    let z=lake?1.39-y+ripple*.64:y, u=lake?x+ripple*.28:x
    let r=4+13*z,b=30+39*z,a=13+37*z
    let horizon=g((z-.72)/.072)*g((u-.52)/.41)
    r+=horizon*110;a+=horizon*83;b+=horizon*59
    for(let k=0;k<2;k++){
     let f=u+.06*z+sin(z*4+3*k)*.04
     let wave=k===0?.39+.12*cos(f*6)+.05*sin(f*13):.35-.21*cos(f*5+1.3)+.06*sin(f*9)
     const d=wave-z
     const tex=.45+n(f*14+k*5)*.4+n(f*60)*.15+n(f*241)*.09+n(f*657)*.06
     const l=(g(d/.17)*.35+g(d/.045)*.54+g(d/.012)*.11+g((d-.1)/.12)*.57)*tex*clamp((d+.13)/.17)*(.63+.34*cos(f*9+k))
     r+=l*(k?42:3);a+=l*(k?95:189);b+=l*(k?186:145)
    }
    const fade=lake?.58-delta*1.65:1
    let idx=(Y*W+X)*4,t=(rng()-.5)*4
    img.data[idx]=r*fade+t;img.data[idx+1]=a*fade+t;img.data[idx+2]=b*fade+t;img.data[idx+3]=255
   }
  }
  c.putImageData(img,0,0)
  for(let i=0;i<1500;i++){
   let x=rng()*W,y=rng()*.67*H,r=rng()**6*2+.35
   c.globalAlpha=rng()*.63
   if(r>2.2)glow(x,y,10,'#80cbff')
   c.fillStyle='white';c.beginPath();c.arc(x,y,r,0,7);c.fill()
  }
  c.globalAlpha=1
 }else if(edition==='pixel'){
  rect(0,0,W,H,grad(0,245,['#6560bd','#a380d2','#f398b2','#ffbb87','#ffe39d']))
  for(let j=0;j<166;j++){
   const x=floor(rng()*W),y=floor(rng()*150)
   rect(x,y,1,1,'#fff4e7b0')
   if(j%13===0){rect(x-1,y,3,1,'#fff3d2');rect(x,y-1,1,3,'#fff3d2')}
  }
  function cloud(x,y,w,h){
   for(let i=0;i<w;i+=2){
    const q=sin(i/w*PI)
    let t=round(q*h*(.4+n(i*.047+x)*.54+n(i*.17)*.2))
    rect(x+i,y-t,2,t,'#ffdfb6')
    if(t>2)rect(x+i,y-t+2,2,t-2,'#ffb79c')
    if(t>7)rect(x+i,y-t+6,2,t-6,'#ff9b9e')
   }
  }
  for(let j=0;j<15;j++)cloud(floor(rng()*W)-60,80+floor(rng()*130),20+floor(116*rng()),6+rng()*18)
  cloud(-40,94,128,40);cloud(382,64,142,26)
  for(let layer=0;layer<4;layer++){
   const col=['#da829a','#99609c','#493c79','#252449'][layer]
   let x=-8
   while(x<W){
    const w=floor(8+rng()*19+5*layer)
    let y=round(228+layer*21-rng()*(26+16*abs(x-240)/240)-37*abs(x-240)/240)
    rect(x,y,w,H-y,col)
    rect(x,y,w,1,'#ffc1a5aa');rect(x+2,y-3,w-7,3,col)
    if(rng()>.64){
     rect(x+6,y-15,1,15,col);rect(x+6,y-16,1,2,'#ffe497')
    }
    for(let j=3;j<w-2;j+=5)for(let a=y+4;a<H;a+=6){
     if(rng()<.55)rect(x+j,a,2+round(rng()),3,rng()>.48?'#ffe29a':'#ff9f84')
    }
    x+=w-1
   }
  }
  rect(0,270,W,30,'#1b1a37');rect(0,270,W,2,'#74518d')
 }else if(edition==='grain'){
  el.width=el.height=256
  const img=c.createImageData(256,256)
  for(let i=0;i<256*256;i++){
   let g=rng()*255;img.data.set([g,g,g,255],4*i)
  }
  c.putImageData(img,0,0)
 }
 return el.toDataURL(edition==='pixel'?'image/png':'image/webp',.95).split(',')[1]
}
