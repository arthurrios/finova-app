'use client';
import { motion, useReducedMotion, useScroll, useTransform } from 'motion/react';

const ease = [0.22, 1, 0.36, 1] as const;

/**
 * Inner-page heroes: each part rises in after the one before it (i = order), from a slight blur.
 * With `drift`, the part also moves up a little slower than the page as you scroll, so the hero has depth.
 */
export function HeroIn({ children, i = 0, className, drift }: { children: React.ReactNode; i?: number; className?: string; drift?: boolean }) {
  const reduce = useReducedMotion();
  const { scrollY } = useScroll();
  const y = useTransform(scrollY, [0, 700], [0, reduce || !drift ? 0 : -70]);
  const rise = (
    <motion.div
      className={drift ? undefined : className}
      initial={reduce ? false : { opacity: 0, y: 28, filter: 'blur(8px)' }}
      animate={{ opacity: 1, y: 0, filter: 'blur(0px)', transitionEnd: { filter: 'none' } }}
      transition={{ duration: 0.9, ease, delay: 0.1 + i * 0.12 }}
    >
      {children}
    </motion.div>
  );
  // The drift is on an outer box, so it never fights the rise animation for the same transform.
  return drift ? <motion.div className={className} style={{ y }}>{rise}</motion.div> : rise;
}
