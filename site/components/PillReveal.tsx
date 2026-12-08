'use client';
import { useRef, type ReactNode } from 'react';
import { motion, useInView, useReducedMotion, useScroll, useTransform } from 'motion/react';

const ease = [0.65, 0, 0.35, 1] as const;

/**
 * A dark pill that opens the way Mastercard opens its photos: it starts at half width and opens to
 * full width the first time it is seen. Inside is either a sharp crop of a real app screen, centred
 * and faded at the sides into the pill, or a chart drawn in code (children). A thin outline pill sits
 * a little behind it and drifts with scroll.
 */
export function PillReveal({ src, alt, children, className }: { src?: string; alt?: string; children?: (open: boolean) => ReactNode; className?: string }) {
  const ref = useRef<HTMLDivElement>(null);
  const reduce = useReducedMotion();
  const seen = useInView(ref, { once: true, amount: 0.5 });
  const open = !!reduce || seen;
  const { scrollYProgress } = useScroll({ target: ref, offset: ['start end', 'end start'] });
  const drift = useTransform(scrollYProgress, [0, 1], reduce ? [0, 0] : [-16, 16]);
  const shut = 'inset(0% 25% 0% 25% round 999px)';
  const full = 'inset(0% 0% 0% 0% round 999px)';

  return (
    <div ref={ref} className={`pill-reveal ${className ?? ''}`}>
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

/** The app's history chart (12 months against the plan), drawn in code so it stays sharp. */
export function HistoryBars({ open, months, label }: { open: boolean; months: string[]; label: string }) {
  const reduce = useReducedMotion();
  const used = [0.78, 0.82, 0.75, 0.74, 0.76, 0.76, 0.78, 0.77, 0.84, 0.8, 0.82, 0.6];
  return (
    <div className="hbars" role="img" aria-label={label}>
      {used.map((u, i) => {
        const now = i === used.length - 1;
        return (
          <div className={`hbar ${now ? 'now' : ''}`} key={months[i]}>
            <div className="hbar-track">
              <span className="hbar-plan" />
              <motion.i
                style={{ height: `${u * 100}%` }}
                initial={reduce ? false : { scaleY: 0 }}
                animate={open ? { scaleY: 1 } : {}}
                transition={{ duration: 0.9, delay: 1 + i * 0.06, ease: [0.22, 1, 0.36, 1] }}
              />
            </div>
            <span className="hbar-m"><span className="hbar-full">{months[i]}</span><span className="hbar-short" aria-hidden="true">{months[i][0]}</span></span>
          </div>
        );
      })}
    </div>
  );
}

/* ---------- Budget ring, drawn like the app's budget card ---------- */
const arc = (r: number, a0: number, a1: number) => {
  const p = (a: number) => { const t = ((a - 90) * Math.PI) / 180; return `${(120 + r * Math.cos(t)).toFixed(2)} ${(50 + r * Math.sin(t)).toFixed(2)}`; };
  return `M${p(a0)} A${r} ${r} 0 ${a1 - a0 > 180 ? 1 : 0} 1 ${p(a1)}`;
};

/** Allocations around the outside, money used on the inside, the total in the middle. */
export function BudgetRing({ open, total, used, unallocated, allocated, labels, hidden }: {
  open: boolean; total: string; used: { share: number; text: string }; unallocated: string; allocated: number;
  labels: { total: string; used: string; unallocated: string }; hidden: boolean;
}) {
  const reduce = useReducedMotion();
  const ref = useRef<SVGSVGElement>(null);
  const { scrollYProgress } = useScroll({ target: ref as unknown as React.RefObject<HTMLElement>, offset: ['start end', 'end start'] });
  const turn = useTransform(scrollYProgress, [0, 1], reduce ? [0, 0] : [-18, 18]);
  const START = -150, SWEEP = 300, GAP = 2.2;
  // Category allocations (share of the budget), biggest first; the rest is not allocated yet.
  // Scaled so the grey rest is exactly the unallocated share printed beside the ring.
  const base = [0.17, 0.08, 0.07, 0.06, 0.05, 0.045, 0.04, 0.035, 0.03, 0.025];
  const sum = base.reduce((a, b) => a + b, 0);
  const shares = base.map((s) => (s * allocated) / sum);
  const tones = ['#DA4BDD', '#B23BB5', '#A0369F', '#93318F', '#862D84', '#7A2A79', '#6E266D', '#632262', '#581E57', '#4D1A4C'];
  let at = START;
  const segs = shares.map((s, i) => { const a0 = at, a1 = at + s * SWEEP - GAP; at += s * SWEEP; return { d: arc(38, a0, a1), c: tones[i], i }; });
  const rest = arc(38, at, START + SWEEP);
  const usedEnd = START + SWEEP * used.share;
  const draw = (delay: number, dur = 0.7) => ({
    initial: reduce ? false : { pathLength: 0, opacity: 0 },
    animate: open ? { pathLength: 1, opacity: 1 } : {},
    transition: { pathLength: { duration: dur, delay, ease: [0.22, 1, 0.36, 1] as const }, opacity: { duration: 0.2, delay } },
  });
  const show = (t: string) => (hidden ? '••••' : t);

  return (
    <svg ref={ref} className="bring" viewBox="0 0 240 100" role="img" aria-label={`${labels.total} ${total}`}>
      <motion.g style={{ rotate: turn, originX: '120px', originY: '50px' }}>
        <path d={arc(38, START, START + SWEEP)} className="bring-base" />
        <motion.path d={rest} stroke="#3A3A3A" className="bring-seg" {...draw(0.9, 0.9)} />
        {segs.map((s) => <motion.path key={s.i} d={s.d} stroke={s.c} className="bring-seg" {...draw(1 + s.i * 0.08, 0.5)} />)}
        <path d={arc(29, START, START + SWEEP)} className="bring-in-base" />
        <motion.path d={arc(29, START, usedEnd)} className="bring-used" {...draw(1.2, 1.4)} />
        <motion.path d={arc(29, usedEnd + 3, usedEnd + 14)} className="bring-tick" {...draw(2.5, 0.4)} />
      </motion.g>
      <motion.g initial={reduce ? false : { opacity: 0, y: 3 }} animate={open ? { opacity: 1, y: 0 } : {}} transition={{ duration: 0.6, delay: 1.4 }}>
        <text x="120" y="50" className="bring-total">{show(total)}</text>
        <text x="120" y="58" className="bring-label">{labels.total}</text>
        <text x="52" y="47" className="bring-side-l">{labels.unallocated}</text>
        <text x="52" y="56" className="bring-side-v">{show(unallocated)}</text>
        <text x="188" y="47" className="bring-side-l">{labels.used}</text>
        <text x="188" y="56" className="bring-side-v">{show(used.text)}</text>
      </motion.g>
    </svg>
  );
}
