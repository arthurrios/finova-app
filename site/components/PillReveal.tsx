'use client';
import { useEffect, useId, useRef, useState, type ReactNode } from 'react';
import { AnimatePresence, animate, motion, useInView, useMotionValue, useReducedMotion, useScroll, useTransform } from 'motion/react';

const ease = [0.65, 0, 0.35, 1] as const;

/**
 * A dark pill that opens the way Mastercard opens its photos: it starts at half width and opens to
 * full width the first time it is seen. Inside is either a sharp crop of a real app screen, centred
 * and faded at the sides into the pill, or a chart drawn in code (children). A thin outline pill sits
 * a little behind it and drifts with scroll.
 */
export function PillReveal({ src, alt, children, className, tone = 'dark' }: { src?: string; alt?: string; children?: (open: boolean) => ReactNode; className?: string; tone?: 'dark' | 'light' }) {
  const ref = useRef<HTMLDivElement>(null);
  const reduce = useReducedMotion();
  const seen = useInView(ref, { once: true, amount: 0.5 });
  const open = !!reduce || seen;
  const { scrollYProgress } = useScroll({ target: ref, offset: ['start end', 'end start'] });
  const drift = useTransform(scrollYProgress, [0, 1], reduce ? [0, 0] : [-16, 16]);
  const shut = 'inset(0% 25% 0% 25% round 999px)';
  const full = 'inset(0% 0% 0% 0% round 999px)';

  return (
    <div ref={ref} className={`pill-reveal ${tone === 'light' ? 'pill-light' : ''} ${className ?? ''}`}>
      <motion.span
        className="pill-outline"
        aria-hidden="true"
        style={{ x: drift }}
        initial={reduce ? false : { opacity: 0, scaleX: 0.5 }}
        animate={seen ? { opacity: 1, scaleX: 1 } : {}}
        transition={{ duration: 2, delay: 0.4, ease }}
      />
      <motion.div
        className="pill-frame"
        initial={reduce ? false : { clipPath: shut }}
        animate={seen ? { clipPath: full } : {}}
        transition={{ duration: 2, delay: 0.4, ease }}
        style={reduce ? { clipPath: full } : undefined}
      >
        {src && (
          <motion.img
            className="pill-shot"
            src={src}
            alt={alt ?? ''}
            initial={reduce ? false : { scale: 1.15 }}
            animate={seen ? { scale: 1 } : {}}
            transition={{ duration: 2.4, delay: 0.4, ease }}
          />
        )}
        {children?.(open)}
      </motion.div>
    </div>
  );
}


type Lang = 'pt' | 'en';

/**
 * Steps through `n` states every `ms` while the element is on screen and the mouse is not on it,
 * the way someone would tap through the app. Stops on reduced motion.
 */
function useTour(n: number, on: boolean, ms: number, first = ms) {
  const [i, setI] = useState(0);
  const [held, setHeld] = useState(false);
  const started = useRef(false);
  useEffect(() => {
    if (!on || held) return;
    let t: ReturnType<typeof setInterval> | undefined;
    // The first step waits for the opening animation to finish.
    const w = setTimeout(() => {
      started.current = true;
      setI((v) => (v + 1) % n);
      t = setInterval(() => setI((v) => (v + 1) % n), ms);
    }, started.current ? ms : first);
    return () => { clearTimeout(w); if (t) clearInterval(t); };
  }, [n, on, held, ms, first]);
  return { i, setI, hold: setHeld };
}

/* ---------- History: the app's 12-month chart, measured from the app's own screenshot ---------- */

// Heights in the app's pixels (iPad, 2048 wide): each past month's plan, what was spent, and the open month.
const HISTORY: Record<Lang, { months: string[]; plan: number; planNow: number; used: number[]; now: string; label: string }> = {
  pt: {
    months: ['Dez', 'Jan', 'Fev', 'Mar', 'Abr', 'Mai', 'Jun', 'Jul', 'Ago', 'Set', 'Out', 'Nov'],
    plan: 156, planNow: 275, used: [135, 150, 121, 119, 123, 123, 129, 128, 152, 140, 148, 184],
    now: 'até agora', label: 'Histórico: gastos de 12 meses comparados ao plano de cada mês',
  },
  en: {
    months: ['Dec', 'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov'],
    plan: 180, planNow: 275, used: [147, 160, 133, 132, 161, 131, 167, 138, 157, 175, 152, 189],
    now: 'so far', label: 'History: 12 months of spending against each month’s plan',
  },
};

/**
 * The app's history chart, drawn as the app draws it: a grey bar up to each month's plan, a dark
 * line on the plan, the spending in magenta, and the open month lighter with its own taller plan.
 * Once open it taps through a few months on its own, and the mouse can pick any month.
 */
export function HistoryBars({ open, lang }: { open: boolean; lang: Lang }) {
  const reduce = useReducedMotion();
  const h = HISTORY[lang];
  const ref = useRef<HTMLDivElement>(null);
  const seen = useInView(ref, { amount: 0.4 });
  const tour = [-1, 8, 2, 11];
  const { i, setI, hold } = useTour(tour.length, open && seen && !reduce, 2400, 3800);
  const [pick, setPick] = useState<number | null>(null);
  const sel = pick ?? tour[i];
  const max = h.planNow * 1.22; // room above the tallest plan for the label
  const pct = (v: number) => (v / max) * 100;
  const last = h.used.length - 1;

  return (
    <div
      ref={ref}
      className="hbars"
      role="img"
      aria-label={h.label}
      data-sel={sel >= 0 || undefined}
      onMouseLeave={() => { setPick(null); hold(false); setI(0); }}
    >
      {h.used.map((u, k) => {
        const now = k === last;
        const plan = now ? h.planNow : h.plan;
        const share = Math.round((u / plan) * 100);
        return (
          <div className={`hbar ${now ? 'now' : ''}`} key={h.months[k]} data-on={sel === k || undefined} onMouseEnter={() => { setPick(k); hold(true); }}>
            <div className="hbar-area">
              <motion.span
                className="hbar-track"
                style={{ height: `${pct(plan)}%` }}
                initial={reduce ? false : { scaleY: 0 }}
                animate={open ? { scaleY: 1 } : {}}
                transition={{ duration: 0.7, delay: 0.5 + k * 0.035, ease: [0.22, 1, 0.36, 1] }}
              />
              <motion.i
                className="hbar-fill"
                style={{ height: `${pct(u)}%` }}
                initial={reduce ? false : { scaleY: 0 }}
                animate={open ? { scaleY: 1 } : {}}
                transition={{ type: 'spring', bounce: 0.35, duration: 0.9, delay: 0.9 + k * 0.06 }}
              />
              <motion.span
                className="hbar-plan"
                style={{ bottom: `${pct(plan)}%` }}
                initial={reduce ? false : { opacity: 0, y: -10 }}
                animate={open ? { opacity: 1, y: 0 } : {}}
                transition={{ duration: 0.5, delay: 1.4 + k * 0.04, ease: [0.22, 1, 0.36, 1] }}
              />
              <AnimatePresence>
                {sel === k && (
                  <motion.span
                    className="hbar-tip"
                    style={{ bottom: `calc(${pct(Math.max(plan, u))}% + 8px)` }}
                    initial={{ opacity: 0, y: 6, scale: 0.9 }}
                    animate={{ opacity: 1, y: 0, scale: 1 }}
                    exit={{ opacity: 0, y: 4, scale: 0.95 }}
                    transition={{ duration: 0.25, ease: [0.22, 1, 0.36, 1] }}
                  >
                    <b>{share}%</b>{now && <span className="hbar-tip-now"> {h.now}</span>}
                  </motion.span>
                )}
              </AnimatePresence>
            </div>
            <span className="hbar-m"><span className="hbar-full">{h.months[k]}</span><span className="hbar-short" aria-hidden="true">{h.months[k][0]}</span></span>
          </div>
        );
      })}
    </div>
  );
}

/* ---------- Budget ring: the app's donut, measured from the app's own screenshot ---------- */

type Seg = [number, number, 'a' | 'o' | 'h']; // start and end angle (degrees from the top), kind
type Pick = { kind: 'total' } | { kind: 'seg'; seg: number; name: string; value: string } | { kind: 'tag'; tag: number; name: string; value: string; share: string } | { kind: 'head'; name: string; value: string };

// Angles read off the app's dashboard (iPad, pt and en demo data). 'a' = a category's allocation,
// 'o' = spending in a category with no allocation, 'h' = the part of the budget not allocated yet.
const RING: Record<Lang, {
  total: number; prefix: string; segs: Seg[]; tags: { from: number; to: number; color: string }[];
  tl: [string, string]; tr: [string, string]; bl: [string, string]; br: [string, string]; bar: [number, number, number];
  totalLabel: string; picks: Pick[];
}> = {
  pt: {
    total: 23000, prefix: 'R$',
    segs: [[1, 44, 'a'], [46.5, 61.75, 'a'], [64.75, 74.25, 'a'], [77, 85.5, 'a'], [88, 94.75, 'a'], [97.5, 103.75, 'a'], [106.5, 111, 'a'],
      [113.75, 116.25, 'a'], [118.75, 121, 'a'], [123.75, 124, 'o'], [129.75, 137.25, 'a'], [140.5, 145.75, 'a'], [148.25, 149.25, 'a'],
      [159.75, 172.75, 'a'], [175.5, 180.25, 'a'], [183, 186.75, 'a'], [189.75, 191, 'a'], [196, 205.5, 'o'], [208.5, 358, 'h']],
    tags: [{ from: 0.75, to: 127.25, color: '#818CF8' }, { from: 130.5, to: 157.5, color: '#2DD4BF' }],
    tl: ['Até 30 de nov.', 'R$73.5k'], tr: ['Se usar tudo', 'R$70.1k'], bl: ['Não alocado', 'R$ 10.396,00'], br: ['Usado', 'R$ 15.522,22'],
    bar: [0.78, 0.15, 0.04], totalLabel: 'Orçamento Total',
    picks: [{ kind: 'total' }, { kind: 'seg', seg: 0, name: 'Manutenção da casa', value: 'R$3.0k' },
      { kind: 'tag', tag: 0, name: 'Essenciais', value: 'R$8.2k', share: '36% do orçamento' }, { kind: 'head', name: 'Não alocado', value: 'R$10.4k' }],
  },
  en: {
    total: 11000, prefix: '$',
    segs: [[0.75, 80.5, 'a'], [83, 118, 'a'], [120.5, 133.5, 'a'], [136.25, 143.75, 'a'], [146.25, 151.5, 'a'], [154, 155.75, 'a'], [158.5, 159.75, 'a'],
      [166.5, 168, 'o'], [173.5, 184, 'a'], [186.75, 194.5, 'a'], [197.25, 198, 'a'], [206.75, 219.75, 'a'], [222.25, 232.25, 'a'], [235, 237.75, 'a'],
      [244.75, 253.5, 'o'], [256.5, 358, 'h']],
    tags: [{ from: 0.75, to: 170.5, color: '#818CF8' }, { from: 173.5, to: 203.5, color: '#2DD4BF' }],
    tl: ['By Nov 30th', '$15.6k'], tr: ['If fully used', '$12.6k'], bl: ['Unallocated', '$3,361.00'], br: ['Used', '$7,643.21'],
    bar: [0.77, 0.15, 0.04], totalLabel: 'Total Budget',
    picks: [{ kind: 'total' }, { kind: 'seg', seg: 0, name: 'Home Maintenance', value: '$2.6k' },
      { kind: 'tag', tag: 0, name: 'Essentials', value: '$5.3k', share: '48% of budget' }, { kind: 'head', name: 'Unallocated', value: '$3.4k' }],
  },
};

const CX = 240, CY = 100, S = 84 / 85; // the app's 85pt plot radius, scaled to 84 units
const pt = (r: number, a: number) => { const t = ((a - 90) * Math.PI) / 180; return `${(CX + r * Math.cos(t)).toFixed(2)} ${(CY + r * Math.sin(t)).toFixed(2)}`; };
/** A filled ring sector from a0 to a1 (degrees, clockwise from the top). */
function sector(r0: number, r1: number, a0: number, a1: number) {
  const big = a1 - a0 > 180 ? 1 : 0;
  return `M${pt(r1, a0)} A${r1} ${r1} 0 ${big} 1 ${pt(r1, a1)} L${pt(r0, a1)} A${r0} ${r0} 0 ${big} 0 ${pt(r0, a0)}Z`;
}
/** The same sector shrunk by c on every side; stroked 2c wide with round joins it gets the app's 4pt corners. */
function rounded(r0: number, r1: number, a0: number, a1: number, c: number) {
  const da = ((c / ((r0 + r1) / 2)) * 180) / Math.PI;
  let b0 = a0 + da, b1 = a1 - da;
  if (b1 < b0) b0 = b1 = (a0 + a1) / 2;
  return sector(r0 + c, r1 - c, b0, b1);
}
/** The app's slice colour: magenta, brighter the bigger the allocation (0.35 to 1.0 of its brightness). */
function sliceColor(rel: number) {
  const b = 0.867 * (0.35 + 0.65 * rel), s = 0.66, h = 299; // #DA4BDD in HSB
  const f = (n: number) => { const k = (n + h / 60) % 6; return Math.round(255 * (b - b * s * Math.max(0, Math.min(k, 4 - k, 1)))); };
  return `rgb(${f(5)}, ${f(3)}, ${f(1)})`;
}
const HAMMER = ['m15 12-8.373 8.373a1 1 0 1 1-3-3L12 9', 'm18 15 4-4', 'm21.5 11.5-1.914-1.914A2 2 0 0 1 19 8.172V7l-2.26-2.26a6 6 0 0 0-4.202-1.756L9 2.96l.92.82A6.18 6.18 0 0 1 12 8.4V10l2 2h1.172a2 2 0 0 1 1.414.586L18.5 14.5'];

/**
 * The app's budget donut, drawn as the app draws it: one slice per allocation, brighter the bigger,
 * the grey rest not allocated, and the tags as a thin inner ring. It sweeps in when the pill opens,
 * counts the total up, then taps through a slice, a tag and the unallocated part, as you would in the app.
 */
export function BudgetRing({ open, lang, hidden }: { open: boolean; lang: Lang; hidden: boolean }) {
  const reduce = useReducedMotion();
  const r = RING[lang];
  const id = useId().replace(/:/g, '');
  const ref = useRef<SVGSVGElement>(null);
  const seen = useInView(ref as unknown as React.RefObject<Element>, { amount: 0.4 });
  const { i } = useTour(r.picks.length, open && seen && !reduce, 2600, 4200);
  const pick = r.picks[i];

  // Sweep the slices in, clockwise from the top, then count the total up.
  const sweep = useMotionValue(reduce ? 360 : 0);
  const count = useMotionValue(reduce ? r.total : 0);
  useEffect(() => {
    if (!open || reduce) return;
    const a = animate(sweep, 360, { duration: 1.6, delay: 0.5, ease: [0.65, 0, 0.35, 1] });
    const b = animate(count, r.total, { duration: 1.6, delay: 0.5, ease: [0.22, 1, 0.36, 1] });
    return () => { a.stop(); b.stop(); };
  }, [open, reduce, sweep, count, r.total]);
  const wedge = useTransform(sweep, (a) => {
    if (a <= 0) return 'M0 0Z';
    if (a >= 359.9) return `M${CX - 100} ${CY - 100}h200v200h-200Z`;
    return `M${CX} ${CY} L${pt(100, -0.01)} A100 100 0 ${a > 180 ? 1 : 0} 1 ${pt(100, a)}Z`;
  });
  const totalText = useTransform(count, (v) => (hidden ? '••••' : `${r.prefix}${(v / 1000).toFixed(1)}k`));

  const maxSpan = Math.max(...r.segs.filter((g) => g[2] === 'a').map((g) => g[1] - g[0]));
  const lit = (k: number, g: Seg) => {
    if (pick.kind === 'total') return true;
    if (pick.kind === 'seg') return k === pick.seg;
    if (pick.kind === 'tag') return g[0] < r.tags[pick.tag].to && g[2] !== 'h';
    return g[2] === 'h';
  };
  const base = (g: Seg) => (g[2] === 'a' ? 1 : g[2] === 'o' ? 0.8 : 0.5);
  const fill = (g: Seg) => (g[2] === 'a' ? sliceColor((g[1] - g[0]) / maxSpan) : g[2] === 'o' ? '#676767' : '#494A49');
  const c = 4 * S;
  const show = (t: string) => (hidden ? '••••' : t);
  const fade = (d: number) => ({ initial: reduce ? false : { opacity: 0 }, animate: open ? { opacity: 1 } : {}, transition: { duration: 0.6, delay: d } });

  return (
    <svg ref={ref} className="bring" viewBox="0 0 480 200" role="img" aria-label={`${r.totalLabel} ${r.prefix}${(r.total / 1000).toFixed(1)}k`}>
      <defs>
        <mask id={`sw-${id}`} maskUnits="userSpaceOnUse"><motion.path d={wedge} fill="#fff" /></mask>
      </defs>
      <g mask={`url(#sw-${id})`}>
        {r.segs.map((g, k) => {
          const on = lit(k, g);
          return (
            <motion.path
              key={k}
              d={rounded(66 * S, 85 * S, g[0], g[1], c)}
              fill={fill(g)} stroke={fill(g)} strokeWidth={c * 2} strokeLinejoin="round"
              animate={{ opacity: on ? (pick.kind === 'head' && g[2] === 'h' ? 1 : base(g)) : 0.35, scale: on && pick.kind !== 'total' ? 1.035 : 1 }}
              style={{ transformOrigin: `${CX}px ${CY}px`, transformBox: 'view-box' }}
              transition={{ duration: 0.35, ease: [0.22, 1, 0.36, 1] }}
            />
          );
        })}
        {r.tags.map((t, k) => (
          <motion.path
            key={`t${k}`}
            d={sector(55 * S, 62 * S, t.from, t.to)}
            fill={t.color}
            animate={{ opacity: pick.kind === 'total' || (pick.kind === 'tag' && pick.tag === k) ? 1 : 0.35 }}
            transition={{ duration: 0.35 }}
          />
        ))}
      </g>

      {/* centre readout, as the app shows it for the total and for a tapped slice or tag */}
      <AnimatePresence mode="wait" initial={false}>
        <motion.g key={i} initial={{ opacity: 0, y: 4 }} animate={{ opacity: 1, y: 0 }} exit={{ opacity: 0, y: -4 }} transition={{ duration: 0.22 }}>
          {pick.kind === 'total' && (
            <g>
              <motion.text x={CX} y={CY + 2} className="bring-total">{totalText}</motion.text>
              <text x={CX} y={CY + 17} className="bring-label">{r.totalLabel}</text>
            </g>
          )}
          {pick.kind === 'seg' && (
            <g>
              <g transform={`translate(${CX - 9} ${CY - 30}) scale(0.75)`} fill="none" stroke="#DA4BDD" strokeWidth="1.6" strokeLinecap="round" strokeLinejoin="round">
                {HAMMER.map((d) => <path key={d} d={d} />)}
              </g>
              <text x={CX} y={CY + 2} className="bring-name">{pick.name}</text>
              <text x={CX} y={CY + 19} className="bring-value">{show(pick.value)}</text>
            </g>
          )}
          {pick.kind === 'tag' && (
            <g>
              <circle cx={CX} cy={CY - 20} r={6} fill={r.tags[pick.tag].color} />
              <text x={CX} y={CY + 0} className="bring-name">{pick.name}</text>
              <text x={CX} y={CY + 16} className="bring-value">{show(pick.value)}</text>
              <text x={CX} y={CY + 28} className="bring-share">{pick.share}</text>
            </g>
          )}
          {pick.kind === 'head' && (
            <g>
              <circle cx={CX} cy={CY - 21} r={8} fill="none" stroke="#A1A2A1" strokeWidth="1.5" />
              <text x={CX} y={CY - 17.5} className="bring-q">?</text>
              <text x={CX} y={CY + 2} className="bring-name">{pick.name}</text>
              <text x={CX} y={CY + 19} className="bring-value">{show(pick.value)}</text>
            </g>
          )}
        </motion.g>
      </AnimatePresence>

      {/* the card's four corners */}
      <motion.g {...fade(1.2)}>
        <text x={60} y={66} className="bring-k">{r.tl[0]}</text>
        <text x={60} y={86} className="bring-v">{show(r.tl[1])}</text>
        <text x={60} y={128} className="bring-k">{r.bl[0]}</text>
        <text x={60} y={148} className="bring-v bring-v-sm">{show(r.bl[1])}</text>
        <text x={420} y={66} className="bring-k bring-end">{r.tr[0]}</text>
        <text x={420} y={86} className="bring-v bring-end bring-green">{show(r.tr[1])}</text>
        <text x={420} y={128} className="bring-k bring-end">{r.br[0]}</text>
        <text x={420} y={148} className="bring-v bring-v-sm bring-end">{show(r.br[1])}</text>
        {/* the projection bar under "If fully used": kept, saved, over */}
        <g transform="translate(330 93)">
          <rect width="90" height="4" rx="2" fill="#494A49" />
          {(() => {
            let x = 0;
            return r.bar.map((s, k) => {
              const w = s * 90; const at = x; x += w + 1.5;
              return (
                <motion.rect key={k} x={at} width={Math.max(3, w)} height="4" rx="2" fill={['#DA4BDD', '#34D399', '#FF6B6B'][k]}
                  initial={reduce ? false : { scaleX: 0 }} animate={open ? { scaleX: 1 } : {}} style={{ originX: 0 }}
                  transition={{ duration: 0.6, delay: 1.6 + k * 0.25, ease: [0.22, 1, 0.36, 1] }} />
              );
            });
          })()}
        </g>
      </motion.g>
    </svg>
  );
}
