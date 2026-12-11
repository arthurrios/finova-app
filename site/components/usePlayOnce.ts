'use client';
import { useEffect, useState, type RefObject } from 'react';

/**
 * Play-once state for a small motion. The page is rendered in its final state; only when scripts
 * run and the visitor has not asked for reduced motion is it "armed" (start state), then it plays
 * once when the element is half on screen.
 */
export type PlayState = 'final' | 'armed' | 'play';

export function usePlayOnce(ref: RefObject<HTMLElement | null>, threshold = 0.5): PlayState {
  const [state, setState] = useState<PlayState>('final');
  useEffect(() => {
    const el = ref.current;
    if (!el || window.matchMedia('(prefers-reduced-motion: reduce)').matches) return;
    setState('armed');
    const io = new IntersectionObserver(([e]) => {
      if (!e.isIntersecting) return;
      io.disconnect();
      // Two frames, so the start state is painted before the transitions begin.
      requestAnimationFrame(() => requestAnimationFrame(() => setState('play')));
    }, { threshold });
    io.observe(el);
    return () => io.disconnect();
  }, [ref, threshold]);
  return state;
}
