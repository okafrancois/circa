// The interactive window is independent of the installed Mac application.
(() => {
  const demo = document.querySelector('.demo');
  const $ = (selector) => demo.querySelector(selector);
  const all = (selector) => [...demo.querySelectorAll(selector)];
  const t = (en, fr) => (document.documentElement.lang === 'fr' ? fr : en);
  const model = createPreview(t);
  const { spaces, pages } = model;
  const browser = $('.browser'),
    address = $('#host'),
    palette = $('.palette'),
    query = $('#query');
  const name = $('#space-name'),
    icon = $('#space-icon'),
    sheet = $('#web-page');
  const narrow = matchMedia('(max-width: 700px)');
  const placeholder = t('Search or enter an address', 'Adresse ou recherche');
  address.placeholder = query.placeholder = placeholder;
  let previousFocus;
  let archived = false;
  function element(tag, text, cls) {
    const node = document.createElement(tag);
    if (text != null) node.textContent = text;
    if (cls) node.className = cls;
    return node;
  }
  function button(label, action, cls) {
    const node = element('button', null, cls);
    node.type = 'button';
    node.title = label;
    node.setAttribute('aria-label', label);
    node.onclick = action;
    return node;
  }
  function link(label, url) {
    const a = element('a', label, 'open-out');
    a.href = url;
    a.target = '_blank';
    a.rel = 'noopener noreferrer';
    return a;
  }
  function sidebar(open) {
    $('.sheet').inert = narrow.matches && open;
    browser.classList.toggle('collapsed', !open);
    $('#sidebar-toggle').setAttribute('aria-expanded', open);
    $('#sidebar-list').hidden = !open;
  }
  function updateIdentity() {
    const space = model.active;
    $('.space-name img').hidden = !!space.icon;
    $('#space-emoji').hidden = !space.icon;
    $('#space-emoji').textContent = space.icon;
    $('#space-title').textContent = space.name;
    browser.style.setProperty('--space-color', 'var(--' + space.color + ')');
    if (!space.current || ['notes', 'highlights'].includes(space.current.page.id)) {
      const heading = sheet.querySelector('.document b');
      if (heading) heading.textContent = space.name;
    }
    const order = spaces.indexOf(space);
    const active = $('.switcher').children[order];
    active.textContent = space.name;
    active.title = space.name;
    const dot = $('#space-dots').children[order];
    dot.title = space.name;
    dot.setAttribute('aria-label', space.name);
  }
  function renderSpaces() {
    const current = model.active;
    const switcher = $('.switcher'),
      dots = $('#space-dots');
    switcher.replaceChildren();
    dots.replaceChildren();
    for (const entry of spaces) {
      const select = () => {
        if (model.active === entry) return;
        const direction = Math.sign(spaces.indexOf(entry) - spaces.indexOf(model.active));
        circaMotion.slide($('.tab-scroll'), direction, () => {
          model.select(entry);
          render();
        });
        if (document.activeElement === document.body)
          $('.switcher [aria-pressed=true]').focus({ preventScroll: true });
      };
      const tab = element('button', entry.name);
      tab.type = 'button';
      tab.title = entry.name;
      tab.dataset.space = entry.id;
      tab.onclick = select;
      const dot = button(entry.name, select);
      for (const control of [tab, dot]) control.setAttribute('aria-pressed', entry === current);
      switcher.append(tab);
      dots.append(dot);
    }
    for (const group of [switcher, dots]) {
      const chosen = group.children[spaces.indexOf(current)];
      if (group.scrollWidth > group.clientWidth)
        group.scrollLeft = chosen.offsetLeft - (group.clientWidth - chosen.offsetWidth) / 2;
    }
    icon.value = current.icon;
    name.value = current.name;
    for (const input of all('[name=color]')) input.checked = input.value === current.color;
    $('#remove-space').hidden = !current.id.startsWith('custom-');
    updateIdentity();
  }
  function renderTabs() {
    const { tabs, current } = model.active;
    $('#pins').replaceChildren();
    $('#tabs').replaceChildren();
    for (const item of tabs) {
      const { title, icon, id } = item.page;
      const row = element('div');
      row.classList.toggle('current', item === current);
      const pick = button(
        title,
        () => {
          if (item === model.active.current) {
            if (narrow.matches) sidebar(false);
            return;
          }
          model.select(model.active, item);
          render();
        },
        'pick'
      );
      if (item === current) pick.setAttribute('aria-current', 'page');
      const glyph = element('i', icon);
      glyph.dataset.symbol = id || '';
      pick.append(glyph, element('span', title));
      const close = button(
        t('Close ', 'Fermer ') + title,
        () => {
          const selected = item === current;
          model.close(item);
          if (selected) render();
          else renderTabs();
        },
        'close'
      );
      close.textContent = '×';
      row.append(pick, close);
      $(item.pinned ? '#pins' : '#tabs').append(row);
    }
    const selected = $('.current');
    const area = $('.tab-scroll');
    if (selected) {
      const top = selected.offsetTop;
      if (top < area.scrollTop) area.scrollTop = top;
      if (top + selected.offsetHeight > area.scrollTop + area.clientHeight)
        area.scrollTop = top + selected.offsetHeight - area.clientHeight;
    }
    $('#pin-tab').disabled = $('#close-tab').disabled = $('#reload').disabled = !current;
    $('#pin-tab').setAttribute('aria-pressed', !!current?.pinned);
    const label = current?.pinned
      ? t('Unpin tab', 'Désépingler l’onglet')
      : t('Pin tab', 'Épingler l’onglet');
    $('#pin-tab').title = label;
    $('#pin-tab').setAttribute('aria-label', label);
    $('#back').disabled = !current?.cursor;
    $('#forward').disabled = !current?.history[current.cursor + 1];
  }
  function navigate(page, newTab = false) {
    model.open(page, newTab);
    render();
  }
  function shortcut(page, handler, hint = '') {
    const row = button(page.title, handler, 'result');
    row.append(element('i', page.icon), element('span', page.title), element('small', hint));
    return row;
  }
  function resultFor({ entry, item }) {
    return shortcut(
      item.page,
      () => {
        model.select(entry, item);
        render();
      },
      entry.name
    );
  }
  function article(title, caption) {
    const wrapper = element('div', null, 'field-notes essay document');
    wrapper.append(element('b', caption), element('strong', title));
    sheet.append(wrapper);
    return wrapper;
  }
  function showDocument(page) {
    if (!page) {
      const body = article(t('New tab', 'Nouvel onglet'), model.active.name);
      body.append(shortcut({ title: placeholder, icon: '＋' }, () => openPalette()));
      for (const id of ['studio', 'home', 'reading', 'side'])
        body.append(shortcut(pages[id], () => navigate(pages[id])));
      return;
    }
    if (page.search) {
      const body = article(page.search, t('Search', 'Recherche'));
      for (const match of model.matches(page.search).filter(({ item }) => !item.page.search))
        body.append(resultFor(match));
      body.append(link(t('Search the web', 'Rechercher sur le Web') + ' ↗', page.url));
      return;
    }
    if (page.links) {
      const body = article(page.title, new URL(page.url).hostname.replace('.example', ''));
      if (page.description) body.append(element('p', page.description));
      for (const id of page.links) body.append(shortcut(pages[id], () => navigate(pages[id]), '→'));
      return;
    }
    if (['notes', 'highlights'].includes(page.id)) {
      const body = article(page.title, model.active.name);
      const area = element('textarea');
      area.setAttribute('aria-label', page.title);
      area.autocomplete = 'off';
      area.placeholder = t('Write a note for this preview…', 'Écrivez une note pour cet aperçu…');
      const item = model.active.current;
      area.value = item.note || '';
      area.oninput = () => {
        item.note = area.value;
      };
      body.append(area);
      return;
    }
    if (page.id === 'sketches') {
      const body = article(page.title, 'Circa');
      for (const src of ['circa', 'circa-night']) {
        const img = element('img');
        img.alt = 'Circa';
        img.src = 'assets/bay/' + src + '.svg';
        body.append(img);
      }
      return;
    }
    if (page.id === 'releases') {
      const body = article(page.title, 'Circa');
      body.append(link(t('All releases', 'Toutes les versions') + ' ↗', 'changelog.html'));
      if (location.protocol !== 'file:')
        fetch('changelog.xml')
          .then((r) => r.text())
          .then((xml) => {
            const entries = new DOMParser().parseFromString(xml, 'application/xml').querySelectorAll('entry');
            for (const entry of [...entries].slice(0, 5)) {
              const href = entry.querySelector('link').getAttribute('href');
              if (href.startsWith('https://circabrowser.com/changelog/'))
                body.append(link(entry.querySelector('title').textContent + ' ↗', href));
            }
          })
          .catch(() => {
            /* The link works even if the feed is unavailable. */
          });
      return;
    }
    const url = new URL(page.url);
    const host = url.hostname.replace(/^www\./, '');
    // Top-level navigation is always explicit. Frame policies on other sites cannot be read from here.
    if (
      url.protocol !== 'https:' ||
      [
        'github.com',
        'developer.apple.com',
        'google.com',
        'google.fr',
        'duckduckgo.com',
        'figma.com',
        'notion.com',
        'vercel.com',
        'x.com',
        'circabrowser.com',
      ].includes(host) ||
      url.origin === location.origin
    ) {
      const body = article(page.title, host);
      body.append(
        element(
          'p',
          t(
            'Open this site in a separate tab. Your Space will be here when you return.',
            'Ouvrez ce site dans un autre onglet. Vous retrouverez votre espace ici à votre retour.'
          )
        )
      );
      body.append(link(t('Open ', 'Ouvrir ') + host + ' ↗', page.url));
      const related = {
        github: 'releases',
        repo: 'side',
        design: 'index',
        figma: 'studio',
        notion: 'notes',
        vercel: 'releases',
        deploy: 'releases',
      };
      const inside = pages[related[page.id]];
      if (inside)
        body.append(shortcut(inside, () => navigate(inside, true), t('In this preview', 'Dans cet aperçu')));
      return;
    }
    const bar = element('div', null, 'source-bar');
    bar.append(
      element('span', url.host),
      link(t('Open in a new tab', 'Ouvrir dans un autre onglet') + ' ↗', page.url)
    );
    const frame = element('iframe');
    frame.title = url.host;
    // Wikipedia articles work as plain HTML. Other sites may need scripts to render.
    frame.setAttribute(
      'sandbox',
      host.endsWith('.wikipedia.org') || host === 'wikipedia.org' ? '' : 'allow-scripts'
    );
    frame.setAttribute(
      'allow',
      "camera 'none'; microphone 'none'; geolocation 'none'; payment 'none'; clipboard-read 'none'; clipboard-write 'none'"
    );
    frame.setAttribute('credentialless', '');
    frame.referrerPolicy = 'no-referrer';
    frame.src = page.url;
    sheet.append(bar, frame);
  }
  function hostValue() {
    const page = model.active.current?.page;
    return page?.search || page?.url.replace(/^https:\/\//, '') || '';
  }
  function render() {
    dismiss(false);
    if (browser.classList.contains('minimized')) minimize();
    if (narrow.matches) sidebar(false);
    renderSpaces();
    renderTabs();
    address.value = hostValue();
    address.setCustomValidity('');
    const page = model.active.current?.page;
    let found = false;
    for (const sample of all('[data-page]')) {
      sample.hidden = sample.dataset.page !== page?.id;
      if (!sample.hidden) {
        sample.scrollTop = 0;
        found = true;
      }
    }
    sheet.replaceChildren();
    sheet.hidden = found;
    sheet.scrollTop = 0;
    if (!found) showDocument(page);
    $('#preview-status').textContent =
      model.active.name + ' · ' + (page?.title || t('New tab', 'Nouvel onglet'));
  }
  function enter(input, newTab) {
    if (!input.value.trim()) {
      if (input === address) openPalette();
      return;
    }
    const page = model.resolve(input.value);
    if (!page) {
      input.setCustomValidity(
        t('Enter a public web address or a search.', 'Saisissez une adresse Web publique ou une recherche.')
      );
      input.reportValidity();
      return;
    }
    input.blur();
    navigate(page, newTab);
  }
  function suggestions() {
    const list = $('#results');
    list.replaceChildren();
    const text = query.value.trim();
    if (archived) {
      for (const item of model.active.closed) {
        if (!item.page.title.toLowerCase().includes(text.toLowerCase())) continue;
        list.append(
          shortcut(
            item.page,
            () => {
              model.restore(item);
              render();
            },
            t('Restore', 'Restaurer')
          )
        );
      }
    } else {
      const page = text && model.resolve(text);
      if (page)
        list.append(
          shortcut(
            page,
            () => enter(query, true),
            page.search ? t('Search', 'Rechercher') : t('Open', 'Ouvrir')
          )
        );
      if (!text) {
        const live = model.resolve(
          t(
            'https://en.wikipedia.org/wiki/B%C3%A9zier_curve',
            'https://fr.wikipedia.org/wiki/Courbe_de_B%C3%A9zier'
          )
        );
        list.append(
          shortcut(
            { ...live, title: 'Wikipedia' },
            () => navigate(live, true),
            t('Open site', 'Ouvrir le site')
          )
        );
        for (const id of ['studio', 'home', 'reading', 'side']) {
          list.append(shortcut(pages[id], () => navigate(pages[id], true), t('New tab', 'Nouvel onglet')));
        }
      } else {
        for (const match of model.matches(text).slice(0, 7)) list.append(resultFor(match));
      }
    }
    if (!list.childElementCount)
      list.append(
        element(
          'p',
          archived ? t('No closed tabs', 'Aucun onglet fermé') : t('Check the address', 'Vérifiez l’adresse')
        )
      );
    list.scrollTop = 0;
  }
  function openPalette(closed = false) {
    previousFocus = document.activeElement;
    if (narrow.matches) {
      sidebar(false);
      previousFocus = $('#quick-new');
    }
    archived = closed;
    query.value = '';
    query.placeholder = archived ? t('Recently closed tabs', 'Onglets récemment fermés') : placeholder;
    query.setCustomValidity('');
    palette.hidden = false;
    suggestions();
    query.focus({ preventScroll: true });
  }
  function dismiss(restore = true) {
    if (palette.hidden) return;
    palette.hidden = true;
    if (restore) previousFocus?.focus({ preventScroll: true });
  }
  function minimize() {
    if (browser.classList.contains('expanded')) {
      browser.classList.remove('expanded');
      $('#expand').setAttribute('aria-pressed', 'false');
    }
    const minimized = browser.classList.toggle('minimized');
    $('#minimize').title = minimized ? t('Restore', 'Restaurer') : t('Minimize', 'Réduire');
    $('#minimize').setAttribute('aria-label', $('#minimize').title);
    if (minimized) sidebar(false);
    else sidebar(!narrow.matches);
  }
  function expand() {
    if (browser.classList.contains('minimized')) minimize();
    $('#expand').setAttribute('aria-pressed', browser.classList.toggle('expanded'));
  }
  function focusName() {
    name.focus();
    name.select();
  }
  for (const control of all('button[aria-label]')) control.title = control.getAttribute('aria-label');
  for (const page of model.favorites) {
    const favorite = button(page.title, () => {
      const open = model.active.tabs.find((item) => item.page.url === page.url);
      if (open) {
        model.select(model.active, open);
        render();
      } else navigate(page, true);
    });
    $('.pins').append(favorite);
  }
  for (const control of all('[data-go]')) control.onclick = () => navigate(pages[control.dataset.go]);
  for (const input of [query, address]) {
    input.oninput = () => {
      input.setCustomValidity('');
      if (input === query) suggestions();
    };
    input.form.onsubmit = (event) => {
      event.preventDefault();
      if (input === query && archived) $('#results button')?.click();
      else enter(input, input === query);
    };
  }
  address.onfocus = () => address.select();
  address.onblur = () => {
    address.value = hostValue();
    address.setCustomValidity('');
  };
  document.querySelector('.command').onclick = (event) => {
    if (event.metaKey || event.ctrlKey || event.shiftKey || event.altKey) return;
    event.preventDefault();
    if (browser.classList.contains('minimized')) minimize();
    document.querySelector('#spaces').scrollIntoView();
    openPalette();
  };
  $('#dismiss').onclick = () => dismiss();
  $('.new-tab').onclick = $('#quick-new').onclick = () => openPalette();
  $('#archive').onclick = () => openPalette(true);
  $('#close-tab').onclick = () => {
    model.close(model.active.current);
    render();
  };
  $('#pin-tab').onclick = () => {
    const item = model.active.current;
    item.pinned = !item.pinned;
    renderTabs();
  };
  $('#back').onclick = () => {
    model.move(-1);
    render();
  };
  $('#forward').onclick = () => {
    model.move(1);
    render();
  };
  $('#reload').onclick = () => render();
  $('#sidebar-toggle').onclick = () => {
    if (browser.classList.contains('minimized')) minimize();
    sidebar($('#sidebar-list').hidden);
  };
  $('#minimize').onclick = minimize;
  $('#expand').onclick = expand;
  $('.space-name').onclick = focusName;
  $('#add-space').onclick = () => {
    model.addSpace();
    render();
    focusName();
  };
  $('#remove-space').onclick = () => {
    model.removeSpace();
    render();
  };
  $('#reset-space').onclick = () => {
    Object.assign(model.active, model.active.defaults);
    renderSpaces();
  };
  name.oninput = () => {
    model.active.name = name.value.trim() || model.active.defaults.name;
    updateIdentity();
  };
  name.onblur = () => {
    name.value = model.active.name;
  };
  name.onkeydown = (e) => {
    if (e.key === 'Enter') {
      name.blur();
      browser.scrollIntoView({ block: 'nearest' });
    }
  };
  icon.onchange = () => {
    model.active.icon = icon.value;
    updateIdentity();
  };
  for (const input of all('[name=color]'))
    input.onchange = () => {
      model.active.color = input.value;
      updateIdentity();
    };
  document.addEventListener('pointerdown', (event) => {
    if (!palette.contains(event.target)) dismiss(false);
    if (narrow.matches && !$('.sidebar').contains(event.target)) sidebar(false);
  });
  document.addEventListener('keydown', (event) => {
    if (event.key !== 'Escape') return;
    if (!palette.hidden) dismiss();
    else if (document.activeElement === address) address.blur();
    else if (browser.classList.contains('expanded')) expand();
    else if (narrow.matches) sidebar(false);
  });
  palette.onkeydown = (event) => {
    if (!['ArrowDown', 'ArrowUp'].includes(event.key)) return;
    event.preventDefault();
    const controls = [query, ...all('#results button')];
    const index = controls.indexOf(document.activeElement);
    controls[(index + controls.length + (event.key === 'ArrowDown' ? 1 : -1)) % controls.length].focus();
  };
  palette.onfocusout = (event) => {
    if (event.relatedTarget && !palette.contains(event.relatedTarget)) dismiss(false);
  };
  // Clicking into a cross-origin frame transfers focus outside the parent document.
  window.addEventListener('blur', () => {
    if (document.activeElement?.tagName === 'IFRAME') dismiss(false);
  });
  narrow.addEventListener('change', () => sidebar(!narrow.matches));
  sidebar(!narrow.matches);
  if (!location.hash || location.hash === '#top') model.select(spaces.find((entry) => entry.id === 'home'));
  demo.hidden = false;
  render();
})();

// The control points are CSS timing-function coordinates, with the origin at bottom left.
(() => {
  const plot = document.querySelector('.curve');
  const controls = [...plot.querySelectorAll('button')];
  const points = [
    [0.42, 0],
    [0.58, 1],
  ];
  const copy = document.querySelector('#copy-curve');
  const code = copy.querySelector('code');
  const clamp = (x) => Math.round(Math.min(1, Math.max(0, x)) * 100) / 100;
  function paint() {
    const coords = points.map(([x, y], i) => {
      const css = controls[i].style;
      css.left = x * 100 + '%';
      css.top = (1 - y) * 100 + '%';
      controls[i].setAttribute('aria-description', x + ', ' + y);
      return [x * 100, (1 - y) * 100].join(' ');
    });
    plot.querySelector('#bezier').setAttribute('d', 'M0 100C' + coords.join(' ') + ' 100 0');
    plot.querySelector('#guides').setAttribute('d', 'M0 100L' + coords[0] + ' M100 0L' + coords[1]);
    code.textContent = 'cubic-bezier(' + points.flat().join(', ') + ')';
  }
  controls.forEach((point, i) => {
    point.onpointerdown = (e) => point.setPointerCapture(e.pointerId);
    point.onpointermove = (e) => {
      if (!point.hasPointerCapture(e.pointerId)) return;
      const rect = plot.querySelector('svg').getBoundingClientRect();
      points[i] = [
        clamp((e.clientX - rect.left) / rect.width),
        clamp((rect.bottom - e.clientY) / rect.height),
      ];
      paint();
    };
    point.onkeydown = (e) => {
      const delta = { ArrowLeft: [-1, 0], ArrowRight: [1, 0], ArrowUp: [0, 1], ArrowDown: [0, -1] }[e.key];
      if (!delta) return;
      e.preventDefault();
      points[i] = points[i].map((n, j) => clamp(n + delta[j] * (e.shiftKey ? 0.1 : 0.01)));
      paint();
    };
  });
  copy.onclick = async () => {
    try {
      await navigator.clipboard.writeText(code.textContent);
      copy.lastElementChild.textContent = '✓';
      setTimeout(() => (copy.lastElementChild.textContent = '⧉'), 1200);
    } catch {
      const range = document.createRange();
      range.selectNodeContents(code);
      const selection = window.getSelection();
      selection.removeAllRanges();
      selection.addRange(range);
    }
  };
  paint();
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
