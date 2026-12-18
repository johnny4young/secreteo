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

// Release updates: hidden until Pages injects a Turnstile key, which loads only once someone types an address.
const form = document.querySelector('[data-subscribe-form]');
const siteKey = form?.dataset.turnstileSiteKey ?? '';
if (form && /^[\w-]+$/.test(siteKey) && siteKey !== '__TURNSTILE_SITE_KEY__') {
  const slot = form.querySelector('[data-turnstile-slot]');
  const status = form.querySelector('[data-form-status]');
  const button = form.querySelector('button[type="submit"]');
  const say = state => { status.dataset.state = state; status.textContent = status.dataset[state]; };
  let token = '';
  let widget = null;
  let loading = null;
  const load = () => loading ??= new Promise((resolve, reject) => {
    const script = Object.assign(document.createElement('script'), {
      src: 'https://challenges.cloudflare.com/turnstile/v0/api.js?render=explicit', async: true,
    });
    script.onload = () => resolve(window.turnstile);
    script.onerror = () => { script.remove(); reject(new Error('Turnstile did not load')); };
    document.head.append(script);
  }).then(turnstile => {
    slot.hidden = false;
    widget = turnstile.render(slot, {
      sitekey: siteKey, theme: 'dark', language: document.documentElement.lang,
      callback: value => { token = value; }, 'expired-callback': () => { token = ''; },
    });
  }).catch(error => { loading = null; throw error; });

  form.closest('[data-updates]').hidden = false;
  form.elements.email.addEventListener('input', () => load().catch(() => {}), { once: true });
  form.addEventListener('submit', async event => {
    event.preventDefault();
    if (button.disabled) return;
    button.disabled = true;
    try {
      await load();
      if (!token) return say('verify');
      const response = await fetch(form.action, {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({
          email: form.elements.email.value.trim(), product: 'secreteo', lang: document.documentElement.lang,
          crossPromo: form.elements.crossPromo.checked, source: 'site', turnstileToken: token,
        }),
      });
      // 409 reads as success so the form never says whether an address is already subscribed.
      if (!response.ok && response.status !== 409) throw new Error(`HTTP ${response.status}`);
      form.reset();
      say('ok');
    } catch {
      say('error');
    } finally {
      if (token) { token = ''; window.turnstile.reset(widget); }
      button.disabled = false;
    }
  });
}
