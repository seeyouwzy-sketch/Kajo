const $ = selector => document.querySelector(selector)
const $$ = selector => [...document.querySelectorAll(selector)]
const icon = name => '<svg aria-hidden="true"><use href="#' + name + '"/></svg>'
const tasks = [
  {app:'Codex', mark:'codex', toy:1, title:'合并登录改动', file:'AuthView.swift',
   working:'正在比对登录页改动', result:'两个分支修改了同一行，等待你确认。', code:'2 files  ·  +42  −8'},
  {app:'Antigravity', mark:'antigravity', toy:0, title:'检查深色模式', file:'Theme.swift',
   working:'正在校对界面配色', result:'修复了 2 处对比度问题，截图已更新。', code:'12 / 12 checks passed'},
  {app:'TRAE', mark:'trae', toy:2, title:'运行回归测试', file:'AppTests',
   working:'登录流程已通过，正在检查离线同步。', code:'18 / 32 tests'}
]
const finalStates = ['wait','done','run']
const statusNames = {wait:'等待确认',done:'已完成',run:'运行中',all:'全部任务'}
const position = {
  a: [[390,8],[134,170],[400,316]],
  b: [[220,99],[220,245],[220,391]],
  c: [[66,67],[119,244],[66,421]],
  mix: [[82,82],[154,245],[82,408]]
}
const ports = {wait:184,done:239,run:334}
const colors = {wait:'#ff943e',done:'#5989ff',run:'#0fce9a'}
const mark = t => '<img class="mark" alt="" src="../marks/'+ t.mark +'.png">'
const stateText = (t,s) => s==='run' ? t.working : t.result
const buttons = $$('#rail button')
const detail = $('#detail')
let scene, states, selection, hover, exitTimer, playing = false, timers = []
const caption = $('#caption')
const baseline = '交互预览 · 使用模拟数据'

function taskContent(t,i) {
  const s = states[i]
  const label = '<span class="status">'+statusNames[s]+'</span>'
  const identity = '<span class="app">'+mark(t)+t.app+'</span>'
  if (scene==='a') {
    return '<span class="disc"></span><img class="toy" alt="" src="mini-'+t.toy+'.png">'+
      '<span class="badge">'+identity+label+'<span class="toy-task">'+t.title+'</span></span>'
  }
  if (scene==='b') {
    return '<span class="row">'+identity+label+'</span><strong>'+t.title+'</strong><span class="explain">'+stateText(t,s)+'</span>'
  }
  if (scene==='c') {
    return '<span class="orb">'+mark(t)+'</span><span class="data"><strong>'+t.app+'</strong><span>'+t.title+'</span>'+label+'</span>'
  }
  const code = s==='run' && i!==2 ? t.file : t.code
  return '<span class="bar"><i></i>'+identity+label+'</span><strong>'+t.title+'</strong>'+
    '<span class="code">'+(s==='done' ? icon('check') : '<b>›</b>')+code+'</span>'
}

function drawSignals() {
  $('#lines').replaceChildren()
  if (scene==='b' || selection!==null) return
  const endpoints = {a:[108,192],mix:[312,72],c:[250,58]}
  const [dx,dy] = endpoints[scene]
  const paths = position[scene].map(([left,top], i) => {
    const state = states[i]
    const x = left+dx, y = top+dy
    const end = ports[state]+(state==='run' ? (i-2)*14 : 0)
    const dist = (656-x)
    const d = 'M'+x+' '+y+' C'+(x+dist*.45)+' '+y+' '+(656-dist*.47)+' '+end+' 656 '+end
    const color = colors[state]
    let filaments = ''
    if (scene==='c') {
      for (let k=-4;k<=4;k++) {
        const curve = 'M'+(x-18)+' '+y+' C'+(x+85)+' '+(y+k*18)+' 512 '+(end-k*19)+' 656 '+end
        filaments += '<path d="'+curve+'" opacity=".23" stroke-width=".85"/>'
      }
    }
    return '<g stroke="'+color+'" fill="none">'+filaments+
      '<path class="bloom" d="'+d+'"/><path class="route" d="'+d+'"/>'+
      '<path class="signal" style="animation-delay:-'+(i*.82)+'s" pathLength="100" d="'+d+'"/>'+
      '<circle cx="'+x+'" cy="'+y+'" r="4" fill="white" stroke-width="2"/></g>'
  })
  $('#lines').innerHTML=paths.join('')
}

function paint() {
  const agents=$('#agents')
  if (agents.dataset.scene!==scene) {
    agents.replaceChildren()
    agents.dataset.scene=scene
  }
  tasks.forEach((t,i) => {
    const btn = agents.children[i] || document.createElement('button')
    if(btn.dataset.state===states[i])return
    btn.className='agent'
    btn.dataset.state=states[i]
    btn.style.left=position[scene][i][0]+'px'
    btn.style.top=position[scene][i][1]+'px'
    btn.innerHTML=taskContent(t,i)
    btn.onclick=()=>{stop();openPanel(i,false)}
    if (!btn.isConnected) agents.append(btn)
  })
  buttons.forEach(button => {
    const filter=button.dataset.filter
    const count=states.filter(s=>s===filter).length
    button.classList.toggle('idle',filter!=='all' && !count)
    button.setAttribute('aria-label',statusNames[filter]+'，'+(filter==='all'?3:count)+' 项')
  })
  drawSignals()
}

function openPanel(filter,fromHover) {
  clearTimeout(exitTimer)
  selection=filter
  hover=fromHover
  const match = i => filter==='all'||filter===i||filter===states[i]
  const rows = tasks.map((t,i)=>!match(i)?'':'<article data-state="'+states[i]+'"><div class="row">'+
    '<span class="app">'+mark(t)+t.app+'</span><span class="status">'+statusNames[states[i]]+
    '</span></div><strong>'+t.title+'</strong><p>'+stateText(t,states[i])+'</p></article>')
  $('#items').innerHTML=rows.join('')||'<article>暂时没有对应任务</article>'
  $('.detail-top b').textContent=statusNames[filter]||'任务详情'
  $('#inspect').innerHTML='收起侧栏 '+icon('close')
  $('#world').classList.add('expanded')
  detail.hidden=false
  if ($('#agents').contains(document.activeElement)) $('#collapse').focus({preventScroll:true})
  $('#agents').inert=true
  buttons.forEach(b=>b.setAttribute('aria-pressed',String(filter===b.dataset.filter)))
  drawSignals()
}
function closePanel(){
  clearTimeout(exitTimer)
  selection=null
  hover=false
  detail.hidden=true
  $('#agents').inert=false
  $('#world').classList.remove('expanded')
  $('#inspect').innerHTML='展开侧栏 '+icon('return')
  buttons.forEach(b=>b.setAttribute('aria-pressed','false'))
  drawSignals()
}
function stop(){
  timers.forEach(clearTimeout)
  timers=[]
  playing=false
  caption.textContent=baseline
  $('#playback').innerHTML=icon('play')+'播放演示'
}
function reset(){
  stop()
  states=[...finalStates]
  closePanel()
  paint()
}
function play(){
  if(playing) return reset()
  closePanel()
  playing=true
  $('#playback').innerHTML=icon('stop')+'停止演示'
  function step(ms,text,next,filter){
    timers.push(setTimeout(()=>{
      caption.textContent=text
      if(next){states=next;paint()}
      if(filter)openPanel(filter,false)
    },ms))
  }
  step(0,'三项任务同时开始，绿点亮起。',['run','run','run'])
  step(2650,'Antigravity 已完成，蓝线亮起。',['run','done','run'])
  step(5450,'Codex 等待确认，顶端亮起暖光。',[...finalStates])
  step(8250,'只展开需要你确认的任务。',null,'wait')
  timers.push(setTimeout(reset,11400))
}
$('#playback').onclick=play
$('#inspect').onclick=()=>{
  stop()
  if(selection===null)openPanel('all',false)
  else closePanel()
}
$('#collapse').onclick=()=>{stop();closePanel();buttons[3].focus({preventScroll:true})}
buttons.forEach(button=>{
  const filter=button.dataset.filter
  button.onpointerenter=e=>{
    if(e.pointerType==='mouse'&&!playing&&(hover||selection===null))openPanel(filter,true)
  }
  button.onclick=()=>{
    stop()
    if(!hover&&selection===filter)closePanel()
    else openPanel(filter,false)
  }
})
$('#edge').onpointerenter=()=>clearTimeout(exitTimer)
$('#edge').onpointerleave=()=>{if(hover)exitTimer=setTimeout(closePanel,220)}
document.addEventListener('keydown',e=>{
  if ($('dialog[open]') || e.metaKey || e.ctrlKey || e.altKey) return
  if (e.key==='Escape') reset()
  if (e.key==='ArrowRight'||e.key==='ArrowLeft') {
    const choices=$$('.switch a')
    const index=choices.findIndex(a=>a.hasAttribute('aria-current'))
    const next=choices[(index+(e.key==='ArrowRight'?1:-1)+choices.length)%choices.length]
    next.click()
    if(document.activeElement.closest('.switch')) next.focus({preventScroll:true})
  }
})
document.addEventListener('pointerdown',e=>{
  if(selection!==null&&!e.target.closest('#edge,button,a'))reset()
})
$$('[data-info]').forEach(b=>{
  b.onclick=()=>{reset();document.getElementById(b.dataset.info).showModal()}
})
function switchScene(){
  const key=location.hash.slice(1)
  scene=Object.hasOwn(position,key)?key:'mix'
  document.body.dataset.scene=scene
  $$('.switch a').forEach(a=>{
    if(a.hash==='#'+scene)a.setAttribute('aria-current','page')
    else a.removeAttribute('aria-current')
  })
  reset()
}
function resize(){
  const stage=$('#stage')
  const scale=Math.min(stage.clientWidth/740,stage.clientHeight/600)
  $('#world').style.setProperty('--scale',scale)
}
for(let i=0;i<14;i++) $('[data-filter=run]').append(document.createElement('i'))
window.addEventListener('hashchange',switchScene)
new ResizeObserver(resize).observe($('#stage'))
switchScene()
resize()
