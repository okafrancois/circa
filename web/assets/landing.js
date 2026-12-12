// Sample Spaces live only in this page. Each keeps its own name and sidebar color.
(() => {
  const demo = document.querySelector('.demo');
  const buttons = [...demo.querySelectorAll('[data-space]')];
  const browser = demo.querySelector('.browser');
  const name = demo.querySelector('#space-name');
  const icon = demo.querySelector('#space-icon');
  const emoji = demo.querySelector('#space-emoji');
  const mark = demo.querySelector('.space-name img');
  const colors = [...demo.querySelectorAll('[name=color]')];
  const t = (en, fr) => (document.documentElement.lang === 'fr' ? fr : en);
  const samples = {
    studio: {
      host: 'localhost:4321',
      color: 'neutral',
      pins: [...demo.querySelectorAll('#pins span')].map((node) => node.textContent),
      tabs: [...demo.querySelectorAll('#tabs span')].map((node) => node.textContent),
    },
    home: {
      host: 'fieldnotes.blog',
      color: 'coral',
      icon: '🏡',
      pins: [t('Summer plans', 'Vacances'), t('Itinerary', 'Itinéraire')],
      tabs: [
        t('Two days on the coast', 'Deux jours sur la côte'),
        t('Train times', 'Horaires des trains'),
        t('Walking trails', 'Randonnées'),
        t('Tides', 'Marées'),
      ],
    },
    reading: {
      host: 'fieldnotes.blog',
      color: 'sunset',
      icon: '📚',
      pins: [t('Book club', 'Club de lecture'), t('Reading list', 'À lire')],
      tabs: [
        t('Notes on a slower web', 'Pour un web plus lent'),
        t('Essays', 'Essais'),
        t('My highlights', 'Mes extraits'),
        t('The weekly letter', 'La lettre du dimanche'),
      ],
    },
    side: {
      host: 'circabrowser.com',
      color: 'cobalt',
      icon: '🎧',
      pins: [t('Research', 'Recherche'), 'circa / web'],
      tabs: ['Circa', t('Release notes', 'Nouveautés'), t('Icon sketches', 'Croquis d’icônes'), 'GitHub'],
    },
  };
  const spaces = buttons.map((button) => {
    const sample = samples[button.dataset.space];
    const defaults = { name: button.textContent, color: sample.color, icon: sample.icon || '' };
    return { button, sample, defaults, ...defaults };
  });
  let active;

  function personalize() {
    mark.hidden = !!active.icon;
    emoji.textContent = active.icon;
    emoji.hidden = !active.icon;
    active.button.textContent = active.name;
    demo.querySelector('#space-title').textContent = active.name;
    browser.setAttribute(
      'aria-label',
      t('Active Space in Circa, ', 'Espace actif dans Circa, ') + active.name,
    );
    browser.style.setProperty('--space-color', 'var(--' + active.color + ')');
  }

  function show(space) {
    active = space;
    spaces.forEach((item, index) => {
      item.button.setAttribute('aria-pressed', String(item === space));
      demo.querySelector('.dock').children[index + 1].classList.toggle('active', item === space);
    });
    demo.querySelectorAll('[data-page]').forEach((page) => {
      page.hidden = page.dataset.page !== space.button.dataset.space;
    });
    demo.querySelector('#host').textContent = space.sample.host;
    for (const section of ['pins', 'tabs']) {
      demo.querySelectorAll('#' + section + ' span').forEach((node, i) => {
        node.textContent = space.sample[section][i];
      });
    }
    icon.value = space.icon;
    name.value = space.name;
    colors.forEach((input) => {
      input.checked = input.value === space.color;
    });
    personalize();
  }

  spaces.forEach((space) => space.button.addEventListener('click', () => show(space)));
  icon.addEventListener('change', () => {
    active.icon = icon.value;
    personalize();
  });
  name.addEventListener('input', () => {
    active.name = name.value.trim() || active.defaults.name;
    personalize();
  });
  name.addEventListener('blur', () => {
    name.value = active.name;
  });
  colors.forEach((input) =>
    input.addEventListener('change', () => {
      active.color = input.value;
      personalize();
    }),
  );
  demo.querySelector('#reset-space').addEventListener('click', () => {
    Object.assign(active, active.defaults);
    show(active);
  });
  show(spaces[0]);
  demo.querySelector('.switcher').hidden = false;
  demo.querySelector('.try').hidden = false;
})();

// The download URL works even when release metadata is unavailable.
if (location.protocol !== 'file:') {
  fetch('https://api.github.com/repos/okafrancois/circa/releases/latest', {
    headers: { Accept: 'application/vnd.github+json' },
  })
    .then((response) => (response.ok ? response.json() : null))
    .then((release) => {
      if (!release || release.draft || release.prerelease || !/^v?\d+\.\d+\.\d+$/.test(release.tag_name))
        return;
      const label = document.querySelector('[data-version]');
      label.textContent = 'Version ' + release.tag_name.replace(/^v/, '');
      label.hidden = false;
    })
    .catch(() => {});
}
