// Sample the same unit-mass springs used in the Mac window, in seconds.
const circaMotion = (() => {
  const reduced = matchMedia('(prefers-reduced-motion: reduce)');
  const $ = (s) => document.querySelector(s);
  const t = (en, fr) => (document.documentElement.lang === 'fr' ? fr : en);
  function spring(element, response, damping, styles) {
    if (reduced.matches) return;
    const frames = Array.from({ length: 51 }, (_, i) => {
      const x = (2 * Math.PI * 1.65 * i) / 50;
      const j = Math.sqrt(1 - damping * damping);
      const decay = j ? Math.cos(x * j) + (damping / j) * Math.sin(x * j) : 1 + x;
      return styles(i === 50 ? 1 : 1 - Math.exp(-damping * x) * decay);
    });
    return element.animate(frames, { duration: response * 1650 });
  }
  function slide(list, direction, render) {
    if (reduced.matches || !list.clientHeight) {
      render();
      return;
    }
    const previous = list.cloneNode(true);
    previous.inert = true;
    previous.classList.add('departing');
    for (const node of previous.querySelectorAll('[id]')) node.removeAttribute('id');
    list.parentElement.querySelector('.departing')?.remove();
    list.after(previous);
    previous.scrollTop = list.scrollTop;
    render();
    list.scrollTop = 0;
    const off = (d) => ({ transform: 'translateX(' + d * direction * 104 + '%)' });
    const outgoing = spring(previous, 0.4, 1, (p) => off(-p));
    outgoing.onfinish = outgoing.oncancel = () => previous.remove();
    spring(list, 0.4, 1, (p) => off(1 - p));
  }
  function cursor(parent, element, duration) {
    const pointer = document.createElement('span');
    pointer.className = 'demo-pointer';
    pointer.setAttribute('aria-hidden', 'true');
    pointer.innerHTML =
      '<svg viewBox="-2 -2 27 36"><path d="M0 0 L0 27 L7.2 20.2 L12 30.7 L17.5 28.1 L12.55 17.65 L22.1 17.65Z" fill="#171c26" stroke="white" stroke-width="2"/></svg>';
    const r = element.getBoundingClientRect(),
      b = parent.getBoundingClientRect();
    pointer.style.left = r.left - b.left + r.width * 0.61 + 'px';
    pointer.style.top = r.top - b.top + r.height * 0.54 + 'px';
    parent.append(pointer);
    pointer.animate(
      [
        { opacity: 0, transform: 'translate(52px,68px)' },
        { opacity: 1, offset: 0.21 },
        { transform: 'translate(0,0)', opacity: 1, offset: 0.82 },
        { transform: 'scale(.84)', opacity: 1, offset: 0.94 },
        { opacity: 0 },
      ],
      { duration, easing: 'ease-in-out' }
    ).onfinish = () => pointer.remove();
  }
  function command(surface, active, playing) {
    if (reduced.matches || !playing) return;
    const target = surface.querySelector('.repo-row');
    if (surface.dataset.state === 'inspect' && target) {
      target.animate(
        [
          { backgroundColor: 'transparent', outlineColor: 'transparent' },
          { backgroundColor: '#ffefd5', outlineColor: '#ffefd5' },
        ],
        { duration: 360, delay: 260, fill: 'backwards' }
      );
      cursor(surface, target, 2300);
    }
    if (active) active.animate([{ opacity: 0.55 }, { opacity: 1 }], { duration: 160 });
  }
  function answer() {
    const exchange = $('#exchange');
    if (reduced.matches || !exchange.getClientRects().length) return;
    for (const node of [exchange, $('#answer')]) node.getAnimations().forEach((a) => a.cancel());
    exchange.animate(
      [
        { opacity: 0, transform: 'translateY(14px) scale(.98)' },
        { opacity: 1, transform: 'none' },
      ],
      { duration: 360, easing: 'cubic-bezier(.19,1,.22,1)' }
    );
    $('#answer').animate([{ clipPath: 'inset(0 0 100% 0)' }, { clipPath: 'inset(0 0 0% 0)' }], {
      delay: 200,
      duration: 620,
      easing: 'steps(6,end)',
      fill: 'backwards',
    });
  }
  function peek() {
    const pages = $('.pages'),
      article = $('.journal'),
      link = $('.peek-link'),
      card = $('#coast'),
      tools = $('.peek-tools');
    const action = $('#try-peek'),
      watch = $('#play-peek');
    let mode = 'closed',
      timers = [];
    function stop() {
      timers.forEach(clearTimeout);
      timers = [];
      pages.querySelectorAll('.demo-pointer').forEach((p) => p.remove());
      watch.textContent = t('Watch the gesture', 'Voir le geste');
    }
    function cancel() {
      for (const el of [article, card, tools]) el.getAnimations().forEach((a) => a.cancel());
    }
    function set(next) {
      const prior = mode;
      cancel();
      mode = next;
      const open = mode === 'peek',
        split = mode === 'split';
      link.setAttribute('aria-expanded', mode !== 'closed');
      action.textContent = open
        ? t('Open side by side', 'Voir côte à côte')
        : split
          ? t('Back to reading', 'Retour à la lecture')
          : t('Open preview', 'Ouvrir l’aperçu');
      pages.classList.toggle('split', split);
      tools.hidden = !open;
      card.hidden = mode === 'closed';
      article.style.opacity = open ? '.3' : '';
      article.style.transform = open ? 'scale(.975)' : '';
      if (reduced.matches) return;
      if (split) {
        spring(card, 0.26, 0.84, (p) => ({ filter: 'brightness(' + (0.35 + 0.65 * p) + ')' }));
        return;
      }
      if (!open && prior !== 'peek') return;
      card.hidden = tools.hidden = false;
      const r = link.getBoundingClientRect(),
        b = card.getBoundingClientRect();
      const scale = r.width / b.width,
        dx = r.left + r.width / 2 - b.left - b.width / 2,
        dy = r.top - b.top;
      const response = open ? 0.245 : 0.225,
        damping = open ? 0.865 : 0.895;
      const animate = spring(card, response, damping, (progress) => {
        const u = open ? 1 - progress : progress;
        const h = b.height + (r.height / scale - b.height) * u;
        return {
          height: h + 'px',
          transform: 'translate(' + dx * u + 'px,' + dy * u + 'px) scale(' + (1 - (1 - scale) * u) + ')',
        };
      });
      spring(tools, response, damping, (p) => {
        const u = open ? 1 - p : p;
        return { opacity: 1 - u, transform: 'translate(' + (r.right - b.right) * u + 'px,' + dy * u + 'px)' };
      });
      spring(article, open ? 0.225 : 0.245, open ? 0.895 : 0.865, (p) => {
        const u = open ? p : 1 - p;
        return { opacity: 1 - 0.7 * u, transform: 'scale(' + (1 - 0.025 * u) + ')' };
      });
      if (!open)
        animate.onfinish = () => {
          if (mode === 'closed') card.hidden = tools.hidden = true;
        };
    }
    function manual(next) {
      stop();
      set(next);
      if (next === 'peek') $('#split').focus({ preventScroll: true });
      else if (next === 'closed') link.focus({ preventScroll: true });
      else action.focus({ preventScroll: true });
    }
    link.onclick = (e) => manual(e.altKey ? 'split' : mode === 'closed' ? 'peek' : 'closed');
    $('#close-peek').onclick = () => manual('closed');
    $('#split').onclick = () => manual('split');
    action.onclick = () => manual(mode === 'closed' ? 'peek' : mode === 'peek' ? 'split' : 'closed');
    $('#gestures').addEventListener('keydown', (e) => {
      if (e.key === 'Escape') manual('closed');
    });
    function show() {
      if (timers.length) {
        stop();
        return;
      }
      if (reduced.matches) return;
      set('closed');
      watch.textContent = t('Stop', 'Arrêter');
      const at = (time, fn) => timers.push(setTimeout(fn, time));
      at(240, () => cursor(pages, link, 1020));
      at(1260, () => set('peek'));
      at(2100, () => cursor(pages, $('#split'), 1600));
      at(3700, () => {
        set('split');
        stop();
      });
    }
    watch.onclick = show;
    let seen = false;
    const watchPane = new IntersectionObserver(
      ([entry]) => {
        if (!entry.isIntersecting) {
          stop();
          return;
        }
        if (!seen && entry.intersectionRatio >= 0.65) {
          seen = true;
          if (mode === 'closed' && !timers.length) show();
        }
      },
      { threshold: [0, 0.65] }
    );
    watchPane.observe(pages);
    document.addEventListener('visibilitychange', () => {
      if (document.hidden) stop();
    });
    reduced.addEventListener('change', () => {
      stop();
      set(mode);
    });
  }
  function signature() {
    const logo = $('.return-bay img');
    const observer = new IntersectionObserver(([entry]) => {
      if (!entry.isIntersecting || reduced.matches) return;
      const night = document.documentElement.dataset.sky === 'night';
      logo.classList.add('signature');
      logo.src = 'assets/bay/signature' + (night ? '-night' : '') + '.svg';
      observer.disconnect();
      setTimeout(() => {
        logo.src = 'assets/bay/circa.svg';
        logo.classList.remove('signature');
      }, 3550);
    });
    observer.observe(logo);
  }
  function whenVisible(element, callback) {
    const observer = new IntersectionObserver(
      ([entry]) => {
        if (!entry.isIntersecting) return;
        observer.disconnect();
        if (!reduced.matches) callback();
      },
      { threshold: 0.55 }
    );
    observer.observe(element);
  }
  function keyboard() {
    const link = $('.command'),
      image = new Image();
    if (reduced.matches) return;
    image.className = 'before-command';
    image.alt = '';
    image.src = 'assets/bay/studio.png';
    image.loading = 'lazy';
    link.append(image);
    whenVisible(link, () => {
      const keys = document.querySelectorAll('.keys div:first-child kbd');
      setTimeout(() => {
        keys.forEach((key) => key.classList.add('pressed'));
        image.remove();
        setTimeout(() => keys.forEach((key) => key.classList.remove('pressed')), 280);
      }, 600);
    });
    reduced.addEventListener('change', () => image.remove(), { once: true });
  }
  peek();
  signature();
  keyboard();
  whenVisible($('#exchange'), answer);
  return { slide, command, answer };
})();
