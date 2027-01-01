const $ = selector => document.querySelector(selector)
const desktop = $('#desktop')
const demo = $('#demo')
const aside = $('aside')
const deck = $('#deck')
const lanes = [...document.querySelectorAll('[data-lane]')]
const appearance = $('#appearance')
const agents = {codex:'Codex', trae:'TRAE', antigravity:'Antigravity'}
const sessions = [
  [
    ['codex','选择同步方式','两台设备的笔记有冲突，等你确认。','等待确认','保留两份副本，或以本机的编辑为准。'],
    ['trae','检查打包签名','未找到匹配的签名证书。','打包失败','代码已编译完成，安装包尚未生成。']
  ],
  [
    ['codex','整理本周发布清单','列出 8 项改动，有 2 项需要确认。','刚刚','更新说明和下载链接已核对。灰度范围与发布时间留给你决定。'],
    ['antigravity','调整深色模式','修复了夜间主题下的文字对比度。','3 分钟前','已对照浅色和深色截图检查标题、正文和按钮。'],
    ['trae','回归测试','全部 32 项测试通过。','8 分钟前','本轮覆盖了离线启动、网络恢复与多设备同步。']
  ],
  [
    ['trae','优化首页加载','正在对比优化前后的首屏时间。','运行中','已完成 6 轮冷启动测试，计划共运行 10 轮。'],
    ['codex','适配小屏幕','正在检查窄窗口下的排版。','运行中','正在逐个检查标题折行、字号和点击区域。'],
    ['antigravity','整理组件库','正在归类重复的颜色和间距。','运行中','已扫描 14 个组件，正在比对样式。']
  ],
  [
    ['codex','校对多语言文案','检查了中英文按钮的长度。','12 分钟前','已缩短两处在小屏幕上换行的文案。'],
    ['trae','复查离线启动','断网时也能打开上次编辑的笔记。','25 分钟前','重连后会继续同步本地修改。']
  ]
]
for (let i = 0; i < 16; i++) $('.dots').append(document.createElement('i'))
let active = -1
let pinned = false
let leaveTimer
let tour

function show(index) {
  clearTimeout(leaveTimer)
  if (active === index) return
  active = index
  desktop.classList.add('showing')
  deck.hidden = false
  deck.scrollTop = 0
  lanes.forEach((button, i) => button.setAttribute('aria-pressed', i === index))
  $('#label').textContent = lanes[index].getAttribute('aria-label')
  $('#cards').replaceChildren(...sessions[index].map(([app,title,body,time,detail],i) => {
    const card = document.createElement('button')
    card.className = 'card'
    card.style.animationDelay = i * 45 + 'ms'
    card.setAttribute('aria-expanded', false)
    card.innerHTML = `<span class="card-title"><img src="marks/${app}.png" alt="">${title}</span>
      <p>${body}</p><span class="meta"><b>${agents[app]}</b>${time}</span>
      <div class="more" hidden>${detail}</div>`
    card.onclick = () => {
      stopTour()
      pinned = true
      const more = card.querySelector('.more')
      more.hidden = !more.hidden
      card.setAttribute('aria-expanded', !more.hidden)
      if (!more.hidden) more.scrollIntoView({block:'nearest'})
    }
    return card
  }))
}

function stopTour() {
  clearInterval(tour)
  tour = null
  desktop.classList.remove('playing')
  $('#demo span').textContent = '播放演示'
  $('#demo use').setAttribute('href','#play')
}

function closePanel() {
  stopTour()
  clearTimeout(leaveTimer)
  if (deck.contains(document.activeElement)) lanes[active]?.focus({preventScroll:true})
  pinned = false
  active = -1
  deck.hidden = true
  desktop.classList.remove('showing')
  lanes.forEach(button => button.setAttribute('aria-pressed', false))
}

function play() {
  if (tour) return closePanel()
  pinned = false
  const order = [2,1,0,3]
  let step = 0
  desktop.classList.add('playing')
  $('#demo span').textContent = '停止演示'
  $('#demo use').setAttribute('href','#stop')
  show(order[step])
  tour = setInterval(() => {
    if (++step === order.length) closePanel()
    else show(order[step])
  }, 3300)
}

demo.onclick = play
lanes.forEach((button,index) => {
  button.onpointerenter = event => {
    if (event.pointerType === 'mouse' && !pinned && !tour) show(index)
  }
  button.onclick = () => {
    if (pinned && active === index) return closePanel()
    stopTour()
    pinned = true
    show(index)
  }
})
aside.onpointerenter = () => clearTimeout(leaveTimer)
aside.onpointerleave = event => {
  if (!pinned && !tour && event.pointerType === 'mouse') leaveTimer = setTimeout(closePanel,250)
}
$('#hint').onclick = () => {
  pinned = true
  show(1)
  lanes[1].focus({preventScroll:true})
}
$('#closeDeck').onclick = closePanel
document.addEventListener('keydown',event => {
  if (event.key === 'Escape' && active !== -1) closePanel()
})
desktop.addEventListener('click',event => {
  if (!aside.contains(event.target) && !demo.contains(event.target) && !event.target.closest('button')) closePanel()
})
appearance.onclick = () => {
  const dark = desktop.dataset.theme === 'day'
  desktop.dataset.theme = dark ? 'night' : 'day'
  appearance.querySelector('use').setAttribute('href',dark ? '#sun' : '#moon')
  appearance.title = dark ? '切换到浅色外观' : '切换到深色外观'
  appearance.setAttribute('aria-label',appearance.title)
}
document.querySelectorAll('[data-open]').forEach(button => {
  const dialog = document.getElementById(button.dataset.open)
  button.onclick = () => {
    closePanel()
    dialog.showModal()
  }
  dialog.onclick = event => {
    if (event.target !== dialog) return
    const box = dialog.getBoundingClientRect()
    if (event.clientX < box.left || event.clientX > box.right ||
        event.clientY < box.top || event.clientY > box.bottom) dialog.close()
  }
})
