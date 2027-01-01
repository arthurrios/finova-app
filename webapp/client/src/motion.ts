// Motion that CSS can not do alone. Same rules as MicroInteraction.swift in the phone app: short,
// and with "reduce motion" on nothing moves.
import { useEffect, useLayoutEffect, useRef, useState, type RefObject } from 'react';

const calm = () => matchMedia('(prefers-reduced-motion: reduce)').matches;
const ease = (t: number) => 1 - (1 - t) ** 3;

/** Goes from the numbers on screen to the new ones. The first time it starts at `from`. */
export function useTween(target: number[], from?: number, ms = 450): number[] {
  const key = target.join();
  const now = useRef(from == null || calm() ? target : target.map(() => from));
  const [, draw] = useState(0);
  useEffect(() => {
    const start = now.current, end = key === '' ? [] : key.split(',').map(Number);
    if (calm() || start.join() === key) { now.current = end; draw((n) => n + 1); return; }
    const old = end.map((v, i) => start[i] ?? start[start.length - 1] ?? v);
    const t0 = performance.now();
    let id = requestAnimationFrame(function step(t) {
      const k = Math.min(Math.max((t - t0) / ms, 0), 1);
      now.current = end.map((v, i) => old[i] + (v - old[i]) * ease(k));
      draw((n) => n + 1);
      if (k < 1) id = requestAnimationFrame(step);
    });
    return () => cancelAnimationFrame(id);
  }, [key, ms]);
  // A month with another number of days: fill up until the next frame.
  return target.map((v, i) => now.current[i] ?? now.current[now.current.length - 1] ?? v);
}

let leaving: { kind: string; ghost: HTMLElement } | null = null;
/**
 * Lets a drawer, window or menu leave with a motion after React has removed it: a copy slides away.
 * A drawer that takes the place of another one (Previous and Next) does not slide again.
 */
export function useLeave(ref: RefObject<HTMLElement | null>, kind: 'drawer' | 'modal' | 'pop') {
  useLayoutEffect(() => {
    const node = ref.current!;
    if (leaving?.kind === kind) { leaving.ghost.remove(); leaving = null; node.parentElement!.dataset.still = ''; }
    return () => {
      const box = node.parentElement!, home = node.closest('.app');
      if (!home || calm()) return;
      const ghost = box.cloneNode(true) as HTMLElement;
      const body = node.querySelector('.dbody')?.scrollTop ?? 0;
      delete ghost.dataset.still;
      ghost.dataset.leave = '';
      ghost.inert = true;
      ghost.querySelectorAll('[id]').forEach((e) => e.removeAttribute('id'));
      ghost.querySelectorAll('[role]').forEach((e) => e.removeAttribute('role'));
      // A menu hangs from its button, so its copy stays there too.
      (kind === 'pop' ? box.parentElement ?? home : home).append(ghost);
      ghost.scrollTop = box.scrollTop;
      const copy = ghost.querySelector('.dbody');
      if (copy) copy.scrollTop = body;
      const mine = { kind, ghost };
      leaving = mine;
      queueMicrotask(() => { if (leaving === mine) leaving = null; if (node.isConnected) ghost.remove(); });
      setTimeout(() => ghost.remove(), 240);
    };
  }, [ref, kind]);
}
