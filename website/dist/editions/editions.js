const $ = selector => document.querySelector(selector)
const svg = name => '<svg aria-hidden="true"><use href="#'+name+'"/></svg>'
const tasks = [
  ['codex','Codex','待确认','合并登录改动','两个分支修改了同一行。保留本机版本，还是采用远端更改？'],
  ['antigravity','Antigravity','已完成','检查深色模式','已调整两个按钮的文字对比度，并更新了 12 张预览图。'],
  ['trae','TRAE','运行中','运行回归测试','已通过 18 / 32 项。正在检查离线同步。']
]
const names = ['冰晶','墨印','极光','瑞士平面','实体仪表','像素夜城']
const ids = ['crystal','ink','polar','swiss','device','arcade']
const pad = i => String(i+1).padStart(2,'0')
const logo = t => '<img src="../marks/'+t[0]+'.png" alt="">'
const signals = () => '<div class="signals">'+tasks.map((t,i)=>'<button data-task="'+i+'">'+logo(t)+'<strong>'+t[1]+'</strong><small><i></i>'+t[2]+'</small></button>').join('')+'</div>'
const skyLabel = '<div class="title">'+svg('mac')+' macOS 原生多 Agent 侧栏</div>'
const rail = () => '<div class="rail">'+['待确认','已完成','运行中','全部任务'].map((label,i)=>
 '<button aria-label="'+label+'" data-task="'+i+'">'+['<i></i>','<i></i>'.repeat(3),'<i></i>'.repeat(12),svg('clock')][i]+'</button>').join('')+'</div>'
const art = (viewBox,content,cls='type')=>'<svg class="'+cls+'" aria-hidden="true" viewBox="'+viewBox+'">'+content+'</svg>'

function crystal(){
  return '<div class="ice"></div>'+skyLabel+rail()+signals()+
    '<button data-task="3" class="tag">让 Agent 忙碌，让桌面安静。<span>查看模拟任务 ↗</span></button>'
}

function ink(){
  let curves=''
  for(let i=0;i<42;i++){
    const a=i*5
    curves+='<path d="M-140 '+(588+a)+' Q270 '+(310+a*2.2)+' 678 '+(716+a*.65)+' T1660 '+(338+a*2.3)+'"/>'
  }
  const glyphs = `
  <g fill="currentColor" fill-rule="evenodd">
    <path d="M6 30Q102 39 181 25L179 33Q137 38 129 65L55 308Q50 326 97 323L95 331H-56L-54 324Q-17 323 -8 291L59 64Q66 38 5 39Z"/>
    <path d="M64 201L300 51Q326 34 273 36L278 27L391 24L388 32Q346 37 312 57L158 153C189 178 195 223 215 283Q237 353 312 300L315 307C238 394 178 338 161 281L127 173L64 212Z"/>
    <path d="M462 138L525 104L461 293Q451 330 510 274L514 279C448 361 393 352 414 289L428 250Q350 373 296 325C247 274 338 103 438 110Q457 111 462 138ZM444 121C391 111 313 297 344 312C366 329 430 242 450 179Q464 132 444 121Z"/>
    <path d="M555 134Q623 124 660 104L577 349C552 426 496 449 446 437C400 425 428 378 454 399C467 410 444 428 467 431C500 435 511 387 533 325L588 157Q593 137 553 142Z"/>
    <path d="M829 107C965 107 868 345 735 340C602 337 690 111 829 107ZM835 116C782 110 679 326 730 331C785 336 884 122 835 116Z"/>
  </g>`
  return art('0 0 1440 900',curves,'contours')+
    '<div class="ink-heading">屏幕一隅，进展尽收。</div>'+
    '<div class="vertical">让桌面安静</div><div class="seal">K<br>J</div>'+
    art('-60 0 1000 450',glyphs)+
    '<button data-task="0" class="sun" aria-label="查看待确认任务"></button>'+
    '<div class="ink-sub">macOS 原生多 Agent 侧栏</div>'+signals()
}

function polar(){
  const paths='<path d="M0 29V325M0 212 212 30M82 143 228 325M496 110V325M597 110V318Q597 405 499 405"/>'+
    '<circle cx="389" cy="218" r="107"/><circle cx="805" cy="218" r="109"/>'
  return art('-28 0 970 445',paths)+
    '<div class="polar-title">macOS 原生多 Agent 侧栏</div>'+
    '<button data-task="0" aria-label="等待确认" class="north"></button>'+
    '<button data-task="3" class="night-copy">三个 Agent，一个在等你。<span>查看全部任务 ↗</span></button>'+signals()
}

function swiss(){
  const letters = '<path d="M8 0H112V139L225 0H353L208 166L362 360H228L138 239L112 270V360H8Z"/>'+
   '<path fill-rule="evenodd" d="M365 360 483 0H626L746 360H630L616 306H489L471 360ZM508 225H594L551 78Z"/>'+
   '<path d="M198 382H315V569C315 682 261 744 149 744C47 744 0 690 0 578H110Q109 650 154 650Q198 650 198 579Z"/>'+
   '<circle cx="542" cy="563" r="181"/><circle cx="542" cy="563" r="78" fill="#ff482c"/>'
  return '<div class="bill">'+art('0 0 748 746',letters)+
    '<button class="pin" aria-label="查看 3 个模拟任务" data-task="3">↗</button></div>'+
    '<div class="column"><div class="rule">Kajo <span>macOS　/　原生侧栏</span></div>'+
    '<button class="swiss-head" data-task="3">三项任务。<br>一眼看清。</button>'+signals()+
    '<div class="strip"><div class="barcode"></div><span>MULTI–AGENT<br>STATUS BAR</span></div></div>'
}

const pixels={
 K:['1100011','1100110','1101100','1111000','1111000','1101100','1100110','1100011','1100011'],
 a:['0000000','0000000','0111110','0000011','0111111','1100011','1100011','1100111','0111011'],
 j:['0011','0000','0011','0011','0011','0011','0011','0011','0011','0011','1110'],
 o:['0000000','0000000','0111110','1100011','1100011','1100011','1100011','1100011','0111110']
}
function bitmap(){
  let offset=0,tiles=''
  for(const letter of 'Kajo'){
    pixels[letter].forEach((row,y)=>[...row].forEach((p,x)=>{
      if(p==='1')tiles+='<path d="M'+(offset+x)+' '+y+'h1v1h-1z"/>'
    }))
    offset+=pixels[letter][0].length+1
  }
  return art('-1 -1 30 13','<defs><g id="bitmap">'+tiles+'</g></defs><use href="#bitmap" class="solid"/>','bitmap')
}
function device(){
  return '<div class="chassis">'+
    '<i class="bolt"></i><i class="bolt"></i><i class="bolt"></i><i class="bolt"></i>'+
    '<div class="maker"><span>KAJO</span> <small>Multi-Agent Monitor</small></div><div class="vents"></div>'+
    '<button class="panel" data-task="3">'+bitmap()+'<span>03　SESSIONS　 /　 01　WAITING</span></button>'+
    '<div class="socket">'+rail()+'</div>'+signals()+
    '<div class="stamp">macOS　原生侧栏<span>●　SIMULATION</span></div></div>'
}
function arcade(){
  const bodies=[
   ['000110000','011111100','111111110','110110110','110110110','011111100','011001100'],
   ['010000010','001111100','011111110','110111011','111111111','101111101','001000100'],
   ['001111100','011111110','111111111','100111001','111111111','011111110','110010011']
  ]
  return '<div class="pixel-label">KAJO　/　MAC OS</div><button class="pixel-title" aria-label="全部模拟任务" data-task="3">'+bitmap()+'</button>'+
   '<div class="pixel-copy">你的 Agent 小队正在工作</div><div class="bots">'+
    tasks.map((t,i)=>{
     let shape=''
     bodies[i].forEach((row,y)=>[...row].forEach((p,x)=>{if(p==='1')shape+='<rect x="'+x+'" y="'+y+'" width="1" height="1"/>'}))
     return '<button data-task="'+i+'"><span>'+t[1]+' · '+t[2]+'</span>'+art('0 0 9 7',shape,'bot')+'<i></i></button>'
    }).join('')+'</div>'
}

const gallery=$('#gallery'),reader=$('#reader'),stage=$('#stage')
let index=0
function fit(){
 const w=innerWidth, h=$('main').clientHeight
 const portrait=w/h<.99
 document.body.classList.toggle('portrait',portrait)
 const zoom=portrait?[1.4,1.33,1.45,1,1.18,1.36][index]:1
 const s=portrait?Math.min(w/1440*zoom,h/[1150,1050,1150,1980,1390,1220][index]):Math.min(w/1440,h/900)
 document.body.style.setProperty('--scale',s)
}
function render(){
 index=Math.max(0,ids.indexOf(location.hash.slice(1)))
 document.body.dataset.art=ids[index]
 document.title='Kajo · '+names[index]
 stage.innerHTML=[crystal,ink,polar,swiss,device,arcade][index]()
 $('#current span').textContent=pad(index)+'　'+names[index]
 $('#mobile').innerHTML='<p>macOS 原生多 Agent 侧栏</p>'+signals()+'<button data-task="3">查看 3 项模拟任务 ↗</button>'
 document.querySelectorAll('#choices a').forEach((a,i)=>a.setAttribute('aria-current',index===i?'page':'false'))
 fit()
}
function inspect(i){
 $('#items').innerHTML=tasks.map((t,k)=>i!==3&&k!==i?'':'<article data-task="'+k+'"><div>'+logo(t)+t[1]+'<small><i></i>'+t[2]+'</small></div><h3>'+t[3]+'</h3><p>'+t[4]+'</p></article>').join('')
 reader.showModal()
}
$('main').onclick=e=>{
 const button=e.target.closest('button[data-task]')
 if(button)inspect(Number(button.dataset.task))
}
function move(n){location.hash=ids[(index+n+ids.length)%ids.length]}
$('#next').onclick=()=>move(1)
$('#back').onclick=()=>move(-1)
$('#current').onclick=()=>gallery.showModal()
$('#choices').innerHTML=names.map((name,i)=>'<a href="#'+ids[i]+'"><i style="background:var(--swatch'+i+')"></i>'+pad(i)+'　'+name+'</a>').join('')
$('#choices').onclick=()=>gallery.close()
for(const d of [gallery,reader])d.onclick=e=>{
 const r=d.getBoundingClientRect()
 if(e.target===d&&(e.clientX<r.left||e.clientX>r.right||e.clientY<r.top||e.clientY>r.bottom))d.close()
}
onkeydown=e=>{
 if(e.altKey||e.metaKey||e.ctrlKey||$('dialog[open]'))return
 if(e.key==='ArrowRight'||e.key==='ArrowLeft')move(e.key==='ArrowRight'?1:-1)
 if(/^[1-6]$/.test(e.key))location.hash=ids[Number(e.key)-1]
 if(e.key==='0')location.href='../poster/index.html#2'
}
onhashchange=render
onresize=fit
render()
