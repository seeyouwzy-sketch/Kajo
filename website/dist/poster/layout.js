const $=s=>document.querySelector(s), all=s=>[...document.querySelectorAll(s)]
const tasks=[
 ['codex','Codex','合并登录改动','等待确认','两个分支修改了同一行，需要你选择保留哪个版本。','wait'],
 ['antigravity','Antigravity','检查深色模式','已完成','已修复 2 处文字对比度问题，预览截图已更新。','done'],
 ['trae','TRAE','运行回归测试','运行中','已通过 18 项测试，正在检查离线同步。','run']
]
const rail=all('.rail button'), windows=all('.win'), views=all('.view')
const reduced=matchMedia('(prefers-reduced-motion: reduce)')
const compact=matchMedia('(max-width:700px)')
const desktop=$('#desk'), detail=$('#detail')
let firstPlay=true
let view, which=-1, pinned=false, hideTimer, gathered=false, playing=false, elapsed=9, frame, last=0
for(let i=0;i<16;i++)rail[2].append(document.createElement('i'))
function current(i){
 if(view!==3)return i
 return (i===0&&elapsed<7.5)||(i===1&&elapsed<4)?2:i
}
function close(){
 if(detail.contains(document.activeElement))rail[3].focus({preventScroll:true})
 clearTimeout(hideTimer)
 which=-1;pinned=false;detail.hidden=true
 document.body.classList.remove('peeking')
 rail.forEach(b=>b.classList.remove('selected'))
}
function show(index,pin,source=false){
 clearTimeout(hideTimer)
 const key=source?index+4:index
 if(pin&&pinned&&which===key){close();return}
 if(playing)setPlaying(false)
 which=key;pinned=pin
 document.body.classList.add('peeking')
 const filter=source?current(index):index
 rail.forEach((b,i)=>b.classList.toggle('selected',i===filter))
 $('#content').innerHTML=tasks.map(([mark,name,title,status,note,kind],i)=>{
   if(source ? i!==index : index!==3&&current(i)!==index)return ''
   if(current(i)!==i){status='运行中';kind='run';note=i?'正在比对白天和夜间主题。':'正在检查两个分支的差异。'}
   return '<article class="'+kind+'"><div><img src="../marks/'+mark+'.png" alt="">'+name+'<small><b></b>'+status+'</small></div><strong>'+title+'</strong><p>'+note+'</p></article>'
 }).join('')||'<article>暂时没有对应任务</article>'
 detail.hidden=false
}
function bind(button){
 const i=+button.dataset.task
 button.onclick=()=>show(i,true,i!==3&&!button.closest('.rail'))
 if(button.closest('.rail'))button.onpointerenter=e=>{
  if(!pinned&&e.pointerType==='mouse'&&!playing)show(i,false)
 }
}
all('[data-task]').forEach(bind)
$('aside').onpointerenter=()=>clearTimeout(hideTimer)
$('aside').onpointerleave=()=>{if(!pinned)hideTimer=setTimeout(close,200)}
$('.cap button').onclick=close
document.addEventListener('pointerdown',e=>{if(!e.target.closest('aside,button'))close()})
all('[data-about]').forEach(b=>b.onclick=()=>{close();setPlaying(false);$('dialog').showModal()})
function fold(){
 close()
 gathered=!gathered
 if(gathered){
   windows.forEach((win,i)=>{
     const a=win.getBoundingClientRect(),b=rail[i].getBoundingClientRect()
     win.style.setProperty('--x',(b.x+b.width/2-a.x-a.width/2)+'px')
     win.style.setProperty('--y',(b.y+b.height/2-a.y-a.height/2)+'px')
     win.style.transitionDelay=i*70+'ms'
   })
 }
 $('.windows').inert=gathered
 desktop.classList.toggle('gathered',gathered)
 $('.focus h1').innerHTML=gathered?'让桌面<br>安静下来。':'把三个 Agent<br>收成一束光。'
 $('.fold span').textContent=gathered?'还原窗口':'收进 Kajo'
 $('.fold svg').style.transform=gathered?'rotate(180deg)':''
 if(!reduced.matches)rail.slice(0,3).forEach((b,i)=>b.animate([{scale:1},{scale:1.19},{scale:1}],{duration:460,delay:580+i*70}))
}
$('.fold').onclick=fold

const canvas=$('#light'),ctx=canvas.getContext('2d'),seek=$('#seek')
const nodes=tasks.map(([mark,name,title],i)=>{
 const el=document.createElement('button')
 el.className='source';el.dataset.task=i
 el.innerHTML='<span class="tile"><img src="../marks/'+mark+'.png" alt=""></span><span><strong>'+name+'</strong><small>'+title+'<b></b></small></span>'
 $('#signals').append(el);bind(el);return el
})
let w,h,tracks=[],phase=-1
function signalState(){
 const next=(elapsed>=4?1:0)+(elapsed>=7.5?1:0)
 $('#timestamp').textContent='00:'+String(Math.floor(elapsed)).padStart(2,'0')
 seek.value=elapsed;seek.style.setProperty('--progress',(elapsed/12*100)+'%')
 if(next===phase)return
 phase=next
 $('.headline h2').innerHTML=['三个 Agent，正在并行。','三个 Agent，<em style="color:#81aaff">一个</em>已完成。','三个 Agent，<em>一个</em>在等你。'][phase]
 rail[0].classList.toggle('quiet',phase<2)
 rail[1].classList.toggle('quiet',phase<1)
 nodes.forEach((el,i)=>{
  const t=tasks[current(i)]
  el.className='source '+t[5];el.querySelector('b').textContent=t[3]
 })
 measure()
}
function measure(){
 if(view!==3)return
 const bounds=canvas.getBoundingClientRect()
 w=bounds.width;h=bounds.height
 const d=Math.min(2,window.devicePixelRatio||1)
 if(canvas.width!==Math.round(w*d)||canvas.height!==Math.round(h*d)){
   canvas.width=Math.round(w*d);canvas.height=Math.round(h*d);ctx.setTransform(d,0,0,d,0,0)
 }
 tracks=nodes.map((el,i)=>{
   const state=current(i),r=rail[state].getBoundingClientRect()
   const y=h*(compact.matches?[.3,.485,.675]:[.365,.545,.726])[i]
   el.style.left=(compact.matches?[6,13,6]:[10,22,10])[i]+'%';el.style.top=y+'px'
   const x=el.getBoundingClientRect().right-bounds.x+Math.min(w*.025,32)
   const endY=r.top-bounds.top+r.height/2+(state===2?(i-2)*16:0)
   return {x,y,endX:r.left-bounds.x+r.width*.45,endY,color:['#ff944a','#6094ff','#16d6af'][state]}
 })
}
function render(time){
 if(view!==3)return
 ctx.clearRect(0,0,w,h)
 ctx.globalCompositeOperation='lighter'
 const wave=time*.00042
 tracks.forEach(({x,y,endX,endY,color},i)=>{
   const length=endX-x, height=Math.min(66,h*.068,length*.17)
   function point(t,k){
     const spread=Math.sin(t*Math.PI)
     const bow=height*spread*(Math.sin(t*7+i*1.9+wave)*.42+Math.sin(t*12-wave+i)*.14)
     const ribbon=spread*height*k*(.22+Math.cos(t*8+wave+i*1.4)*.65)
     return [x+t*length,y+(endY-y)*t*t*(3-2*t)+bow+ribbon]
   }
   const light=ctx.createLinearGradient(x,y,endX,endY)
   light.addColorStop(0,color+'33');light.addColorStop(.43,color);light.addColorStop(1,color+'a9')
   ctx.strokeStyle=light;ctx.fillStyle=color
   for(let k=-17;k<=17;k++){
     ctx.lineWidth=k===0?1.3:.75;ctx.globalAlpha=k===0?.8:.17
     ctx.beginPath()
     for(let s=0;s<=135;s++)ctx.lineTo(...point(s/135,k/17))
     ctx.stroke()
     if(k===0){
       ctx.globalAlpha=.058;ctx.lineWidth=12;ctx.shadowBlur=30;ctx.shadowColor=color;ctx.stroke();ctx.shadowBlur=0
     }
     const t=(wave*(.28+.011*k)+i*.27+3.1+k*.161)%1
     const [px,py]=point(t,k/17)
     ctx.globalAlpha=.7;ctx.beginPath();ctx.arc(px,py,k%5===0?1.6:.76,0,Math.PI*2);ctx.fill()
   }
   const t=(wave*.57+i*.29)%1
   const [px,py]=point(t,0)
   const glow=ctx.createRadialGradient(px,py,0,px,py,35)
   glow.addColorStop(0,'#ffffffcc');glow.addColorStop(.12,color+'aa');glow.addColorStop(1,color+'00')
   ctx.fillStyle=glow;ctx.fillRect(px-35,py-35,70,70)
   ctx.globalAlpha=.9;ctx.fillStyle='#ffffff';ctx.beginPath();ctx.arc(px,py,2.6,0,Math.PI*2);ctx.fill()
 })
}
function tick(now){
 if(view!==3)return
 if(playing){
   elapsed=Math.min(12,elapsed+Math.min(100,now-last)/1000)
   signalState()
   if(elapsed===12)setPlaying(false)
 }
 last=now;render(reduced.matches?2800:now)
 if(playing||!reduced.matches)frame=requestAnimationFrame(tick)
}
function setPlaying(val){
 playing=val
 $('#playback use').setAttribute('href',val?'#pause':'#play')
 $('#playback').setAttribute('aria-label',val?'暂停':'播放状态变化')
}
$('#playback').onclick=()=>{
 close()
 if(!playing&&(firstPlay||elapsed>=12))elapsed=0
 firstPlay=false
 setPlaying(!playing)
 cancelAnimationFrame(frame);last=performance.now();frame=requestAnimationFrame(tick)
}
seek.oninput=()=>{firstPlay=false;close();setPlaying(false);elapsed=+seek.value;signalState();render(reduced.matches?2800:performance.now())}
function choose(){
 close()
 if(gathered)fold()
 cancelAnimationFrame(frame)
 view=Number(location.hash.slice(1))
 if(![1,2,3].includes(view))view=2
 document.body.dataset.view=view
 views.forEach((s,i)=>s.hidden=i!==view-1)
 $('nav span').textContent='0'+view+' / 03'
 phase=-1;firstPlay=true;elapsed=9;setPlaying(false)
 rail.forEach(b=>b.classList.remove('quiet'))
 if(view===3){signalState();tick(performance.now())}
 document.title=['Kajo · 桌面演示','Kajo · macOS 原生多 Agent 侧栏','Kajo · 多 Agent 动态'][view-1]
}
function move(step){location.hash=(view+step+2)%3+1}
all('nav button').forEach((button,i)=>button.onclick=()=>move(i?1:-1))
window.addEventListener('keydown',e=>{
 if($('dialog').open||e.altKey||e.metaKey||e.ctrlKey)return
 if(e.key==='Escape')close()
 if(e.target===seek)return
 if(e.key==='ArrowLeft'||e.key==='ArrowRight')move(e.key==='ArrowRight'?1:-1)
 if(['1','2','3'].includes(e.key))location.hash=e.key
})
window.addEventListener('hashchange',choose)
new ResizeObserver(()=>{if(view===3){measure();render(2800)}}).observe($('main'))
choose()
