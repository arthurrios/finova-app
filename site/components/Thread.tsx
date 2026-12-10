'use client';
import { useEffect, useLayoutEffect, useRef, useState } from 'react';

/**
 * One thin magenta line that runs down the whole page, like a wire. It grows with scroll: its tip
 * follows a point a little below the middle of the screen. On wide screens, short branches leave the
 * main line and plug into the app parts (the installments card, each 2.0 graphic, the feature cards,
 * "your phone"). Each plug point is a small dot that fills when the line reaches it.
 *
 * Every path only goes down or sideways, never up, so "how far is drawn" is simply
 * "everything above the tip". Corners are rounded, like a metro map.
 */

type Pt = { x: number; y: number };
type PathSpec = { pts: Pt[]; nodes: Pt[]; main?: boolean };
type Geo = { w: number; h: number; paths: { d: string; nodes: Pt[]; main?: boolean }[] };

const TIP = 0.62; // the tip sits at 62% of the screen height
const RADIUS = 28;

function roundedPath(pts: Pt[]) {
  if (pts.length < 2) return '';
  let d = `M${pts[0].x.toFixed(1)} ${pts[0].y.toFixed(1)}`;
  for (let i = 1; i < pts.length - 1; i++) {
    const a = pts[i - 1], b = pts[i], c = pts[i + 1];
    const l1 = Math.hypot(b.x - a.x, b.y - a.y), l2 = Math.hypot(c.x - b.x, c.y - b.y);
    const r = Math.min(RADIUS, l1 / 2, l2 / 2);
    if (r < 0.5) { d += ` L${b.x.toFixed(1)} ${b.y.toFixed(1)}`; continue; }
    const p1 = { x: b.x - ((b.x - a.x) / l1) * r, y: b.y - ((b.y - a.y) / l1) * r };
    const p2 = { x: b.x + ((c.x - b.x) / l2) * r, y: b.y + ((c.y - b.y) / l2) * r };
    d += ` L${p1.x.toFixed(1)} ${p1.y.toFixed(1)} Q${b.x.toFixed(1)} ${b.y.toFixed(1)} ${p2.x.toFixed(1)} ${p2.y.toFixed(1)}`;
  }
  const z = pts[pts.length - 1];
  return d + ` L${z.x.toFixed(1)} ${z.y.toFixed(1)}`;
}

/** Position inside <main>, read from the layout (offsetTop), so scroll transforms do not move it. */
function box(main: HTMLElement, el: Element | null) {
  if (!(el instanceof HTMLElement) || !el.offsetParent) return null;
  let x = 0, y = 0, n: HTMLElement | null = el;
  while (n && n !== main) { x += n.offsetLeft; y += n.offsetTop; n = n.offsetParent as HTMLElement | null; }
  if (n !== main) return null;
  const w = el.offsetWidth, h = el.offsetHeight;
  return { left: x, top: y, w, h, right: x + w, bottom: y + h, cx: x + w / 2, cy: y + h / 2 };
}

function route(main: HTMLElement): Geo | null {
  const q = (s: string) => box(main, main.querySelector(s));
  const qa = (s: string) => [...main.querySelectorAll(s)].map((e) => box(main, e)).filter(Boolean) as NonNullable<ReturnType<typeof box>>[];
  const W = main.clientWidth;
  const wrap = main.querySelector('.hero .wrap') as HTMLElement | null;
  if (!wrap) return null;
  const cl = wrap.getBoundingClientRect().left + parseFloat(getComputedStyle(wrap).paddingLeft);
  const rail = Math.round(Math.max(cl / 2, cl - 48));
  const wide = W >= 980;

  const dot = q('.hero .eyebrow-dot');
  const hero = q('.hero');
  const btn = q('.download .btn');
  if (!dot || !hero || !btn) return null;

  // On narrow screens the hero cards reach the edge, so the line stops under the buttons
  // and starts again below the hero.
  const actions = q('.hero .hero-actions');
  const heroOnly: PathSpec | null = !wide && actions
    ? { pts: [{ x: dot.cx, y: dot.cy }, { x: rail, y: dot.cy }, { x: rail, y: actions.bottom + 24 }], nodes: [{ x: dot.cx, y: dot.cy }, { x: rail, y: actions.bottom + 24 }] }
    : null;
  const main_: Pt[] = heroOnly ? [{ x: rail, y: hero.bottom }] : [{ x: dot.cx, y: dot.cy }, { x: rail, y: dot.cy }];
  const mainNodes: Pt[] = heroOnly ? [{ x: rail, y: hero.bottom }] : [{ x: dot.cx, y: dot.cy }];
  const add = (y: number | undefined, node = true) => { if (y == null) return; main_.push({ x: rail, y }); if (node) mainNodes.push({ x: rail, y }); };

  // How it works: a dot next to the kicker, then one dot per step, placed where that step turns on.
  add(q('.how-intro .kicker')?.cy);
  const track = q('.how-track');
  const vh = window.innerHeight;
  if (track) {
    const n = 5, run = track.h - vh;
    for (let i = 0; i < n; i++) add(track.top + (i * run) / n + vh * TIP);
  }
  const paths: PathSpec[] = [];
  const branch = (fromY: number, x: number, toY: number) => {
    paths.push({ pts: [{ x: rail, y: fromY }, { x, y: fromY }, { x, y: toY }], nodes: [{ x, y: toY }] });
  };

  const inst = q('.inst'), card = q('.inst-card');
  if (card) {
    if (wide && inst) { add(inst.top + 48, false); branch(inst.top + 48, card.cx, card.top); }
    else add(card.top + 20);
  }
  add(q('.v2-head .kicker')?.cy);
  const rows = qa('.feature-row'), stages = qa('.feature-row .feature-stage');
  rows.forEach((r, i) => {
    add(r.top);
    const st = stages[i];
    if (wide && st) branch(r.top, st.cx, st.top + 24);
  });
  add(q('.feats-head')?.cy);
  const cards = qa('.feats .feat');
  if (cards.length) {
    const y = cards[0].top - 28;
    add(y, !wide);
    if (wide) cards.forEach((c) => branch(y, c.cx, c.top));
  }
  const pbox = q('.privacy-box'), phone = q('.dd-box.on');
  if (pbox) {
    const y = pbox.top + 48;
    add(y, !wide);
    if (wide && phone) branch(y, phone.cx, phone.top);
  }
  // Pill photos: a branch drops into the top of each one.
  if (wide) qa('.pill-reveal, .dev-show').forEach((pl) => branch(pl.top - 32, pl.cx, pl.top));
  // End: the line turns right into the App Store button.
  main_.push({ x: rail, y: btn.cy }, { x: btn.left - 10, y: btn.cy });
  mainNodes.push({ x: btn.left - 10, y: btn.cy });
  paths.unshift({ pts: main_, nodes: mainNodes, main: true });
  if (heroOnly) paths.push(heroOnly);

  return { w: W, h: main.scrollHeight, paths: paths.map((p) => ({ d: roundedPath(p.pts), nodes: p.nodes, main: p.main })) };
}

/**
 * Inner pages (feature pages, /your-data): the same wire, routed by data attributes.
 * [data-th-start] starts it (the hero kicker), every [data-th] puts a dot on the rail at its middle,
 * every [data-th-branch] gets a short branch into its top (wide screens only), and the line ends
 * turning right into [data-th-end] or the App Store button.
 */
function pageRoute(main: HTMLElement): Geo | null {
  const W = main.clientWidth;
  const wide = W >= 980;
  const start = box(main, main.querySelector('[data-th-start]'));
  const hero = box(main, main.querySelector('[data-th-start]')?.closest('section') ?? null);
  const end = box(main, main.querySelector('[data-th-end]') ?? main.querySelector('.download .btn'));
  const wrap = main.querySelector('.wrap') as HTMLElement | null;
  if (!start || !hero || !end || !wrap) return null;
  const cl = wrap.getBoundingClientRect().left + parseFloat(getComputedStyle(wrap).paddingLeft);
  const rail = Math.round(wide ? Math.max(cl / 2, cl - 48) : Math.max(8, cl / 2));

  const main_: Pt[] = wide ? [{ x: start.left - 14, y: start.cy }, { x: rail, y: start.cy }] : [{ x: rail, y: hero.bottom }];
  const mainNodes: Pt[] = [main_[0]];
  const marks: { y: number; node: boolean }[] = [];
  main.querySelectorAll('[data-th]').forEach((e) => { const b = box(main, e); if (b) marks.push({ y: b.cy, node: true }); });
  const paths: PathSpec[] = [];
  if (wide) {
    main.querySelectorAll('[data-th-branch]').forEach((e) => {
      const b = box(main, e);
      if (!b) return;
      const y = b.top - 32;
      marks.push({ y, node: false });
      paths.push({ pts: [{ x: rail, y }, { x: b.cx, y }, { x: b.cx, y: b.top }], nodes: [{ x: b.cx, y: b.top }] });
    });
  }
  marks.sort((a, b) => a.y - b.y).forEach((m) => {
    if (m.y <= main_[main_.length - 1].y || m.y >= end.cy) return;
    main_.push({ x: rail, y: m.y });
    if (m.node) mainNodes.push({ x: rail, y: m.y });
  });
  main_.push({ x: rail, y: end.cy }, { x: end.left - 10, y: end.cy });
  mainNodes.push({ x: end.left - 10, y: end.cy });
  paths.unshift({ pts: main_, nodes: mainNodes, main: true });
  return { w: W, h: main.scrollHeight, paths: paths.map((p) => ({ d: roundedPath(p.pts), nodes: p.nodes, main: p.main })) };
}

export function Thread({ kind = 'home' }: { kind?: 'home' | 'page' }) {
  const svg = useRef<SVGSVGElement>(null);
  const [geo, setGeo] = useState<Geo | null>(null);

  // Measure the page, and again whenever its size changes (images, fonts, window).
  useLayoutEffect(() => {
    const main = svg.current?.parentElement as HTMLElement | null;
    if (!main) return;
    let raf = 0;
    const measure = () => { cancelAnimationFrame(raf); raf = requestAnimationFrame(() => setGeo(kind === 'page' ? pageRoute(main) : route(main))); };
    measure();
    const ro = new ResizeObserver(measure); ro.observe(main);
    window.addEventListener('resize', measure);
    document.fonts?.ready.then(measure);
    return () => { cancelAnimationFrame(raf); ro.disconnect(); window.removeEventListener('resize', measure); };
  }, [kind]);

  // Draw with scroll.
  useEffect(() => {
    const root = svg.current;
    if (!root || !geo) return;
    const main = root.parentElement as HTMLElement;
    const reduce = matchMedia('(prefers-reduced-motion: reduce)').matches;
    const drawn = [...root.querySelectorAll<SVGPathElement>('path.th-on')];
    const head = root.querySelector<SVGGElement>('.th-head');
    const items = drawn.map((p, i) => {
      const total = p.getTotalLength();
      const n = Math.max(60, Math.ceil(total / 8));
      const ls: number[] = [], ys: number[] = [];
      let maxY = -Infinity;
      for (let k = 0; k <= n; k++) { const l = (total * k) / n; const pt = p.getPointAtLength(l); maxY = Math.max(maxY, pt.y); ls.push(l); ys.push(maxY); }
      const nodes = [...root.querySelectorAll<SVGCircleElement>(`circle.th-node[data-p="${i}"]`)].map((c) => {
        const x = +c.getAttribute('cx')!, y = +c.getAttribute('cy')!;
        let best = 0, bd = Infinity;
        for (let k = 0; k <= n; k++) { const pt = p.getPointAtLength(ls[k]); const dd = (pt.x - x) ** 2 + (pt.y - y) ** 2; if (dd < bd) { bd = dd; best = ls[k]; } }
        return { c, at: best - 1 };
      });
      p.style.strokeDasharray = `${total}`;
      return { p, total, ls, ys, nodes, cur: reduce ? total : 0, target: 0 };
    });

    const targetFor = (it: (typeof items)[number], tip: number) => {
      if (reduce) return it.total;
      let lo = 0, hi = it.ys.length - 1, ans = -1;
      while (lo <= hi) { const m = (lo + hi) >> 1; if (it.ys[m] <= tip) { ans = m; lo = m + 1; } else hi = m - 1; }
      return ans < 0 ? 0 : it.ls[ans];
    };

    let raf = 0, running = false;
    const paint = () => {
      let moving = false;
      for (const it of items) {
        const diff = it.target - it.cur;
        if (Math.abs(diff) > 0.5) { it.cur += diff * 0.14; moving = true; } else it.cur = it.target;
        it.p.style.strokeDashoffset = `${it.total - it.cur}`;
        for (const nd of it.nodes) nd.c.classList.toggle('on', it.cur >= nd.at);
      }
      const m = items[0];
      if (head && m) {
        const show = m.cur > 2 && m.cur < m.total - 2;
        head.style.opacity = show ? '1' : '0';
        if (show) { const pt = m.p.getPointAtLength(m.cur); head.setAttribute('transform', `translate(${pt.x} ${pt.y})`); }
      }
      if (moving) raf = requestAnimationFrame(paint); else running = false;
    };
    const update = () => {
      const atEnd = window.scrollY + window.innerHeight >= document.documentElement.scrollHeight - 4;
      // At the very bottom the tip cannot go lower, so finish the line: the last dot may sit below the tip.
      const tip = atEnd ? Infinity : window.scrollY - (main.getBoundingClientRect().top + window.scrollY) + window.innerHeight * TIP;
      for (const it of items) it.target = targetFor(it, tip);
      if (!running) { running = true; raf = requestAnimationFrame(paint); }
    };
    update();
    window.addEventListener('scroll', update, { passive: true });
    return () => { cancelAnimationFrame(raf); window.removeEventListener('scroll', update); };
  }, [geo]);

  return (
    <svg ref={svg} className="thread" width={geo?.w ?? 0} height={geo?.h ?? 0} viewBox={geo ? `0 0 ${geo.w} ${geo.h}` : undefined} aria-hidden="true">
      {geo?.paths.map((p, i) => (
        <g key={i}>
          <path className="th-track" d={p.d} />
          <path className={`th-on ${p.main ? 'th-main' : ''}`} d={p.d} />
          {p.nodes.map((n, j) => <circle key={j} className="th-node" data-p={i} cx={n.x} cy={n.y} r={4.5} />)}
        </g>
      ))}
      <g className="th-head" style={{ opacity: 0 }}>
        <circle r={10} className="th-head-ring" />
        <circle r={4} className="th-head-dot" />
      </g>
    </svg>
  );
}
