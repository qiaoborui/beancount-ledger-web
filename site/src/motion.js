// Motion the page can live without: everything is readable with this file
// missing or with reduced motion on. Styles for it are at the end of style.css.
{
  const calm = matchMedia('(prefers-reduced-motion: reduce)');
  const say = document.querySelector('.say');
  const choices = [...say.querySelectorAll('input')];

  // The sentence types itself, then the entry's rows follow (style.css does
  // the timing from --i). The whole sentence stays there for screen readers.
  for (const quote of say.querySelectorAll('blockquote')) {
    const text = quote.textContent;
    const typed = document.createElement('span');
    typed.setAttribute('aria-hidden', 'true');
    // Whole words, so an English word never breaks across two lines.
    let i = 0;
    for (const word of text.split(/(?<=\s)/)) {
      const box = document.createElement('span');
      if (/^[\x20-\x7e]+$/.test(word)) box.className = 'word';
      for (const letter of word) {
        const span = document.createElement('i');
        span.textContent = letter;
        span.style.setProperty('--i', i++);
        box.append(span);
      }
      typed.append(box);
    }
    const spoken = document.createElement('span');
    spoken.className = 'spoken';
    spoken.textContent = text;
    quote.replaceChildren(spoken, typed);
    quote.closest('.entry').style.setProperty('--typed', i);
  }

  // Moves on to the next sentence by itself until someone picks one.
  let timer;
  const stop = () => { clearInterval(timer); timer = undefined; };
  let picked = false;
  say.addEventListener('pointerdown', () => { picked = true; stop(); });
  say.addEventListener('keydown', () => { picked = true; stop(); });
  const next = () => {
    const now = choices.findIndex((choice) => choice.checked);
    choices[(now + 1) % choices.length].checked = true;
  };
  new IntersectionObserver(([entry]) => {
    if (calm.matches) return;
    if (entry.isIntersecting) say.classList.add('play');
    stop();
    if (entry.isIntersecting && !picked) timer = setInterval(next, 8000);
  }, { threshold: 0.45 }).observe(say);

  // Clips play only while on screen; with reduced motion the poster stays.
  const clips = new IntersectionObserver((entries) => {
    for (const { target, isIntersecting } of entries) {
      if (isIntersecting && !calm.matches) target.play().catch(() => {});
      else target.pause();
    }
  }, { threshold: 0.3 });
  document.querySelectorAll('video[loop]').forEach((video) => clips.observe(video));

  // The film waits for a tap: its own button first, the browser's controls after.
  const film = document.querySelector('.film');
  if (film) {
    const button = film.querySelector('button');
    const videos = [...film.querySelectorAll('video')];
    const play = () => {
      const video = videos.find((candidate) => candidate.offsetWidth);
      button.hidden = true;
      video.controls = true;
      video.scrollIntoView({ block: 'center', behavior: calm.matches ? 'auto' : 'smooth' });
      video.play().catch(() => {});
    };
    for (const video of videos) video.controls = false;
    button.hidden = false;
    button.addEventListener('click', play);
    document.querySelector('a[href="#film"]').addEventListener('click', (event) => { event.preventDefault(); play(); });
    // Scrolling away stops it, and so does turning the phone, which swaps the cut.
    const seen = new IntersectionObserver((entries) => {
      for (const { target, isIntersecting } of entries) if (!isIntersecting) target.pause();
    });
    for (const video of videos) seen.observe(video);
  }
}

// Scenes: scrolling drives the promo film's moves. Each has a tall section with
// a pinned screen inside; see "Scenes" in style.css for how they look at rest.
if (document.documentElement.classList.contains('motion')) {
  const clamp = (x) => Math.min(1, Math.max(0, x));
  const ease = (x) => x * x * x * (x * (x * 6 - 15) + 10);
  // 0 before `from`, 1 after `to`, eased between.
  const during = (p, from, to) => ease(clamp((p - from) / (to - from)));
  const mix = (a, b, k) => a + (b - a) * k;

  // The logo as points around its middle, one unit wide.
  const mark = document.querySelector('.brand .mark');
  const outline = mark.querySelector('path');
  const turn = outline.transform.baseVal.consolidate().matrix;
  const count = 240;
  const length = outline.getTotalLength();
  let bean = Array.from({ length: count }, (_, i) => outline.getPointAtLength(length * i / count).matrixTransform(turn));
  const xs = bean.map((q) => q.x), ys = bean.map((q) => q.y);
  const [left, top] = [Math.min(...xs), Math.min(...ys)];
  const [wide, high] = [Math.max(...xs) - left, Math.max(...ys) - top];
  bean = bean.map((q) => [(q.x - left - wide / 2) / wide, (q.y - top - high / 2) / wide]);

  // The point deepest inside the bean, and how deep: grown around it, the bean
  // covers any screen.
  let deep = [0, 0, 0];
  for (let x = -.45; x < .45; x += .02) for (let y = -.4; y < .4; y += .02) {
    const inside = bean.reduce((odd, [ax, ay], i) => {
      const [bx, by] = bean[(i + 1) % count];
      return (ay > y) !== (by > y) && x < (bx - ax) * (y - ay) / (by - ay) + ax ? !odd : odd;
    }, false);
    const near = inside ? Math.min(...bean.map(([ax, ay]) => Math.hypot(ax - x, ay - y))) : 0;
    if (near > deep[2]) deep = [x, y, near];
  }
  const polygon = (points) => `polygon(${points.map(([x, y]) => `${x.toFixed(1)}px ${y.toFixed(1)}px`).join()})`;
  const beanAt = (x, y, size) => bean.map(([bx, by]) => [x + bx * size, y + by * size]);
  // A black box w × h closing into a bean at (x, y), k from 0 to 1. Returns how
  // big the bean is and where its deepest point is, so words can stay inside.
  const close = (box, w, h, x, y, size, k) => {
    if (k <= 0) { box.style.clipPath = ''; return { now: Infinity, x: w / 2, y: h / 2 }; }
    const full = Math.hypot(w, h) / 2 / deep[2] * 1.04;
    const now = full * (size / full) ** k;
    const e = clamp((1 - now / full) / (1 - size / full));
    const [cx, cy] = [mix(w / 2 - deep[0] * now, x, e), mix(h / 2 - deep[1] * now, y, e)];
    box.style.clipPath = polygon(beanAt(cx, cy, now));
    return { now, x: cx + deep[0] * now, y: cy + deep[1] * now };
  };

  // Points around a rounded rectangle, paired with the bean's so that one turns
  // into the other without twisting.
  const card = (x, y, w, h, r) => {
    const sides = [[w - 2 * r, 0], [h - 2 * r, 1], [w - 2 * r, 2], [h - 2 * r, 3]];
    const corner = Math.PI * r / 2;
    const around = 2 * (w + h - 4 * r) + 4 * corner;
    return Array.from({ length: count }, (_, i) => {
      let d = around * i / count;
      for (const [side, n] of sides) {
        const [ox, oy] = [[x + r, y], [x + w, y + r], [x + w - r, y + h], [x, y + h - r]][n];
        const [dx, dy] = [[1, 0], [0, 1], [-1, 0], [0, -1]][n];
        if (d <= side) return [ox + dx * d, oy + dy * d];
        d -= side;
        if (d <= corner) {
          const a = d / r;
          const [ex, ey] = [ox + dx * side, oy + dy * side];
          return [ex + dx * r * Math.sin(a) - dy * r * (1 - Math.cos(a)), ey + dy * r * Math.sin(a) + dx * r * (1 - Math.cos(a))];
        }
        d -= corner;
      }
      return [x + r, y];
    });
  };
  const area = (points) => points.reduce((sum, [x, y], i) => { const [u, v] = points[(i + 1) % count]; return sum + x * v - u * y; }, 0);
  const middle = (points) => [0, 1].map((axis) => points.reduce((sum, q) => sum + q[axis], 0) / count);
  const pair = (from, to) => {
    if (Math.sign(area(from)) !== Math.sign(area(to))) to = [...to].reverse();
    const [a, b] = [middle(from), middle(to)];
    // The bean stands up as it grows, so its long axis meets the phone's.
    const tilt = -.9;
    const stood = from.map(([x, y]) => { const [u, v] = [x - a[0], y - a[1]]; return [u * Math.cos(tilt) - v * Math.sin(tilt), u * Math.sin(tilt) + v * Math.cos(tilt)]; });
    const size = Math.max(...to.map(([, y]) => Math.abs(y - b[1]))) / Math.max(...stood.map(([, y]) => Math.abs(y)));
    let best = Infinity, shift = 0;
    for (let s = 0; s < count; s++) {
      let far = 0;
      for (let i = 0; i < count; i += 6) { const q = to[(i + s) % count]; far += (stood[i][0] * size - q[0] + b[0]) ** 2 + (stood[i][1] * size - q[1] + b[1]) ** 2; }
      if (far < best) { best = far; shift = s; }
    }
    return { at: (k) => {
      const angle = tilt * k, scale = size ** k, shape = k * k;
      const [mx, my] = [mix(a[0], b[0], k), mix(a[1], b[1], k)];
      return from.map(([x, y], i) => {
        const [u, v] = [(x - a[0]) * scale, (y - a[1]) * scale];
        const q = to[(i + shift) % count];
        return [mx + mix(u * Math.cos(angle) - v * Math.sin(angle), q[0] - b[0], shape), my + mix(u * Math.sin(angle) + v * Math.cos(angle), q[1] - b[1], shape)];
      });
    } };
  };

  // Where things sit in the pin, untouched by transforms.
  const place = (node, pin) => {
    let x = 0, y = 0;
    for (let n = node; n && n !== pin; n = n.offsetParent) { x += n.offsetLeft; y += n.offsetTop; }
    return { x, y, w: node.offsetWidth, h: node.offsetHeight };
  };

  // A piece of the app leaves the screen, grows past the phone, and goes back.
  const lifter = (pin, node, from, to, aim) => {
    const hole = node.previousElementSibling;
    const at = place(node, pin);
    const size = Math.max(1.06, Math.min(pin.clientWidth * .95, 800, (pin.clientHeight - aim.top) * .86 / at.h * at.w) / at.w);
    const dx = pin.clientWidth / 2 - at.x - at.w / 2;
    const dy = mix(aim.top, pin.clientHeight, .5) - at.y - at.h / 2;
    const span = to - from;
    return (p) => {
      const up = during(p, from, from + span * .32) - during(p, to - span * .28, to);
      const on = p > from && p < to;
      node.style.opacity = on ? clamp((p - from) / span * 14) : 0;
      node.style.transform = `translate(${dx * up}px, ${dy * up}px) scale(${mix(1, size, up)})`;
      node.style.boxShadow = `0 ${10 * up}px ${30 * up}px rgb(0 0 0 / ${.13 * up})`;
      node.style.setProperty('--grow', during(p, from + span * .12, from + span * .5));
      hole.style.visibility = p < to ? 'visible' : 'hidden';
    };
  };

  const scenes = {
    answer(pin) {
      const phone = pin.querySelector('.phone'), blob = pin.querySelector('.blob'), head = pin.querySelector('.title');
      const at = place(phone, pin);
      const w = pin.clientWidth;
      const size = Math.min(170, w * .3);
      const start = beanAt(w / 2, pin.clientHeight * .5, size);
      const shape = pair(start, card(at.x, at.y, at.w, at.h, 50));
      const aim = { top: at.y };
      const lifts = [['.pair', .25, .48], ['.bars', .46, .72], ['.chart', .7, .95]].map(([name, a, b]) => lifter(pin, pin.querySelector(name), a, b, aim));
      return (p, enter) => {
        const turned = during(p, .03, .17);
        blob.style.clipPath = polygon(turned ? shape.at(turned) : start);
        blob.style.opacity = 1 - during(p, .165, .21);
        blob.style.transform = `translateY(${(1 - ease(enter)) * -18}vh)`;
        phone.style.visibility = p > .165 ? 'visible' : 'hidden';
        head.style.opacity = during(p, .08, .16);
        head.style.transform = `translateY(${(1 - during(p, .08, .17)) * 40}px)`;
        lifts.forEach((move) => move(p));
      };
    },
    import(pin) {
      const phone = pin.querySelector('.phone'), blank = pin.querySelector('.blank'), slips = [...pin.querySelectorAll('.slips p')];
      const at = place(phone, pin);
      const w = pin.clientWidth, h = pin.clientHeight;
      const [cx, cy] = [w / 2, h * .58];
      const narrow = w < 860;
      const seats = slips.map((slip, i) => {
        const wave = (n) => Math.sin(i * 12.9 + n * 4.1);
        if (narrow) {
          const row = i >> 1;
          return { x: (i % 2 ? 1 : -1) * w * .24 + wave(1) * 12, y: at.y + 70 + row * Math.min(76, (h - at.y) / 7.4) - cy, turn: wave(2) * 6 };
        }
        const side = i % 2 ? 1 : -1, n = i >> 1, room = w / 2 - at.w / 2;
        const inner = n % 2 === 0;
        return { x: side * (at.w / 2 + room * (inner ? .32 : .68)) + wave(1) * 14, y: at.y + 50 + n * (h - at.y - 110) / 5 - cy, turn: wave(2) * 8 };
      });
      const aim = { top: at.y };
      const lifts = [['.total', .47, .7], ['.rows', .68, .94]].map(([name, a, b]) => lifter(pin, pin.querySelector(name), a, b, aim));
      return (p, enter) => {
        slips.forEach((slip, i) => {
          const seat = seats[i], late = i / slips.length;
          const come = ease(clamp(enter * 1.5 - .3 - late * .2));
          const go = during(p, .1 + late * .13, .22 + late * .13);
          const x = mix(mix(seat.x * 2.4, seat.x, come), 0, go), y = mix(mix(seat.y + 160, seat.y, come), at.y + 190 - cy, go) - Math.sin(go * Math.PI) * 50;
          slip.style.transform = `translate(${x}px, ${y}px) rotate(${seat.turn * (1 - go)}deg) scale(${mix(1, .18, go)})`;
          slip.style.opacity = 1 - clamp((go - .8) * 5);
        });
        blank.style.transform = `translateX(${-100 * during(p, .37, .45)}%)`;
        lifts.forEach((move) => move(p));
      };
    },
    night(pin) {
      const dim = pin.querySelector('.dim');
      return (p) => dim.style.setProperty('--sweep', during(p, .16, .8));
    },
    vault(pin) {
      const black = pin.querySelector('.black'), wall = pin.querySelector('pre'), head = pin.querySelector('.title');
      return (p) => {
        const [w, h] = [pin.clientWidth, pin.clientHeight];
        const k = 1 - (1 - clamp((p - .4) / .52)) ** 2;
        const size = Math.min(150, w * .26);
        const { now, x, y } = close(black, w, h, w / 2, h * .62, size, k);
        head.style.transform = `translate(${x - w / 2}px, ${y - h / 2}px) scale(${Math.min(1, now * .62 / Math.min(head.offsetWidth, 640))})`;
        head.style.opacity = 1 - during(k, .6, .85);
        wall.style.transform = `translateY(${-p * 55}svh)`;
      };
    },
  };

  let running = [];
  const bar = document.querySelector('.top');
  const dark = [...document.querySelectorAll('.night, .vault')];
  const draw = () => {
    bar.classList.toggle('bare', dark.some((section) => { const box = section.getBoundingClientRect(); return box.top < 60 && box.bottom > 0; }));
    for (const { section, move } of running) {
      const box = section.getBoundingClientRect();
      if (box.bottom < -innerHeight || box.top > innerHeight * 2) continue;
      move(clamp(-box.top / (box.height - innerHeight)), clamp(1 - box.top / innerHeight));
    }
  };
  let width, height;
  const measure = () => {
    // A phone's address bar sliding away changes only the height, a little.
    if (innerWidth === width && Math.abs(innerHeight - height) < 120) return;
    [width, height] = [innerWidth, innerHeight];
    running = [...document.querySelectorAll('[data-scene]')].map((section) => ({ section, move: scenes[section.dataset.scene](section.querySelector('.pin')) }));
    running.forEach(({ move }) => move(0, 0));
    draw();
  };
  let asked = false;
  addEventListener('scroll', () => {
    if (asked) return;
    asked = true;
    requestAnimationFrame(() => { asked = false; draw(); });
  }, { passive: true });
  addEventListener('resize', measure);
  measure();

  // The opening, once a visit: three questions on black, which closes into the
  // logo in the corner. Any touch, key or scroll skips it.
  const root = document.documentElement;
  if (root.classList.contains('intro')) {
    const opening = document.querySelector('.opening');
    const lines = [...opening.children];
    opening.classList.add('on');
    const beat = 620, closing = 850;
    let begun, skipped = false;
    const skip = () => { skipped = true; };
    const ways = ['pointerdown', 'keydown', 'wheel', 'touchmove'];
    ways.forEach((way) => addEventListener(way, skip, { passive: true }));
    const step = (now) => {
      begun ??= now;
      if (skipped && now - begun < beat * lines.length) begun = now - beat * lines.length;
      const time = now - begun;
      const end = beat * lines.length;
      lines.forEach((line, i) => {
        const come = i ? during(time, i * beat - 160, i * beat + 160) : 1;
        const go = i < lines.length - 1 ? during(time, (i + 1) * beat - 160, (i + 1) * beat + 160) : 0;
        line.style.clipPath = `inset(${go * 100}% 0 ${(1 - come) * 100}% 0)`;
        line.style.transform = `translateY(${((1 - come) - go) * 100}%)`;
      });
      const k = 1 - (1 - clamp((time - end) / closing)) ** 2.4;
      if (k) {
        root.classList.add('closing');
        const spot = mark.getBoundingClientRect();
        const { now: size, x, y } = close(opening, innerWidth, innerHeight, spot.x + spot.width / 2, spot.y + spot.height / 2, spot.width, k);
        const last = lines.at(-1);
        last.style.transform = `translate(${x - innerWidth / 2}px, ${y - innerHeight / 2}px) scale(${Math.min(1, size * .66 / last.offsetWidth)})`;
      }
      if (time < end + closing) requestAnimationFrame(step);
      else {
        root.classList.remove('intro', 'closing');
        opening.remove();
        ways.forEach((way) => removeEventListener(way, skip));
      }
    };
    document.fonts.ready.then(() => requestAnimationFrame(step));
  }
}
