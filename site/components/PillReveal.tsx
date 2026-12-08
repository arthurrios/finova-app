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
