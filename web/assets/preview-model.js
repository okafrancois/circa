// State belongs to this page only. Nothing here reads or writes a real browser profile.
function createPreview(t) {
  const pages = {};
  function page(id, title, icon, path, links, description) {
    pages[id] = { id, title, icon, url: 'https://' + path, links, description };
  }
  const repo = 'github.com/okafrancois/circa';
  page('studio', t('Bézier curves', 'Courbes de Bézier'), '✳', 'formes.example/motion');
  page('index', t('References', 'Références'), '▱', 'formes.example', ['studio', 'design', 'notes', 'about']);
  page(
    'about',
    t('About Formes', 'À propos de Formes'),
    '✳',
    'formes.example/about',
    ['studio', 'index'],
    t(
      'A small collection of interactive design studies. Adjust a curve, copy its CSS and save it in your notes.',
      'Une collection d’études de design interactives. Ajustez une courbe, copiez son CSS et gardez-le dans vos notes.'
    )
  );
  page('home', t('Two days on the coast', 'Deux jours sur la côte'), '◒', 'fieldnotes.example/coast');
  page('plans', t('Summer plans', 'Vacances'), '▱', 'fieldnotes.example/summer', [
    'home',
    'route',
    'walks',
    'trains',
    'tides',
  ]);
  page(
    'route',
    t('Itinerary', 'Itinéraire'),
    '↗',
    'fieldnotes.example/route',
    ['trains', 'walks', 'tides'],
    t(
      'Day one — Take the train to Saint-Malo and walk the ramparts at sunset. Day two — Follow the coast to the headland before heading home.',
      'Jour 1 — Prendre le train pour Saint-Malo et faire le tour des remparts au coucher du soleil. Jour 2 — Suivre la côte jusqu’à la pointe avant le retour.'
    )
  );
  page(
    'walks',
    t('Walking trails', 'Randonnées'),
    '⌁',
    'fieldnotes.example/trails',
    ['route', 'home', 'tides'],
    t(
      'From the walled town, follow the sea wall along the Sillon. Take the coastal path towards the Pointe de la Varde.',
      'Depuis la vieille ville, longez la digue du Sillon. Suivez ensuite le sentier côtier vers la pointe de la Varde.'
    )
  );
  page('reading', t('Notes on a slower web', 'Pour un web plus lent'), '▤', 'fieldnotes.example/slow-web');
  page('club', t('Book club', 'Club de lecture'), '▱', 'fieldnotes.example/club', [
    'reading',
    'essays',
    'highlights',
    'letter',
  ]);
  page('books', t('Reading list', 'À lire'), '¶', 'fieldnotes.example/books', ['reading', 'home', 'about']);
  page('essays', t('Essays', 'Essais'), '¶', 'fieldnotes.example/essays', ['reading', 'home', 'walks']);
  page(
    'letter',
    t('The weekly letter', 'La lettre du dimanche'),
    '✉',
    'fieldnotes.example/sunday',
    ['reading', 'home'],
    t(
      'This Sunday, leave a little space between pages. Two short reads about wandering, on the coast and on the web.',
      'Ce dimanche, laissons un peu d’espace entre les pages. Deux lectures sur le plaisir de flâner, sur la côte comme sur le web.'
    )
  );
  page('side', 'Circa', '◒', 'circabrowser.com');
  page('research', t('Research', 'Recherche'), '▱', 'circa.example/research', [
    'side',
    'releases',
    'sketches',
    'repo',
  ]);
  page('notes', t('Design notes', 'Notes de conception'), '▤', 'formes.example/notes');
  page('highlights', t('My highlights', 'Mes extraits'), '▤', 'fieldnotes.example/highlights');
  page('sketches', t('Icon sketches', 'Croquis d’icônes'), '◒', 'circa.example/icons');
  page('releases', t('Release notes', 'Nouveautés'), '◷', 'circabrowser.com/changelog');
  page('repo', 'circa / web', '◈', repo + '/tree/main/web');
  page('github', 'GitHub', '◈', repo);
  page('design', 'Apple Design', '◒', 'developer.apple.com/design/');
  page('deploy', t('Deployments', 'Déploiements'), '▲', repo + '/actions');
  page('trains', t('Train times', 'Horaires des trains'), '↗', 'www.sncf-connect.com/');
  page('tides', t('Tides', 'Marées'), '≈', 'maree.shom.fr/');
  page('figma', 'Figma', 'F', 'www.figma.com/');
  page('notion', 'Notion', 'N', 'www.notion.com/');
  page('vercel', 'Vercel', '▲', 'vercel.com/');
  const favorites = ['github', 'figma', 'notion', 'vercel'].map((id) => pages[id]);

  function tab(first, pinned = false) {
    return {
      history: [first],
      cursor: 0,
      pinned,
      get page() {
        return this.history[this.cursor];
      },
    };
  }
  const spaces = [];
  let active;
  function space(id, name, color, icon, pins, tabs) {
    const defaults = { name, color, icon };
    const items = [...pins.map((key) => tab(pages[key], true)), ...tabs.map((key) => tab(pages[key]))];
    const entry = { id, defaults, ...defaults, tabs: items, current: items[pins.length], closed: [] };
    spaces.push(entry);
    return entry;
  }
  active = space(
    'studio',
    'Studio',
    'neutral',
    '',
    ['index', 'github'],
    ['studio', 'design', 'notes', 'deploy']
  );
  space('home', t('Home', 'Maison'), 'coral', '🏡', ['plans', 'route'], ['home', 'trains', 'walks', 'tides']);
  space(
    'reading',
    t('Reading', 'Lecture'),
    'sunset',
    '📚',
    ['club', 'books'],
    ['reading', 'essays', 'highlights', 'letter']
  );
  space(
    'side',
    t('Side project', 'Projet perso'),
    'cobalt',
    '🎧',
    ['research', 'repo'],
    ['side', 'releases', 'sketches', 'github']
  );
  let nextId = 1;
  function addSpace() {
    active = space('custom-' + nextId, t('Space ', 'Espace ') + nextId, 'lilac', '🌿', [], []);
    nextId++;
  }
  function removeSpace() {
    if (!active.id.startsWith('custom-')) return;
    const i = spaces.indexOf(active);
    spaces.splice(i, 1);
    active = spaces[i - 1];
  }
  function select(entry, item = entry.current) {
    active = entry;
    active.current = item;
  }
  function open(page, newTab = false) {
    const item = active.current;
    if (!item || newTab) {
      active.current = tab(page);
      active.tabs.push(active.current);
    } else if (item.page.url !== page.url) {
      item.history.splice(item.cursor + 1, Infinity, page);
      item.cursor++;
    }
  }
  function move(delta) {
    const item = active.current;
    if (item?.history[item.cursor + delta]) item.cursor += delta;
  }
  function close(item) {
    const i = active.tabs.indexOf(item);
    if (i < 0) return;
    active.tabs.splice(i, 1);
    active.closed.unshift(item);
    active.closed.length = Math.min(12, active.closed.length);
    if (active.current === item) active.current = active.tabs[i] || active.tabs[i - 1];
  }
  function restore(item) {
    active.closed.splice(active.closed.indexOf(item), 1);
    active.tabs.push(item);
    active.current = item;
  }
  function matches(value) {
    const q = value.trim().toLowerCase();
    return [active, ...spaces.filter((s) => s !== active)].flatMap((entry) =>
      entry.tabs
        .filter((item) =>
          [item.page.title, item.page.url, entry.name].some((v) => v.toLowerCase().includes(q))
        )
        .map((item) => ({ entry, item }))
    );
  }
  // An address is never interpreted as HTML or passed through a server-side proxy.
  function resolve(value) {
    const input = value.trim();
    if (!input) return null;
    const protocol = /^https?:\/\//i.test(input);
    if (!protocol && /^[a-z][\w+.-]*:/i.test(input) && !/^[\w.-]+:\d+(?:\/|$)/.test(input)) return null;
    if (!protocol && (/\s/.test(input) || !input.split('/')[0].includes('.'))) {
      return {
        search: input,
        title: input,
        icon: '⌕',
        url: 'https://duckduckgo.com/?q=' + encodeURIComponent(input),
      };
    }
    let url;
    try {
      url = new URL(protocol ? input : 'https://' + input);
    } catch {
      return null;
    }
    if (!['https:', 'http:'].includes(url.protocol) || url.username || url.password) return null;
    const host = url.hostname.replace(/\.$/, '');
    if (
      !host.includes('.') ||
      /\.(local|internal|localhost)$/.test(host) ||
      /^(0|10|127|169\.254|172\.(1[6-9]|2\d|3[01])|192\.168)\./.test(host)
    )
      return null;
    const known = Object.values(pages).find((p) => new URL(p.url).href === url.href);
    if (known) return known;
    if (host.endsWith('.example')) return null;
    if (host === 'www.circabrowser.com' && url.pathname === '/') return pages.side;
    return { title: host.replace(/^www\./, ''), url: url.href, icon: '◎' };
  }
  return {
    spaces,
    favorites,
    pages,
    get active() {
      return active;
    },
    addSpace,
    removeSpace,
    select,
    open,
    move,
    close,
    restore,
    matches,
    resolve,
  };
}
