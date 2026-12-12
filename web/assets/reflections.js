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

  // Original ripple paths, masks and birds from the coastal motion study.
  function reflect(root) {
    const motion = window.matchMedia('(prefers-reduced-motion: reduce)');
    const canvas = root.querySelector('canvas'),
      C = canvas.getContext('2d');
    if (!C) return;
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
          }),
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
    function highlight(j, t) {
      local(() => {
        C.clip(path(seaMasks[j]));
        let h = [525, 566, 576][j];
        const a = C.globalAlpha;
        for (let i = 0; i < 320; i++) {
          let [u, v, w, q, s] = drops[i],
            z = v * v;
          const arg = t * (0.96 + w * 0.81) + v * 78 + u * 5;
          C.globalAlpha = a * (0.065 + 0.075 * s) * (0.5 + 0.5 * sin(arg));
          ellipse(
            1440 * u + cos(arg * 0.83) * z * 22,
            h + 4 + z * 261 + sin(arg) * 1.6,
            (0.43 + z) * (20 + q * 61) * (0.91 + 0.08 * sin(arg)),
            0.25 + w * 0.81 + 0.56 * z,
            i % 3 === 0 ? navy : '#FFF6DF',
          );
        }
        C.globalAlpha = a;
        sparkle(t, h + 15, 1048, j, j === 2 ? 0.99 : 1.04, j === 2 ? 0.96 : 1.18);
      });
      if (j === 2) specks(t, 0.84);
      else seabirds(t % 43, j === 0 ? 0.77 : 0.5, -65, 156);
    }

    let visible = false,
      job = 0,
      tick = 0,
      elapsed = 0;
    function frame(now) {
      if (!visible || motion.matches || document.hidden) {
        job = 0;
        return;
      }
      if (!tick || now - tick >= 39) {
        if (tick) elapsed += Math.min(0.1, (now - tick) / 1000);
        tick = now;
        C.clearRect(0, 0, 1440, 810);
        highlight({ day: 0, dusk: 1, night: 2 }[document.documentElement.dataset.sky], elapsed);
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
      observer.observe(root);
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
