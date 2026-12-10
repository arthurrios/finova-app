'use client';
import type { ReactNode } from 'react';
import { motion, useReducedMotion } from 'motion/react';

/** Fades and lifts its children in once, when they scroll into view. */
export function Reveal({ children, className, delay = 0, as = 'div' }: { children: ReactNode; className?: string; delay?: number; as?: 'div' | 'li' }) {
  const reduce = useReducedMotion();
  const M = as === 'li' ? motion.li : motion.div;
  return (
    <M className={className} initial={reduce ? false : { opacity: 0, y: 24 }} whileInView={{ opacity: 1, y: 0 }}
      viewport={{ once: true, margin: '-80px' }} transition={{ duration: 0.7, ease: [0.22, 1, 0.36, 1], delay }}>
      {children}
    </M>
  );
}
