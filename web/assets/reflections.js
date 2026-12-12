(() => {
  // Both wordmarks follow the same circle as the sky, including on portrait screens.
  function alignSun(root) {
    const logo = root.querySelector('.word');
    function measure() {
      const frame = root.getBoundingClientRect();
      const mark = logo.getBoundingClientRect();
      const x = frame.width * 0.728;
      const y = Math.min(frame.height * 0.443, frame.height * 0.5 - frame.width * 0.032);
      const radius = (Math.hypot(frame.width, frame.height) * 1.07) / Math.SQRT2;
      logo.style.setProperty('--x', frame.left + x - mark.left + 'px');
      logo.style.setProperty('--y', frame.top + y - mark.top + 'px');
      logo.style.setProperty('--radius', radius + 'px');
    }
    measure();
    const observer = new ResizeObserver(measure);
    observer.observe(root);
    observer.observe(logo);
  }

  // The page moves normally. Keep the painting on screen while the live
  // browser settles below it, then register its edges with the content pane.
  function passage(shore, motion) {
    const bay = shore.querySelector('.bay'),
      demo = document.querySelector('.demo'),
      browser = demo.querySelector('.browser'),
      pane = demo.querySelector('.sheet');
    const range = (x, a, b) => Math.max(0, Math.min(1, (x - a) / (b - a)));
    const smooth = (x) => x * x * (3 - 2 * x);
    let height = 0,
      width = 0,
      box,
      previous = -1,
      queued = false;
    const state = { progress: 0 };
    function layout() {
      const rect = shore.getBoundingClientRect();
      height = rect.height;
      width = rect.width;
      // Measure the destination at its resting size, independent of any camera transform.
      demo.style.transform = '';
      const dest = pane.getBoundingClientRect();
      const bounds = demo.getBoundingClientRect();
      demo.style.transformOrigin = dest.left - bounds.left + 'px ' + (dest.top - bounds.top) + 'px';
      box = {
        x: dest.left,
        y: dest.top - rect.bottom,
        w: dest.width,
        h: dest.height,
        r: parseFloat(getComputedStyle(pane).borderRadius),
      };
      previous = -1;
      paint();
    }
    function paint() {
      queued = false;
      const top = Math.max(0, scrollY);
      const enabled = !motion.matches && !demo.hidden && !browser.matches('.expanded,.minimized');
      const p = enabled ? Math.min(1, top / height) : 1;
      if (p === previous) return;
      previous = state.progress = p;
      shore.style.setProperty('--drift', Math.min(p, 0.44) * height + 'px');
      shore.classList.toggle('voyage', enabled);
      shore.classList.toggle('passed', p > 0.47);
      const crossing = enabled && p < 1;
      demo.classList.toggle('crossing', crossing && p < 0.89);

      if (!crossing) {
        bay.removeAttribute('style');
        bay.hidden = enabled;
        demo.style.transform = '';
        return;
      }
      bay.hidden = false;
      const dock = smooth(range(p, 0.44, 1));
      // The lens and the pane share the same origin and perspective matrix.
      // Keep the landscape's own aspect ratio while revealing the frame around it.
      const x = box.x * dock;
      const y = top + box.y * dock;
      const w = width + (box.w - width) * dock;
      const h = height + (box.h - height) * dock;
      const camera = ' perspective(2200px) rotateX(' + -3 * Math.sin(Math.PI * dock) + 'deg)';
      bay.style.cssText =
        'width:' +
        w +
        'px;height:' +
        h +
        'px;transform:translate3d(' +
        x +
        'px,' +
        y +
        'px,0)' +
        camera +
        ';border-radius:' +
        box.r * dock +
        'px;opacity:' +
        (1 - smooth(range(p, 0.905, 1)));
      demo.style.transform =
        'translate3d(' +
        (x - box.x) +
        'px,' +
        (y - height - box.y) +
        'px,0)' +
        camera +
        ' scale(' +
        w / box.w +
        ',' +
        h / box.h +
        ')';
    }
    function queue() {
      if (!queued) {
        queued = true;
        requestAnimationFrame(paint);
      }
    }
    demo.addEventListener('focusin', () => {
      if (demo.classList.contains('crossing')) document.querySelector('#spaces').scrollIntoView();
    });
    const resize = new ResizeObserver(layout);
    for (const el of [shore, pane, demo]) resize.observe(el);
    addEventListener('scroll', queue, { passive: true });
    addEventListener('pageshow', layout);
    motion.addEventListener('change', layout);
    layout();
    return state;
  }

  // Original ripple paths, masks and birds from the coastal motion study.
  function reflect(root) {
    const motion = window.matchMedia('(prefers-reduced-motion: reduce)');
    const canvas = root.querySelector('canvas'),
      C = canvas.getContext('2d');
    if (!C) return;
    const journey = passage(root, motion);
    const { abs, sin, cos, min, max, pow, PI } = Math,
      TAU = 2 * PI,
      navy = '#0C2B52';
    const clamp = (v, l = 0, h = 1) => max(l, min(h, v));
    const mix = (a, b, u) => a + (b - a) * u;
    function rand(seed) {
      return () => (seed = (Math.imul(seed, 1664525) + 1013904223) >>> 0) / 4294967296;
    }
    function local(fn) {
      C.save();
      fn();
      C.restore();
    }
    function alpha(v, fn) {
      if (v <= 0.0001) return;
      C.save();
      C.globalAlpha *= clamp(v);
      fn();
      C.restore();
    }
    function group(x, y, z, fn) {
      if (z < 0.0001) return;
      C.save();
      C.translate(x, y);
      C.scale(z, z);
      fn();
      C.restore();
    }

    function ellipse(x, y, rx, ry, col) {
      if (rx <= 0 || ry <= 0) return;
      C.beginPath();
      C.ellipse(x, y, rx, ry, 0, 0, TAU);
      C.fillStyle = col;
      C.fill();
    }
    const paths = new Map();
    function path(d) {
      if (typeof d !== 'string') return d;
      if (!paths.has(d)) paths.set(d, new Path2D(d));
      return paths.get(d);
    }

    const rr = rand(7082);
    const drops = Array.from({ length: 1040 }, () => [rr(), rr(), rr(), rr(), rr(), rr()]);
    const glitter = Array.from({ length: 215 }, () => [rr(), rr(), rr(), rr(), rr()]);
    const stars = Array.from({ length: 98 }, () => [rr() * 1440, rr() * 476, rr(), rr() * TAU]);

    function seabirds(t, fade = 1, dx = 0, dy = 0) {
      if (fade < 0.005) return;
      const birds = [
        [0, 0, 1.04, 0],
        [-45, -23, 0.86, 0.4],
        [-84, -9, 0.7, 1.2],
        [-121, -25, 0.56, 2],
        [-60, 20, 0.6, 3.8],
      ];
      for (let [x0, y0, z, k] of birds) {
        const w = t * (3.52 + k * 0.11) + k * 5;
        const a = sin(w) * 0.5 + 0.5,
          glide = clamp(1.3 * sin(t * 0.71 + k * 1.6) + 0.39);
        const height = mix(6.7, 11 * a - 3, glide);
        const x = dx + x0 + t * 80 + 6 * sin(0.64 * t + k),
          y = dy + y0 + sin(0.83 * t + k) * 5 - 8 * sin(t * 0.35 + 0.5) + height * 0.22;
        if (x > 1510 || x < -40) continue;
        alpha(0.82 * fade, () =>
          group(x, y, z, () => {
            C.rotate(-0.07 + sin(w * 0.3) * 0.09);
            C.beginPath();
            C.moveTo(-14, -height);
            C.quadraticCurveTo(-8, -height - 2, 0, -1);
            C.quadraticCurveTo(7, -height - 2, 14, -height + 1);
            C.quadraticCurveTo(7, -height + 0.3, 1.4, 1.6);
            C.quadraticCurveTo(-0.5, 2.4, -1.7, 1.5);
            C.quadraticCurveTo(-8, -height + 0.5, -14, -height);
            C.fillStyle = '#153756';
            C.fill();
          })
        );
      }
    }
    function specks(t, opacity) {
      if (opacity <= 0) return;
      const a = C.globalAlpha;
      C.fillStyle = '#FFF0D6';
      for (const [x, y, z, offset] of stars) {
        C.globalAlpha = a * opacity * (0.33 + 0.36 * z + 0.16 * sin(0.88 * t + offset));
        C.beginPath();
        const radius = 0.4 + 0.82 * z;
        C.ellipse(x, y, radius, radius, 0, 0, TAU);
        C.fill();
      }
      C.globalAlpha = a;
    }
    function sparkle(t, horizon, x0, haze, amplitude = 1, narrow = 1) {
      const start = C.globalAlpha;
      const warm = ['#FFF4DB', '#FFE0A6', '#FFD692'][haze];
      C.fillStyle = warm;
      for (const [u, v, w, q, s] of glitter) {
        const k = u * u,
          y = horizon + 3 + k * 200 + sin(t * 0.98 + s * 55) * (0.25 + k * 2.7);
        const d = cos(t * 1.97 + w * TAU + k * 13) * 0.5 + 0.5;
        const spread = (32 + k * 112) * narrow;
        const length = (2 + q * q * 38) * (0.52 + k * 1.5) * d;
        let pulse = pow(d, 1.4) * (1 - k * 0.84) * (1 - abs(v - 0.5) * 0.8);
        if (length < 0.47 || pulse < 0.025) continue;
        const x = x0 + (v - 0.5) * spread * 2 + sin(t * 0.7 + u * 52 + s) * spread * 0.22;
        C.globalAlpha = clamp(start * amplitude * pulse);
        const th = (0.44 + s * 0.9 + k * 0.95) * d;
        C.beginPath();
        C.moveTo(x - length, y);
        C.lineTo(x - length * 0.18, y - th);
        C.lineTo(x + length * 0.31, y - th * 0.58);
        C.lineTo(x + length, y);
        C.lineTo(x + length * 0.27, y + th * 0.65);
        C.lineTo(x - length * 0.32, y + th * 0.58);
        C.closePath();
        C.fill();
      }
      C.globalAlpha = start;
    }

    const seaMasks = [
      'M 670 550 L 876 530 L 1441 523 L 1441 811 L 1087 811 Q 630 740 390 692 Q 191 656 142 626 Q 132 609 280 582 Q 411 560 670 550 Z',
      'M 605 652 L 628 588 L 1120 574 L 1440 573 L 1440 810 L 1080 810 Q 680 751 321 675 L 605 652Z',
      'M 0 572 L 763 577 L 1135 585 L 1160 596 L 1320 609 L 1402 628 L 1280 670 L 1120 705 L 677 771 L 327 810 L 0 810 Z',
    ];
    const tri = (a, b, c, h) => [a, b, c][h];
    const fill = (d, col) => {
      C.fillStyle = col;
      C.fill(path(d));
    };
    const line = (d, col, w) => {
      C.strokeStyle = col;
      C.lineWidth = w;
      C.stroke(path(d));
    };
    function lensWave(x, y, w, stroke, col, amp = 1) {
      C.beginPath();
      C.moveTo(x - w, y);
      C.bezierCurveTo(x - w * 0.4, y - amp, x + w * 0.25, y + amp * 0.8, x + w, y);
      C.lineWidth = stroke;
      C.strokeStyle = col;
      C.stroke();
    }
    function sail(t, x, base, z, light = 0) {
      if (x < -100 || x > 1550 || z < 0.01) return;
      const lift = sin(t * 2.13) * 1.65 + sin(3.92 * t) * 0.46,
        angle = 0.043 * sin(t * 1.56) + 0.009 * cos(t * 4.11);
      const cloth = tri('#FFF6DF', '#FFE8BB', '#A7BDD5', light);
      const sec = tri('#EFE0BA', '#EFB390', '#7190B4', light);
      const hull = tri('#102C50', '#25344C', '#071B39', light);
      const wind = sin(t * 2.3) * 1.02;
      group(x, base + lift * z, z, () => {
        for (let i = 0; i < 8; i++) {
          let ph = (t * 0.5 + i / 8) % 1;
          alpha((1 - ph) * 0.64, () =>
            lensWave(-17 - 124 * ph, 1 + ph * ph * (i % 2 ? 7 : -5), 16 + 22 * ph, 1.25, cloth, 1)
          );
        }
        // Broken reflection of the mast and the sail receding across the water.
        for (let i = 0; i < 22; i++) {
          const q = i / 22;
          let sh = sin(t * 2.9 + q * 27) + 0.56 * sin(q * 63 + t * 2);
          let span = max(0.4, (1 - q) * 23 * (0.66 + 0.23 * sh));
          alpha((1 - q) * 0.44, () =>
            lensWave(sh * (2 + 10 * q) - q * 3, 6 + q * 69, span, 1.1 + q * 0.44, i < 2 ? hull : cloth, 1)
          );
        }
        local(() => {
          C.rotate(angle);
          line('M-3 -86V-4', hull, 1.55);
          C.beginPath();
          C.moveTo(-6, -80);
          C.bezierCurveTo(-10, -50, -38 - wind * 1.4, -23, -29, -10);
          C.quadraticCurveTo(-17, -8, -6, -12);
          C.closePath();
          C.fillStyle = cloth;
          C.fill();
          C.beginPath();
          C.moveTo(0, -71);
          C.bezierCurveTo(12 + wind, -47, 27, -23, 27, -13);
          C.lineTo(1, -11);
          C.closePath();
          C.fillStyle = sec;
          C.fill();
          C.beginPath();
          C.moveTo(-3, -86);
          C.quadraticCurveTo(-12, -88 + wind * 1.4, -20, -83 + wind * 2);
          C.lineTo(-3, -81);
          C.closePath();
          C.fillStyle = '#FB5B24';
          C.fill();
          fill('M-35-7 Q-5-3 36-8 Q30 3 19 3 L-21 3Q-29 3-35-7Z', hull);
          line('M-30-6Q-2-3 31-7', cloth, 1.1);
        });
        alpha(0.86, () => lensWave(28, 2, 17, 0.95, '#FFEACE', 1.2));
      });
    }
    // The solar disc and grain come from the selected print. Cover its original
    // position with a feathered strip of adjacent sky sampled at the same altitude.
    const skies = ['day', 'dusk', 'night'].map((s) => root.querySelector('.' + s));
    let cachedSky,
      patch,
      changingUntil = 0;
    // Do not cover the circular sky transition with a disc from the next print.
    new MutationObserver(() => {
      changingUntil = performance.now() + 1850;
    }).observe(document.documentElement, { attributes: true, attributeFilter: ['data-sky'] });
    function skyPatch(img) {
      if (img === cachedSky) return patch;
      cachedSky = img;
      patch = document.createElement('canvas');
      patch.width = patch.height = 192;
      const c = patch.getContext('2d');
      c.drawImage(img, -790, -263, 1440, 810);
      const edge = c.createRadialGradient(96, 96, 68, 96, 96, 94);
      edge.addColorStop(0, 'black');
      edge.addColorStop(1, 'transparent');
      c.globalCompositeOperation = 'destination-in';
      c.fillStyle = edge;
      c.fillRect(0, 0, 192, 192);
      return patch;
    }
    function coast(j, t, p) {
      const img = skies[j];
      const travel = performance.now() < changingUntil ? 0 : sin(PI * p) ** 2;
      const x = 1048 - 66 * travel,
        y = 359 + [127, 169, 132][j] * travel;
      if (img.complete && img.naturalWidth && travel > 0.0001) {
        C.drawImage(skyPatch(img), 952, 263);
        // Tuck the moving disc behind the distant headland.
        local(() => {
          C.clip(
            path(
              [
                'M750 0H1200V485L1115 494L1075 497L1055 499L1035 502L1015 499L995 501L975 499L955 502L915 497L895 499L875 501L750 507Z',
                'M750 0H1200V565L900 565L750 564Z',
                'M750 0H1200V512L1075 508L1055 504L1035 502L1015 501L995 498L975 499L955 501L935 500L915 499L895 496L875 496L750 524Z',
              ][j]
            )
          );
          C.beginPath();
          C.ellipse(x, y, 63.4, 63.4, 0, 0, TAU);
          C.clip();
          C.drawImage(img, x - 1048, y - 359, 1440, 810);
        });
      }
      // Depth is measured from the camera along the water plane. Nearby
      // crests travel farther and their reflections widen towards the viewer.
      const horizon = [525, 566, 576][j];
      local(() => {
        C.clip(path(seaMasks[j]));
        const a = C.globalAlpha;
        for (let i = 0; i < 320; i++) {
          const [u, v, w, q, s] = drops[i],
            z = v * v;
          const near = 1 / (1 - travel * 0.28 * z);
          const arg = t * (0.96 + w * 0.81) + v * 78 + u * 5 - 7 * travel * z;
          C.globalAlpha = a * (0.065 + 0.075 * s + 0.07 * travel) * (0.5 + 0.5 * sin(arg));
          ellipse(
            720 + (1440 * u - 720) * near + cos(arg * 0.83) * z * 22,
            horizon + 4 + z * 261 * near + sin(arg) * (1.6 + travel * z * 3),
            near * (0.43 + z) * (20 + q * 61) * (0.91 + 0.08 * sin(arg)),
            (0.25 + w * 0.81 + 0.56 * z) * near,
            i % 3 === 0 ? navy : '#FFF6DF'
          );
        }
        C.globalAlpha = a;
        sparkle(t + travel, horizon + 15, x, j, 1 + travel * 0.65, 1 + travel * 0.2);
        if (travel > 0.01) alpha(travel, () => sparkle(t + 4, horizon + 4, x, j, 1.3, 0.52));
      });
      if (j === 2) specks(t, 0.84);
      else seabirds((t + 4 * p) % 43, j === 0 ? 0.77 : 0.5, -65, 156);
      if (travel < 0.001) return;
      // Keep the printed shoreline intact throughout the crossing.
      const right = j === 2;
      const distance = 1 - 0.28 * travel;
      const portrait = root.clientWidth < root.clientHeight;
      const bx = portrait ? 797 + 300 * p : (right ? 674 : 560) + 520 * p;
      const by = horizon + (67 + 13 * sin(PI * p)) / distance;
      alpha(Math.min(1, travel * 2.7), () => sail(t + 2.7 * p, bx, by, 0.72 / distance, j));
    }

    let visible = false,
      job = 0,
      tick = 0,
      elapsed = 0,
      lastPosition = -1;
    function frame(now) {
      if (!visible || motion.matches || document.hidden) {
        job = 0;
        return;
      }
      if (!tick || now - tick >= 39 || lastPosition !== journey.progress) {
        if (tick) elapsed += Math.min(0.1, (now - tick) / 1000);
        tick = now;
        C.clearRect(0, 0, 1440, 810);
        lastPosition = journey.progress;
        coast({ day: 0, dusk: 1, night: 2 }[document.documentElement.dataset.sky], elapsed, lastPosition);
      }
      job = requestAnimationFrame(frame);
    }
    function update() {
      cancelAnimationFrame(job);
      tick = 0;
      if (motion.matches) C.clearRect(0, 0, 1440, 810);
      if (visible && !motion.matches && !document.hidden) job = requestAnimationFrame(frame);
    }
    if ('IntersectionObserver' in window) {
      const observer = new IntersectionObserver(([entry]) => {
        visible = entry.isIntersecting;
        update();
      });
      observer.observe(canvas);
    } else {
      visible = true;
      update();
    }
    document.addEventListener('visibilitychange', update);
    motion.addEventListener('change', update);
  }

  const shore = document.querySelector('.shore');
  alignSun(shore);
  reflect(shore);
  requestAnimationFrame(() => requestAnimationFrame(() => shore.classList.add('running')));
})();
