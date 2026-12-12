// Scripted examples only. Neither demo connects to a terminal, account or model.
(() => {
  const $ = (selector) => document.querySelector(selector);
  const t = (en, fr) => (document.documentElement.lang === 'fr' ? fr : en);
  function choices(selector, select) {
    const buttons = [...$(selector).querySelectorAll('button')];
    const choose = (index) => {
      buttons.forEach((button, i) => button.setAttribute('aria-pressed', i === index));
      select(index);
    };
    buttons.forEach((button, i) => (button.onclick = () => choose(i)));
    choose(0);
  }

  const repo = 'git.example/studio/formes';
  const deploy = 'build.example/formes';
  const coast = 'fieldnotes.example/coast';
  const open = (host) => [
    'circa open https://' + host + ' --space Studio',
    '42',
    host,
    t('Background tab opened in Studio.', 'Onglet ouvert en arrière-plan dans Studio.'),
  ];
  const snapshot = 'circa snapshot --tab 42 -i';
  const click = 'circa click --tab 42 @e1';
  const read = 'circa read --tab 42';
  const scenarios = [
    [
      open(repo),
      [
        snapshot,
        '[@e1] link “Pull requests”',
        repo,
        t('Found the pull requests link.', 'Lien vers les demandes de fusion repéré.'),
      ],
      [
        click,
        '',
        repo + '/pulls',
        t('Opened the list of pull requests.', 'Liste des demandes de fusion ouverte.'),
      ],
      [
        read,
        '#18  Respect reduced motion',
        repo + '/pulls',
        t(
          'PR #18 turns off animations for reduced motion.',
          'La PR nº 18 respecte le réglage Réduire les animations.',
        ),
      ],
    ],
    [
      open(deploy),
      [
        snapshot,
        '[@e1] link “Production”',
        deploy,
        t('Found the production deployment.', 'Déploiement en production repéré.'),
      ],
      [click, '', deploy + '/production', t('Opened the build log.', 'Journal de déploiement ouvert.')],
      [
        read,
        'Published · formes.example',
        deploy + '/production',
        t('Confirmed that the site is live.', 'Mise en ligne confirmée.'),
      ],
    ],
    [
      open(coast),
      ['circa wait --tab 42 --load', '', coast, t('The article is ready.', 'L’article est chargé.')],
      [
        read,
        t('Two days on the coast', 'Deux jours sur la côte'),
        coast,
        t('Checked the article title.', 'Titre de l’article vérifié.'),
      ],
      [
        'circa screenshot --tab 42 -o coast.png',
        'coast.png',
        coast,
        t('Preview of the captured page.', 'Aperçu de la capture obtenue.'),
      ],
    ],
  ];

  const cli = $('#cli-demo');
  const play = $('#play');
  const step = $('#step');
  const motion = matchMedia('(prefers-reduced-motion: reduce)');
  let sequence,
    index,
    timer,
    visible = false,
    playing = !motion.matches;

  function page(url) {
    switch (url) {
      case repo:
        return '<small>studio / formes</small><h3>Formes</h3><div class="repo-row"><span>Pull requests</span> ↗</div><div class="repo-row">Issues</div><div class="repo-row">Releases</div>';
      case repo + '/pulls':
        return '<small>studio / formes</small><h3>Pull requests</h3><b>#18　Respect reduced motion</b><div class="diff"><code>+ @media (prefers-reduced-motion: reduce) {<br>+　 .cover { animation: none; }<br>+ }</code></div>';
      case deploy:
        return '<small>Formes / Deployments</small><h3>Deployments</h3><div class="repo-row"><span>Production</span> ↗</div><div class="repo-row">Preview</div><div class="repo-row">Development</div>';
      case deploy + '/production':
        return '<small>Formes / Production</small><h3>Production</h3><div class="repo-row">✓　Build</div><div class="repo-row">✓　Deploy</div><div class="repo-row"><b>Published · formes.example</b></div>';
      case coast:
        return (
          '<div class="coast"><small>Field Notes</small><h3>' +
          t('Two days on the coast', 'Deux jours sur la côte') +
          '</h3></div>'
        );
    }
  }

  function render() {
    const [, , url, description] = sequence[index];
    $('#sample-url').textContent = url;
    const surface = $('#sample-page');
    surface.innerHTML = page(url);
    surface.dataset.state = ['opened', 'inspect', 'clicked', 'result'][index];
    $('#cli-status').textContent = description;
    [...$('#steps').children].forEach((row, i) => {
      row.setAttribute('aria-current', i === index ? 'step' : 'false');
      row.lastElementChild.setAttribute('aria-hidden', i > index);
    });
    circaMotion.command(surface,$('#steps [aria-current=step]'),playing);
    $('#counter').textContent = index + 1 + ' / ' + sequence.length;
    step.disabled = index === sequence.length - 1;
    if (step.disabled) playing = false;
    schedule();
  }

  // Read one line at a time. Leave the final state on screen until replay.
  function schedule() {
    clearTimeout(timer);
    play.textContent = playing ? 'Pause' : step.disabled ? t('Replay', 'Rejouer') : t('Play', 'Lire');
    for(const animation of $('#sample-page').getAnimations({subtree:true})){
      if (playing && visible && !document.hidden) animation.play();
      else if(animation.playState==='running')animation.pause();
    }
    if (playing && visible && !document.hidden) {
      timer = setTimeout(() => {
        index++;
        render();
      }, 2300);
    }
  }
  function seek(i) {
    playing = false;
    index = i;
    render();
  }
  play.onclick = () => {
    if (step.disabled) index = 0;
    playing = !playing;
    render();
  };
  step.onclick = () => seek(index + 1);
  choices('#cli-demo .choices', (i) => {
    if (step.disabled) playing = !motion.matches;
    sequence = scenarios[i];
    index = 0;
    $('#steps').replaceChildren(
      ...sequence.map(([command, output], pos) => {
        const row = document.createElement('button');
        row.type = 'button';
        row.textContent = '$ ' + command;
        const result = document.createElement('span');
        result.textContent = output;
        row.append(result);
        row.onclick = () => seek(pos);
        return row;
      }),
    );
    render();
  });
  cli.hidden = false;
  const observer = new IntersectionObserver(
    ([entry]) => {
      visible = entry.isIntersecting;
      schedule();
    },
    { rootMargin: '-15% 0px' },
  );
  observer.observe($('.workbench'));
  document.addEventListener('visibilitychange', schedule);
  motion.addEventListener('change', () => {
    if (motion.matches) seek(index);
  });

  const providers = [
    t('Sign in to Codex with your ChatGPT account.', 'Connectez-vous à Codex avec votre compte ChatGPT.'),
    t(
      'Sign in to Claude Code with your Claude account.',
      'Connectez-vous à Claude Code avec votre compte Claude.',
    ),
    t(
      'Use Apple’s on-device model on a supported Mac.',
      'Utilisez le modèle local d’Apple sur un Mac compatible.',
    ),
  ];
  const examples = [
    {
      title: 'circabrowser.com/changelog/0.76.0',
      source:
        '<small>Circa　/　0.76.0</small><h3>' +
        t('Control Circa from the terminal', 'Pilotez Circa depuis le terminal') +
        '</h3><p>' +
        t(
          'Open, read and capture tabs in your Spaces with the circa command. Use Stop in the window to end a session.',
          'Ouvrez, lisez et capturez les onglets de vos espaces avec la commande circa. Cliquez sur Arrêter dans la fenêtre pour couper le contrôle.',
        ) +
        '</p><p>Chromium 160.0.8195.39</p>',
      link: 'changelog/0.76.0/',
      action: t('Read the release notes', 'Voir les notes de version'),
      question: t('What changed in this release?', 'Quoi de neuf dans cette version ?'),
      answer: t(
        'Circa 0.76 adds a CLI for you and your agents. Enable it in Advanced settings to work with tabs where you’re already signed in. This release also updates Chromium to version 160.',
        'La version 0.76 ajoute un CLI pour vous et vos agents. Activez-le dans les réglages avancés pour agir sur les onglets où vous êtes déjà connecté. Chromium passe aussi à la version 160.',
      ),
    },
    {
      title: t('2 tabs · Split View + Peek', '2 onglets · Split View + Peek'),
      source:
        '<div class="compare"><div><small>01 / Split View</small><div class="split-illustration"></div></div><div><small>02 / Peek</small><div class="peek-illustration"></div></div></div>',
      link: '#gestures',
      action: t('Explore both features', 'Découvrir les deux fonctions'),
      question: t(
        'Compare these tabs. Which feature should I use to check a link?',
        'Compare ces onglets. Quelle fonction choisir pour vérifier un lien ?',
      ),
      answer: t(
        'Use Peek for a quick check. Shift-click the link, then close the preview to return to the same line. Choose Split View if you want to keep both pages visible while you work.',
        'Pour un coup d’œil, faites Maj-clic sur le lien avec Peek. Fermez l’aperçu pour retrouver votre ligne. Si vous devez garder les deux pages sous les yeux, choisissez Split View.',
      ),
    },
    {
      title: 'formes.example/motion',
      source:
        '<small>✳　Formes　/　03</small><h3>' +
        t('Bézier curves', 'Courbes de Bézier') +
        '</h3><div class="code-example"><code>.cover {<br>　transition: opacity 300ms<br>　　cubic-bezier(0.42, 0, 0.58, 1);<br>}</code></div>',
      link: '#spaces',
      action: t('Try the curve editor', 'Essayer l’éditeur de courbe'),
      question: t('Explain this CSS in plain English.', 'Explique-moi ce CSS simplement.'),
      answer: t(
        'When the cover’s opacity changes, it fades over 300 milliseconds. The curve sets the pace. The fade starts slowly, speeds up in the middle and slows down again at the end.',
        'Quand l’opacité de la couverture change, le fondu dure 300 millisecondes. La courbe donne le rythme. Le fondu démarre doucement, accélère au milieu puis ralentit à la fin.',
      ),
    },
  ];

  choices('#ai-demo .choices', (i) => {
    const provider = $('#ai-demo .choices').children[i];
    $('#provider').replaceChildren(provider.firstElementChild.cloneNode(), provider.textContent);
    $('#setup').textContent = providers[i];
    circaMotion.answer();
  });
  choices('#prompts', (i) => {
    const entry = examples[i];
    $('#context-title').textContent = entry.title;
    const source = $('#context');
    source.innerHTML = entry.source;
    const link = document.createElement('a');
    link.href = entry.link;
    link.textContent = entry.action + ' →';
    source.append(link);
    $('#question').textContent = entry.question;
    $('#answer').textContent = entry.answer;
    circaMotion.answer();
  });
  $('#ai-demo').hidden = false;
})();
