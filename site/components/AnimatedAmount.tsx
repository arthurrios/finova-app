'use client';
import { useEffect, useRef, useState } from 'react';
import { animate, useReducedMotion } from 'motion/react';
import type { Dict } from '@/lib/content';
import { formatMoney } from '@/lib/content';
import { useHide } from './Hide';

/** Tweens from the last shown value to the new one. First mount counts up from `from`. */
export function AnimatedAmount({ value, d, from = 0, duration = 0.9, delay = 0 }: { value: number; d: Dict; from?: number; duration?: number; delay?: number }) {
  const reduce = useReducedMotion();
  const last = useRef(reduce ? value : from);
  const [shown, setShown] = useState(reduce ? value : from);
  const { hidden } = useHide();

  useEffect(() => {
    if (reduce) {
      last.current = value;
      setShown(value);
      return;
    }
    const controls = animate(last.current, value, {
      duration,
      delay,
      ease: [0.22, 1, 0.36, 1],
      onUpdate: (v) => {
        last.current = v;
        setShown(v);
      },
    });
    return () => controls.stop();
  }, [value, reduce, duration, delay]);

  if (hidden) return <span className="masked">●●●●●●</span>;
  return <span className="num">{formatMoney(shown, d)}</span>;
}
