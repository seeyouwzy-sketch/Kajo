const movie = document.querySelector('#demo')
const play = document.querySelector('#play')
const chapters = [...document.querySelectorAll('.chapters button')]
const reduced = matchMedia('(prefers-reduced-motion: reduce)')

function updateScene() {
  const t = movie.currentTime
  // Pull back while the deck is folded, before both group selectors appear.
  movie.classList.toggle('grouped', t >= 5.25 && t < 17.98)
  const current = t < 17.98 && chapters.findLast(button => t >= Number(button.dataset.time))
  for (const button of chapters) {
    if (button === current) button.setAttribute('aria-current', 'true')
    else button.removeAttribute('aria-current')
  }
}

function reflectPlayback() {
  play.classList.toggle('playing', !movie.paused)
  movie.classList.toggle('playing', !movie.paused)
  play.setAttribute('aria-label', movie.paused ? '播放演示' : '暂停演示')
}

function toggle() {
  if (movie.paused) movie.play().catch(reflectPlayback)
  else movie.pause()
}

function showFallback() {
  play.hidden = true
  document.querySelector('.fallback').hidden = false
  chapters.forEach(button => { button.disabled = true })
}

play.onclick = movie.onclick = toggle
movie.addEventListener('play', reflectPlayback)
movie.addEventListener('pause', reflectPlayback)
movie.addEventListener('timeupdate', updateScene)
movie.addEventListener('seeked', updateScene)
movie.addEventListener('error', showFallback)

chapters.forEach(button => button.onclick = () => {
  movie.currentTime = Number(movie.paused ? button.dataset.still : button.dataset.time)
  updateScene()
})

document.addEventListener('keydown', event => {
  if (event.target !== document.body || event.altKey || event.ctrlKey || event.metaKey) return
  if (event.code === 'Space') {
    event.preventDefault()
    if (!event.repeat) toggle()
  } else if (event.key === 'ArrowLeft' || event.key === 'ArrowRight') {
    event.preventDefault()
    movie.currentTime = Math.max(0, movie.currentTime + (event.key === 'ArrowRight' ? 1 : -1))
  }
})
reduced.addEventListener('change', () => { if (reduced.matches) movie.pause() })
updateScene()
if (movie.error) showFallback()
else if (!reduced.matches) movie.play().catch(reflectPlayback)
