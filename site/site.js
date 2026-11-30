// The phone menu, and the hero's dictation: words arrive one by one, settle, and land in the note.
const top = document.querySelector('.top');
const toggle = document.querySelector('.menu-toggle');
toggle?.addEventListener('click', () => {
  toggle.setAttribute('aria-expanded', String(top.classList.toggle('is-open')));
});
top?.querySelectorAll('nav a').forEach(a => a.addEventListener('click', () => {
  top.classList.remove('is-open');
  toggle?.setAttribute('aria-expanded', 'false');
}));

const stage = document.querySelector('[data-dictation]');
const pause = stage?.querySelector('.pause');
const still = matchMedia('(prefers-reduced-motion: reduce)').matches;
if (stage && pause && !still) {
  const steps = [...stage.querySelectorAll('[data-step]')].sort((a, b) => a.dataset.step - b.dataset.step);
  const show = n => steps.forEach((el, i) => el.classList.toggle('is-off', i >= n));
  const wait = ms => new Promise(done => setTimeout(done, ms));
  let run = 0;
  const play = async () => {
    const mine = ++run;
    while (mine === run) {
      await wait(2400);
      for (let n = 0; n <= steps.length && mine === run; n++) {
        show(n);
        await wait(n ? 520 : 380);
      }
    }
  };
  const stop = () => { run++; show(steps.length); };
  pause.hidden = false;
  pause.addEventListener('click', () => {
    const paused = pause.getAttribute('aria-pressed') !== 'true';
    pause.setAttribute('aria-pressed', String(paused));
    paused ? stop() : play();
  });
  // The loop only runs while the hero is on screen.
  new IntersectionObserver(([entry]) => {
    if (pause.getAttribute('aria-pressed') === 'true') return;
    entry.isIntersecting ? play() : stop();
  }).observe(stage);
}
