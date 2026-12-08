'use client';
import { useRef } from 'react';
import { motion, useInView, useReducedMotion, useScroll, useTransform } from 'motion/react';

const ease = [0.22, 1, 0.36, 1] as const;

/**
 * Thin rings behind a graphic, in the spirit of Mastercard's orbit lines. They draw themselves the
 * first time they come into view, then turn a little as the page scrolls.
 * `rings`: two tilted ellipses around a phone. `pill`: one long rounded outline behind a card.
 */
export function Orbit({ kind = 'rings', tone = 'dark', className }: { kind?: 'rings' | 'pill'; tone?: 'dark' | 'light'; className?: string }) {
  const ref = useRef<HTMLDivElement>(null);
  const reduce = useReducedMotion();
  const seen = useInView(ref, { once: true, amount: 0.3 });
  const { scrollYProgress } = useScroll({ target: ref, offset: ['start end', 'end start'] });
  const turn = useTransform(scrollYProgress, [0, 1], reduce ? [0, 0] : [-14, 14]);
  const turnBack = useTransform(turn, (v) => -v * 0.6);
  const stroke = tone === 'dark' ? 'rgba(240, 139, 242, 0.45)' : 'rgba(165, 47, 168, 0.32)';
  const draw = (delay: number) => ({
    initial: { pathLength: reduce ? 1 : 0, opacity: reduce ? 1 : 0 },
    animate: seen ? { pathLength: 1, opacity: 1 } : {},
    transition: { pathLength: { duration: 1.8, delay, ease }, opacity: { duration: 0.3, delay } },
  });

  return (
    <div ref={ref} className={`orbit orbit-${kind} ${className ?? ''}`} aria-hidden="true">
      {kind === 'rings' ? (
        <>
          <motion.svg viewBox="0 0 400 400" style={{ rotate: turn }}>
            <motion.ellipse cx="200" cy="200" rx="196" ry="120" fill="none" stroke={stroke} strokeWidth="1" vectorEffect="non-scaling-stroke" {...draw(0.2)} />
          </motion.svg>
          <motion.svg viewBox="0 0 400 400" style={{ rotate: turnBack }}>
            <motion.ellipse cx="200" cy="200" rx="150" ry="196" fill="none" stroke={stroke} strokeWidth="1" vectorEffect="non-scaling-stroke" {...draw(0.5)} />
            <motion.circle cx="350" cy="200" r="4" fill={tone === 'dark' ? '#F08BF2' : '#DA4BDD'} initial={{ opacity: 0 }} animate={seen ? { opacity: 1 } : {}} transition={{ delay: 1.6 }} />
          </motion.svg>
        </>
      ) : (
        <motion.svg viewBox="0 0 600 300" preserveAspectRatio="none" style={{ rotate: turn }}>
          <motion.rect x="2" y="2" width="596" height="296" rx="148" fill="none" stroke={stroke} strokeWidth="1" vectorEffect="non-scaling-stroke" {...draw(0.1)} />
        </motion.svg>
      )}
    </div>
  );
}
