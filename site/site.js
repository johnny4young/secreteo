// The phone menu, hero dictation loop, and release-updates form with lazy Turnstile.
const PLACEHOLDER_KEY = '__TURNSTILE_SITE_KEY__';
const TURNSTILE_SCRIPT_URL = 'https://challenges.cloudflare.com/turnstile/v0/api.js?render=explicit';
const EMAIL_RE = /^[^\s@]+@[^\s@]+\.[^\s@]+$/;

const COPY = {
  en: {
    invalidEmail: 'Enter a valid email address.',
    unconfiguredBefore: 'Email updates are not enabled yet. Follow releases via ',
    unconfiguredAfter: '.',
    rssLabel: 'RSS',
    verifying: 'Complete the verification check to subscribe.',
    turnstileFailedBefore: 'Verification could not load. Check your connection or follow ',
    turnstileFailedAfter: '.',
    submitting: 'Subscribing…',
    success: 'Check your inbox to confirm your subscription.',
    alreadySubscribed: 'You are already subscribed.',
    rateLimited: 'Too many attempts. Wait a minute and try again.',
    badRequest: 'Check your email address and try again.',
    serverErrorBefore: 'Could not subscribe right now. Try again later or follow ',
    serverErrorAfter: '.',
    networkError: 'Network error. Check your connection and try again.',
  },
  es: {
    invalidEmail: 'Escribe un correo electrónico válido.',
    unconfiguredBefore: 'Los avisos por correo aún no están activos. Sigue las versiones en el ',
    unconfiguredAfter: '.',
    rssLabel: 'feed RSS',
    verifying: 'Completa la verificación para suscribirte.',
    turnstileFailedBefore: 'No se pudo cargar la verificación. Revisa tu conexión o sigue el ',
    turnstileFailedAfter: '.',
    submitting: 'Suscribiendo…',
    success: 'Revisa tu correo para confirmar tu suscripción.',
    alreadySubscribed: 'Ya estás suscrito.',
    rateLimited: 'Demasiados intentos. Espera un minuto e inténtalo de nuevo.',
    badRequest: 'Revisa tu correo electrónico e inténtalo de nuevo.',
    serverErrorBefore: 'No se pudo completar la suscripción ahora. Intenta más tarde o sigue el ',
    serverErrorAfter: '.',
    networkError: 'Error de red. Revisa tu conexión e inténtalo de nuevo.',
  },
};

export function resolveLang(docLang) {
  return String(docLang || '').toLowerCase().startsWith('es') ? 'es' : 'en';
}

export function isConfiguredSiteKey(rawKey) {
  const key = String(rawKey || '').trim();
  return key.length > 0 && key !== PLACEHOLDER_KEY;
}

export function isValidEmail(rawEmail) {
  return EMAIL_RE.test(String(rawEmail || '').trim());
}

export function buildSubscribePayload({ email, product = 'secreteo', lang = 'en', crossPromo = false, source = 'site', turnstileToken }) {
  return {
    email: String(email || '').trim(),
    product,
    lang: resolveLang(lang),
    crossPromo: Boolean(crossPromo),
    source,
    turnstileToken,
  };
}

export function classifySubscribeResponse(status, body, lang = 'en') {
  const t = COPY[resolveLang(lang)];
  if (status >= 200 && status < 300) {
    const already = body && (body.status === 'already_subscribed' || body.alreadySubscribed === true);
    return { state: 'ok', text: already ? t.alreadySubscribed : t.success, withRssLink: false, resetForm: true };
  }
  if (status === 429) {
    return { state: 'error', text: t.rateLimited, withRssLink: false, resetForm: false };
  }
  if (status === 400 || status === 422) {
    return { state: 'error', text: t.badRequest, withRssLink: false, resetForm: false };
  }
  return {
    state: 'error',
    before: t.serverErrorBefore,
    after: t.serverErrorAfter,
    rssLabel: t.rssLabel,
    withRssLink: true,
    resetForm: false,
  };
}

function setStatus(el, { state = '', text = '', before = '', after = '', rssLabel = 'RSS', withRssLink = false }) {
  el.dataset.state = state;
  el.textContent = '';
  if (!withRssLink) {
    el.textContent = text;
    return;
  }
  const link = document.createElement('a');
  link.href = '/rss.xml';
  link.textContent = rssLabel;
  el.append(before, link, after);
}

let turnstileScriptPromise = null;
function loadTurnstileScript() {
  if (window.turnstile) return Promise.resolve(window.turnstile);
  if (turnstileScriptPromise) return turnstileScriptPromise;
  turnstileScriptPromise = new Promise((resolve, reject) => {
    const existing = document.querySelector(`script[src="${TURNSTILE_SCRIPT_URL}"]`);
    if (existing) {
      existing.addEventListener('load', () => resolve(window.turnstile), { once: true });
      existing.addEventListener('error', () => reject(new Error('Turnstile failed to load')), { once: true });
      return;
    }
    const script = document.createElement('script');
    script.src = TURNSTILE_SCRIPT_URL;
    script.async = true;
    script.defer = true;
    script.addEventListener('load', () => (window.turnstile ? resolve(window.turnstile) : reject(new Error('Turnstile unavailable'))), { once: true });
    script.addEventListener('error', () => {
      script.remove();
      turnstileScriptPromise = null;
      reject(new Error('Turnstile failed to load'));
    }, { once: true });
    document.head.append(script);
  });
  return turnstileScriptPromise;
}

function initSubscribeForm(form) {
  const emailInput = form.querySelector('input[name="email"]');
  const crossPromoInput = form.querySelector('input[name="crossPromo"]');
  const submitBtn = form.querySelector('button[type="submit"]');
  const turnstileSlot = form.querySelector('[data-turnstile-slot]');
  const statusEl = form.querySelector('[data-form-status]');
  if (!emailInput || !submitBtn || !statusEl) return;

  const lang = resolveLang(document.documentElement.lang);
  const t = COPY[lang];
  const siteKey = (form.dataset.turnstileSiteKey || '').trim();
  const configured = isConfiguredSiteKey(siteKey);
  let widgetId = null;
  let turnstileToken = '';
  let turnstileNeedsReset = false;
  let loadingTurnstile = null;
  let submitting = false;

  const syncEmailValidity = () => {
    const value = emailInput.value.trim();
    const invalid = value.length > 0 && (!emailInput.validity.valid || !isValidEmail(value));
    emailInput.setAttribute('aria-invalid', String(invalid));
  };

  emailInput.addEventListener('blur', syncEmailValidity);
  emailInput.addEventListener('input', () => {
    if (emailInput.getAttribute('aria-invalid') === 'true') {
      const value = emailInput.value.trim();
      if (value.length === 0 || (emailInput.validity.valid && isValidEmail(value))) {
        emailInput.setAttribute('aria-invalid', 'false');
      }
    }
  });

  const ensureTurnstile = () => {
    if (!configured || !turnstileSlot) return Promise.resolve(false);
    if (widgetId !== null) return Promise.resolve(true);
    if (loadingTurnstile) return loadingTurnstile;

    loadingTurnstile = loadTurnstileScript()
      .then(turnstile => {
        turnstileSlot.hidden = false;
        widgetId = turnstile.render(turnstileSlot, {
          sitekey: siteKey,
          theme: 'dark',
          language: lang,
          callback: token => {
            turnstileToken = token;
            turnstileNeedsReset = false;
            if (statusEl.dataset.state === 'info') {
              setStatus(statusEl, { state: '', text: '' });
            }
          },
          'expired-callback': () => {
            turnstileToken = '';
            turnstileNeedsReset = true;
          },
          'error-callback': () => {
            turnstileToken = '';
            turnstileNeedsReset = true;
          },
        });
        return true;
      })
      .catch(() => {
        loadingTurnstile = null;
        return false;
      });
    return loadingTurnstile;
  };

  if (configured) {
    const wake = () => { void ensureTurnstile(); };
    form.addEventListener('focusin', wake, { once: true });
    form.addEventListener('pointerdown', wake, { once: true });
  }

  form.addEventListener('submit', async event => {
    event.preventDefault();
    if (submitting) return;

    const email = emailInput.value.trim();
    if (!email || !emailInput.validity.valid || !isValidEmail(email)) {
      emailInput.setAttribute('aria-invalid', 'true');
      setStatus(statusEl, { state: 'error', text: t.invalidEmail });
      emailInput.focus();
      return;
    }
    emailInput.setAttribute('aria-invalid', 'false');

    if (!configured) {
      setStatus(statusEl, {
        state: 'info',
        before: t.unconfiguredBefore,
        after: t.unconfiguredAfter,
        rssLabel: t.rssLabel,
        withRssLink: true,
      });
      return;
    }

    const ready = await ensureTurnstile();
    if (!ready) {
      setStatus(statusEl, {
        state: 'error',
        before: t.turnstileFailedBefore,
        after: t.turnstileFailedAfter,
        rssLabel: t.rssLabel,
        withRssLink: true,
      });
      return;
    }

    if (!turnstileToken) {
      setStatus(statusEl, { state: 'info', text: t.verifying });
      if (turnstileNeedsReset && widgetId !== null && window.turnstile) {
        turnstileNeedsReset = false;
        window.turnstile.reset(widgetId);
      }
      return;
    }

    submitting = true;
    submitBtn.disabled = true;
    setStatus(statusEl, { state: 'info', text: t.submitting });

    const payload = buildSubscribePayload({
      email,
      product: form.dataset.product || 'secreteo',
      lang,
      crossPromo: Boolean(crossPromoInput?.checked),
      source: form.dataset.source || 'site',
      turnstileToken,
    });

    try {
      const response = await fetch(form.action, {
        method: 'POST',
        headers: { 'Content-Type': 'application/json', Accept: 'application/json' },
        body: JSON.stringify(payload),
      });
      let body = null;
      try {
        body = await response.json();
      } catch {
        body = null;
      }
      const outcome = classifySubscribeResponse(response.status, body, lang);
      setStatus(statusEl, outcome);
      if (outcome.resetForm) {
        form.reset();
        emailInput.setAttribute('aria-invalid', 'false');
      }
    } catch {
      setStatus(statusEl, { state: 'error', text: t.networkError });
    } finally {
      turnstileToken = '';
      if (widgetId !== null && window.turnstile) {
        window.turnstile.reset(widgetId);
      }
      submitting = false;
      submitBtn.disabled = false;
    }
  });
}

if (typeof document !== 'undefined') {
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

  document.querySelectorAll('[data-subscribe-form]').forEach(initSubscribeForm);
}
