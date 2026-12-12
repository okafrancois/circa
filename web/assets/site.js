// The landing copy is bilingual. Release notes remain in their published language.
(() => {
  const root = document.documentElement;
  const locale = new URLSearchParams(location.search).get('lang');
  const french = locale === 'fr' || (locale !== 'en' && /^fr(-|$)/i.test(navigator.language));
  const language = document.getElementById('language');
  if (language) language.hidden = false;
  if (language && french) {
    root.lang = 'fr';
    document.querySelectorAll('[data-fr]').forEach((node) => {
      node.textContent = node.dataset.fr;
    });
    document.querySelectorAll('[data-fr-label]').forEach((node) => {
      node.setAttribute('aria-label', node.dataset.frLabel);
    });
    document.querySelectorAll('[data-fr-alt]').forEach((node) => {
      node.alt = node.dataset.frAlt;
    });
    language.href = '?lang=en';
    language.hreflang = language.lang = 'en';
    language.textContent = 'English';
  }

  // Optional import wording and attribution stay in a single file. Never inject markup.
  if (location.protocol === 'file:') {
    for (const link of document.links) {
      if (link.protocol === 'file:' && link.pathname.endsWith('/')) link.pathname += 'index.html';
    }
    return;
  }
  const copyFile = new URL('../copy/reference.json', document.currentScript.src);
  fetch(copyFile)
    .then((r) => (r.ok ? r.json() : {}))
    .then((copy) => {
      document.querySelectorAll('[data-ref]').forEach((node) => {
        const key = node.dataset.ref;
        const text = copy[key + '.' + root.lang] || copy[key];
        if (typeof text === 'string' && text) {
          node.textContent = text;
          node.hidden = false;
        }
      });
    })
    .catch(() => {});
})();
