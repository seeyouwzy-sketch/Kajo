const $=s=>document.querySelector(s), all=s=>[...document.querySelectorAll(s)]
const svg=id=>'<svg aria-hidden="true"><use href="#'+id+'"/></svg>'
const mark=i=>'<img alt="'+['Codex','Antigravity','TRAE'][i]+'" src="../marks/'+['codex','antigravity','trae'][i]+'.png">'
const reduced=matchMedia('(prefers-reduced-motion: reduce)')
const names=['工作桌面','边缘特写','光轨图解','窗口收拢']
const ids=['desk','edge','map','film']
const labels=['需要介入','待查看','运行中','最近查看']
const symbols=['bell','pending','running','clock']
const instructions=['点卡片模拟查看，等待你做决定','右推蓝卡签收，滚动翻看下一张','滚动查看各个 Agent 的最新进展','从时钟找回最近看过的会话']
const chapterCopy=['当你需要批准、回答或排查错误','有了结果，等你有空再看','每一颗绿点都是进行中的会话','回到刚刚看过的结果']
const widget=$('#widget'), rail=$('.rail'), deck=$('.deck'), body=document.body
// 演示数据对照 GlowRailLab 的 Study.swift 和 Preview.swift。
const samples=[
 [
 [0,'确认发布安装包','听潮','已等 9 min','等待批准发布','安装包已生成，签名和版本号校验通过。','这次更新修复了窗口恢复和同步延迟。','计划先向 10% 的用户开放，观察 24 小时。','确认后才会开始分批发布。'],
 [2,'修复同步超时','Archive/工作台','18 min 前失败','同步失败，远端未响应','本地改动已保留，最后一批文件尚未上传。','连续重试 3 次，均在 30 秒后超时。','已暂停同步，避免重复写入。','请检查网络后从断点继续。'],
 [1,'打包签名检查失败','工作台','25 min 前失败','签名校验未通过','构建已完成，打包时找不到匹配的签名证书。','安装包尚未发布，请核对签名配置。']
 ],[
 [1,'整理本周发布清单','听潮','1 min 前','列出 8 项改动，仍有 2 项待确认。','更新说明、下载链接和版本号已核对。','灰度范围和回滚时间还没定。','上次发布先向 10% 的用户开放，观察了 24 小时。','这次沿用了同一份回滚清单。'],
 [0,'检查回滚脚本','PocketX','8 min 前','发现 1 处路径缺失，已补上校验。','模拟回滚通过，缺少目录时会提前退出。','错误日志会记录缺失的路径。','已验证正常回滚、空目录和权限不足三种情况。','三个场景均未覆盖原始文件。'],
 [2,'核对预算差异','听潮','15 min 前','差额来自 2 笔重复支出，已标出。','去重后总额与上月报表一致。','原始表格已保留，差异单独列在末页。']
 ],[
 [2,'回归测试多端同步','听潮','已运行 8 min','正在模拟断网重连','25 项用例已跑完 18 项，暂未出现丢失。','正在模拟网络中断，检查重连后的消息顺序。'],
 [0,'修复编辑器保存冲突','PocketX','已运行 5 min','正在比对两个版本','两个窗口同时写入时出现了版本冲突。','已在本地保留两份副本，原文件没有被覆盖。','8 项写入测试已通过 6 项，剩下两项涉及断网恢复。','正在比对重连前后的编辑内容。'],
 [1,'检查窗口缩放','工作台','已运行 3 min','正在验证显示器边界','已完成 100% 和 125% 两组检查。','正在验证 150% 缩放时菜单栏的边界。'],
 [0,'恢复上月布局','工作台','已运行 4 min','正在比对显示器尺寸','已定位 3 个工作区，2 个窗口还需要重新定位。'],
 [1,'提炼访谈问题','听潮','已运行 6 min','已提取 34 个问题','合并重复项，并标注每项的访谈来源。'],
 [2,'更新快捷键列表','PocketX','已运行 7 min','发现 4 个新键位','正在逐个检查它们和系统快捷键是否冲突。'],
 [1,'生成封面素材','听潮','已运行 8 min','正在导出第 3 张深色封面','剩余两种尺寸，导出后检查缩略图清晰度。'],
 [2,'测试断网重连','工作台','已运行 9 min','两次网络切换已完成','消息队列保持一致，正在检查长时间离线的恢复行为。'],
 [0,'验证首屏加载速度','PocketX','已运行 10 min','正在采集冷启动数据','已完成 6 次冷启动，中位数为 820 毫秒。'],
 [1,'对比三版定价方案','工作台','已运行 12 min','正在计算年付成本','已换算月付和年付成本，正在核对团队席位。'],
 [2,'排查重复通知','听潮','已运行 15 min','正在复查投递记录','正在追查 2 个重复出现的事件编号。'],
 [0,'优化音频波形','听潮','已运行 18 min','正在处理音频','已处理前 8 分钟，正在检查非静音片段。']
 ],[
 [2,'检查上周迭代记录','听潮','2 min 前查看','上周合并 12 项改动，2 项延至本周。','窗口恢复和离线同步两项仍需复查。','切换外接屏后，窗口偶尔停留在旧屏幕的位置。','断网后连续编辑，重连时可能收到两条相同的消息。','两项都已附上复现步骤。'],
 [1,'整理交互评审纪要','工作台','7 min 前查看','评审确认了 3 项交互调整。','待查看和运行中的会话分区展示。','悬停只预览，右推待查看卡片才会标记已读。'],
 [0,'修复菜单栏定位','听潮','13 min 前查看','修复了切换显示器后菜单偏移的问题。','内置屏和外接屏分别验证了 3 种分辨率。']
 ]
]
let groups,positions,lane,page,open,pinned,hoverTimer,noticeTimer,wheelTime=0,drag,flight,step,ticker
const notify=text=>{
 clearTimeout(noticeTimer)
 $('#notice').textContent=text
 $('#notice').classList.add('on')
 noticeTimer=setTimeout(()=>$('#notice').classList.remove('on'),2200)
}
function reset(){
 groups=samples.map(group=>group.slice())
 positions=[0,0,0,0]
}
const bandTitle=g=>svg(symbols[g])+labels[g]+'<b>'+groups[g].length+'</b>'
function indicators(){
 // SignalRail.swift 中的蓝杠间距、绿点分布和分隔线。
 const blue=groups[1].length,green=groups[2].length
 const dotY=Math.max(36,(green-1)*5.3)
 const dots=groups[2].map((_,i)=>'<i style="left:'+([22,33,27,36,24,31][i%6]-9)+'px;top:'+(17+i*dotY/(green-1))+'px"></i>').join('')
 $('.green').style.height=34+dotY+'px'
 $('.green').innerHTML=dots
 $('.blue').hidden=!blue
 $('.blue').style.height=34+11*(blue-1)+'px'
 $('.blue').innerHTML='<i></i>'.repeat(blue)
 $('.cap').disabled=!groups[0].length
 for(const b of all('.rail button'))b.setAttribute('aria-expanded',open&&+b.dataset.lane===lane)
 if(open&&(lane===1||lane===2))$('.rail button:nth-child('+(lane+1)+')').children[positions[lane]]?.classList.add('hot')
}
function update(){
 widget.classList.toggle('closed',!open)
 widget.dataset.group=lane
 body.dataset.open=open
 $('.notes').inert=page===0&&open&&body.classList.contains('narrow')
 $('#fold').setAttribute('aria-expanded',open)
 indicators()
 if(page===2&&!open)drawMap()
 if(page===3)widget.inert=step===0
 all('.caption').forEach(c=>c.innerHTML=svg('panel')+(page===2&&!open ? '点任意一个状态，展开对应的会话' : open ? instructions[lane]:'将指针移到右侧光轨，或轻点一下'))
 all('#chapters button').forEach((b,i)=>{
  b.setAttribute('aria-pressed',i===lane&&open)
  b.disabled=!groups[i].length
  b.querySelector('b').textContent=groups[i].length
 })
 if(!open)return
 const rows=groups[lane]
 $('#label').innerHTML=bandTitle(lane)
 $('#label').title='回到第一张'
 $('#other').hidden=!(lane===1||lane===2)||!groups[3-lane].length
 $('#other').innerHTML=bandTitle(3-lane)+svg('right')
 $('.meter').hidden=!$('#other').hidden
 $('#cards').innerHTML=rows.map((r,i)=>
  '<div class="card glass '+(lane===0&&r[3].includes('失败')?'failed':'')+'" data-i="'+i+'">'+
  '<button class="text" aria-label="'+r[1]+'">'+
  '<strong>'+mark(r[0])+r[1]+'<small>'+r[2]+'</small></strong>'+
  r.slice(4).map(line=>'<span>'+line+'</span>').join('')+'<time>'+r[3]+'</time></button>'+
  (lane===0?'<button class="resolve">模拟处理</button>':'')+'</div>'
 ).join('')
 pose()
}
// DeckPose 的停靠位置与尺寸。翻动时保留相同 DOM 节点，让玻璃与字同步过渡。
function pose(){
 const idx=positions[lane],n=groups[lane].length
 const anchor=n===1?280:idx===0?(n===2?195:174):idx===n-1?298:262
 all('.card').forEach((el,i)=>{
  const d=i-idx,s=d===-1?.759:d===0?1:d===1?.881:.774
  const h=d===0?171:119,visible=d>=-1&&d<=2&&(idx===0||d<2)
  const cy=anchor+[-124,0,131,222][Math.max(0,Math.min(3,d+1))]
  const x=238+(d<0?24:0)-225*s
  el.style.setProperty('--place','translate('+x+'px,'+(cy-s*h/2)+'px) scale('+s+')')
  el.style.height=h+'px'
  el.style.zIndex=10-Math.abs(d)
  el.classList.toggle('focus',d===0)
  el.inert=!visible
  el.style.opacity=visible?1:0
 })
 $('.meter i').style.width=100/n+'%'
 $('.meter i').style.transform='translateX('+idx*100+'%)'
 indicators()
}
function show(g,pin=true){
 clearTimeout(hoverTimer)
 if(flight||!groups[g].length||drag)return
 open=true;pinned=pin
 if(g!==lane||widget.classList.contains('closed')){lane=g;update()}
}
function closeDeck(){
 clearTimeout(hoverTimer)
 if(flight||drag)return
 open=pinned=false
 update()
}
function turn(delta,wrap=false){
 if(!open||flight)return
 const n=groups[lane].length,x=positions[lane]+delta
 positions[lane]=wrap?(x+n)%n:Math.max(0,Math.min(n-1,x))
 pose()
}
function sign(i,resolve=false){
 if(flight)return
 pause()
 const row=groups[lane][i]
 if(lane!==1&&!resolve){notify('模拟查看 · '+row[1]);return}
 const el=all('.card')[i]
 el.classList.add('leaving')
 flight=setTimeout(()=>{
  groups[lane].splice(i,1)
  const copy=row.slice();copy[3]='刚刚查看'
  if(resolve)copy[4]='已模拟处理'
  groups[3].unshift(copy);positions[3]=0
  positions[lane]=Math.min(i,Math.max(0,groups[lane].length-1))
  if(!groups[lane].length)lane=lane===1?2:groups[1].length?1:3
  flight=null;update()
  notify((resolve?'已模拟处理':'已签收')+' · '+row[1])
 },reduced.matches?0:290)
}
function hover(btn,getGroup,delay){
 btn.onpointerenter=e=>{
  if(e.pointerType!=='mouse'||drag||btn.disabled||page===2&&!open)return
  clearTimeout(hoverTimer)
  const g=getGroup()
  hoverTimer=setTimeout(()=>{
   if(!drag&&(!open||g!==lane)){
    pause();show(g,pinned)
    btn.previewed=true
   }
  },delay)
 }
 btn.onpointerleave=()=>{clearTimeout(hoverTimer);btn.previewed=false}
}
all('.rail button').forEach((btn,i)=>{
 hover(btn,()=>i,i===0?100:160)
 btn.onclick=()=>{pause();if(open&&pinned&&lane===i&&!btn.previewed)closeDeck();else show(i);btn.previewed=false}
})
widget.onpointerleave=()=>{
 if(open&&!pinned&&!drag)hoverTimer=setTimeout(closeDeck,380)
}
widget.onpointerenter=()=>clearTimeout(hoverTimer)
hover($('#other'),()=>3-lane,145)
$('#other').onclick=()=>show(3-lane)
$('#label').onclick=()=>turn(-positions[lane])
deck.onwheel=e=>{
 e.preventDefault();pause()
 if(Math.abs(e.deltaY)<2||Date.now()-wheelTime<330)return
 wheelTime=Date.now();turn(Math.sign(e.deltaY))
}
const cards=$('#cards')
cards.onpointerdown=e=>{
 if(flight||e.button!==0||!e.isPrimary||e.target.closest('.resolve'))return
 const card=e.target.closest('.card')
 if(!card)return
 pause()
 const scale=widget.getBoundingClientRect().width/widget.offsetWidth
 drag={card,scale,x:e.clientX,y:e.clientY}
 card.setPointerCapture(e.pointerId)
}
cards.onpointermove=e=>{
 if(!drag)return
 const dx=(e.clientX-drag.x)/drag.scale,dy=(e.clientY-drag.y)/drag.scale
 if(!drag.axis&&Math.hypot(dx,dy)>6)drag.axis=Math.abs(dx)>Math.abs(dy)?'x':'y'
 if(drag.axis==='x'){
  const f=Math.max(0,Math.min(1,dx/310)),el=drag.card
  el.style.transition='none';el.style.transform='translate('+f*130+'px,0) var(--place) scale('+(1-.39*f)+')'
 }
}
function release(e){
 if(!drag)return
 const {card,scale,x,y,axis}=drag,i=+card.dataset.i
 drag=null;card.style.transition='';card.style.transform=''
 if(e.type==='pointercancel')return
 if(axis==='y')turn(e.clientY<y?1:-1)
 else if(axis==='x'){
  if((e.clientX-x)/scale>=82){if(lane===1)sign(i);else turn(i-positions[lane]+1,true)}
 }else sign(i)
}
cards.onpointerup=cards.onpointercancel=release
cards.onclick=e=>{
 const btn=e.target.closest('button')
 if(btn&&(btn.classList.contains('resolve')||!e.detail))sign(+btn.closest('.card').dataset.i,btn.classList.contains('resolve'))
}
// 每个场景只挂载一份侧栏，切换时清空模拟操作。
const notes=[
 ['周五发布计划','10:24','本周发布前，还剩最后两件事。',['核对版本号和下载链接','更新发布说明','确认第一批开放范围','确定回滚时间'],2,'先向 10% 的用户开放，观察 24 小时。'],
 ['下个版本','09:18','把那些每天要重复几次的操作变得更简单。',['检查窗口缩放','测试断网重连','整理访谈问题'],1,'重点看看切换显示器后的体验。'],
 ['设计走查','08:47','让桌面留给手上的工作。',['降低玻璃背景饱和度','校对浅色模式对比度','检查减少动态效果'],1,'高亮只留给真正需要注意的内容。']
]
function note(idx){
 const [name,time,intro,tasks,n,memo]=notes[idx]
 all('#list button').forEach((b,i)=>b.classList.toggle('selected',i===idx))
 $('#paper').innerHTML='<small>星期五　'+time+'</small><h2>'+name+'</h2><p>'+intro+'</p>'+
 tasks.map((t,i)=>'<label><input type="checkbox" '+(i<n?'checked':'')+'><i>'+svg('check')+'</i>'+t+'</label>').join('')+
 '<blockquote>'+memo+'</blockquote>'
}
$('#list').innerHTML=notes.map((n,i)=>'<button data-note="'+i+'"><strong>'+n[0]+'</strong><span>'+n[1]+'　'+n[2]+'</span></button>').join('')
all('#list button').forEach((b,i)=>b.onclick=()=>note(i))
$('#chapters').innerHTML=labels.map((l,i)=>'<button data-lane="'+i+'">'+svg(symbols[i])+'<span>'+l+'<small>'+chapterCopy[i]+'</small></span><b></b></button>').join('')
function drawMap(){
 $('#anatomy').innerHTML=labels.map((l,i)=>{
  const row=groups[i][0]
  return '<button data-lane="'+i+'" '+(row?'':'disabled')+'><i class="leader"></i><span class="key">'+svg(symbols[i])+l+'</span>'+
   '<span class="snippet">'+(row?mark(row[0])+'<strong>'+row[1]+'</strong><small>'+row[3]+'</small><em>'+row[4]+'</em>':'<em>暂无会话</em>')+'</span></button>'
 }).join('')
}
$('#anatomy').onclick=e=>{
 const b=e.target.closest('button')
 if(b){positions[+b.dataset.lane]=0;show(+b.dataset.lane)}
}
all('#chapters button').forEach(b=>b.onclick=()=>show(+b.dataset.lane))
$('#foldMap').onclick=closeDeck
$('#apps').innerHTML=['Codex','Antigravity','TRAE'].map((app,i)=>{
 const row=samples[i][0]
 return '<button class="window" data-lane="'+i+'"><span class="lights"><i></i><i></i><i></i></span><b>'+mark(row[0])+app+'</b><strong>'+row[1]+'</strong><span>'+row[5]+'</span><em>'+svg(symbols[i])+labels[i]+'</em></button>'
}).join('')
const steps=['三个窗口','收进光轨','等你确认','翻看结果']
function pause(){
 clearInterval(ticker);ticker=null
 $('#playback').innerHTML=svg('play')
 $('#playback').setAttribute('aria-label','播放演示')
}
function jump(k){
 clearTimeout(flight);flight=null;drag=null
 reset()
 step=k
 $('#scene-film').dataset.step=k
 all('#timeline button').forEach((b,i)=>b.setAttribute('aria-pressed',i===k))
 $('#apps').inert=k!==0
 widget.inert=k===0
 if(k<2)closeDeck()
 else {lane=k===2?0:1;open=pinned=true;update()}
}
$('#timeline').innerHTML=steps.map((step,i)=>'<button><b>0'+(i+1)+'</b>'+step+'</button>').join('')
all('#timeline button').forEach((b,i)=>b.onclick=()=>{pause();jump(i)})
all('.window').forEach((b,i)=>b.onclick=()=>{pause();jump(i===0?2:3);show(i)})
$('#playback').onclick=()=>{
 if(ticker){pause();return}
 jump(0)
 $('#playback').innerHTML=svg('pause');$('#playback').setAttribute('aria-label','暂停演示')
 ticker=setInterval(()=>{jump(step+1);if(step===3)pause()},2300)
}
$('#menu').onclick=()=>dialog(false)
$('#helpButton').onclick=()=>dialog(true)
function dialog(help){
 pause()
 $('#pages').hidden=help
 $('#help').hidden=!help
 $('#guide').showModal()
}
$('#pages').innerHTML=names.map((name,i)=>'<a href="#'+ids[i]+'">0'+(i+1)+'　'+name+'</a>').join('')
$('#pages').onclick=()=>$('#guide').close()
$('#guide').onclick=e=>{
 const d=$('#guide'),r=d.getBoundingClientRect()
 if(e.target===d&&(e.clientX<r.left||e.clientX>r.right||e.clientY<r.top||e.clientY>r.bottom))d.close()
}
function fit(){
 const w=innerWidth,h=$('main').clientHeight
 const mobile=w/h<.94||w<705
 body.classList.toggle('narrow',mobile)
 $('.notes').inert=page===0&&open&&mobile
 const s=mobile?Math.min(w/560,(h-70)/805):Math.min(w/1400,(h-62)/810)
 body.style.setProperty('--s',s)
 body.style.setProperty('--vw',w/s+'px')
 body.style.setProperty('--vh',h/s+'px')
}
function render(){
 pause();clearTimeout(flight);clearTimeout(hoverTimer);flight=null;drag=null
 $('#notice').classList.remove('on')
 page=Math.max(0,ids.indexOf(location.hash.slice(1)))
 body.dataset.page=ids[page]
 document.title='Kajo · '+names[page]
 $('#menu').innerHTML='<small>0'+(page+1)+' / 04</small>'+names[page]
 all('#pages a').forEach((a,i)=>a.setAttribute('aria-current',i===page?'page':'false'))
 all('section').forEach((s,i)=>s.hidden=i!==page)
 reset();note(0)
 lane=[1,0,1,0][page]
 open=pinned=page!==2
 widget.inert=false
 $('#scene-'+ids[page]+' .mount').append(widget)
 if(page===3)jump(0)
 fit();update()
}
function move(d){location.hash=ids[(page+d+4)%4]}
$('#again').onclick=()=>{render();notify('演示已重置')}
$('#prev').onclick=()=>move(-1)
$('#next').onclick=()=>move(1)
$('#fold').onclick=()=>{
 pause()
 if(page===3&&step===0){jump(2);return}
 if(open)closeDeck();else show(lane)
}
window.onkeydown=e=>{
 if(e.metaKey||e.ctrlKey||e.altKey||$('#guide').open)return
 if(e.key==='ArrowRight')move(1)
 if(e.key==='ArrowLeft')move(-1)
 if(e.key==='ArrowDown'||e.key==='ArrowUp'){e.preventDefault();pause();turn(e.key==='ArrowDown'?1:-1)}
 if(e.key==='Escape'){pause();closeDeck()}
 if(/^[1-4]$/.test(e.key))location.hash=ids[Number(e.key)-1]
}
window.onhashchange=render
window.onresize=fit
render()
