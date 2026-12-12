// Resolve the sky before first paint. The browser's own Space themes are independent.
(() => {
  const root = document.documentElement;
  const icons = Array.from(document.querySelectorAll('link[rel="icon"][data-night]'), (link) => ({
    link,
    day: link.getAttribute('href'),
    night: link.dataset.night,
  }));
  const color = document.querySelector('meta[name="theme-color"]');
  const skies = { day: '#F5E6D3', dusk: '#F2B598', night: '#071E41' };
  let timer;

  function sync() {
    clearTimeout(timer);
    const now = new Date();
    const hour = now.getHours();
    const sky = hour < 7 || hour >= 21 ? 'night' : hour >= 18 ? 'dusk' : 'day';
    if (root.dataset.sky !== sky) {
      root.dataset.sky = sky;
      color.content = skies[sky];
      for (const { link, day, night } of icons) {
        const href = sky === 'night' ? night : day;
        if (link.getAttribute('href') !== href) link.href = href;
      }
    }
    if (!document.hidden) {
      timer = setTimeout(sync, 60000 - now.getSeconds() * 1000 - now.getMilliseconds() + 8);
    }
  }

  sync();
  window.addEventListener('pageshow', sync);
  window.addEventListener('focus', sync);
  document.addEventListener('visibilitychange', sync);
  window.addEventListener('pagehide', () => clearTimeout(timer));
})();
