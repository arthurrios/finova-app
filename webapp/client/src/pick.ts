// Which slice of the budget ring is lit. The ring and the allocation rows share it, so each one answers to the other.
// It lives outside the store: moving the mouse redraws only the ring and the rows.
import { useEffect, useSyncExternalStore } from 'react';

export const FREE = '\0free';
export const tagKey = (name: string) => `\0tag:${name}`;
export interface Slice { key: string; from: number; to: number }

let state: { hover: string | null; pinned: string | null } = { hover: null, pinned: null };
const listeners = new Set<() => void>();
const set = (to: Partial<typeof state>) => {
  const next = { ...state, ...to };
  if (next.hover === state.hover && next.pinned === state.pinned) return;
  state = next;
  listeners.forEach((f) => f());
};
export const hover = (key: string | null) => set({ hover: key });
export const pin = (key: string | null) => set({ pinned: key, hover: null });
const subscribe = (f: () => void) => { listeners.add(f); return () => { listeners.delete(f); }; };
export const usePick = () => { const s = useSyncExternalStore(subscribe, () => state); return { ...s, lit: s.hover ?? s.pinned }; };

/** A tap anywhere else, or Escape, turns the slice off. */
export function useUnpin() {
  useEffect(() => {
    const away = (e: PointerEvent) => { if (!(e.target as Element).closest?.('[data-pick]')) pin(null); };
    const key = (e: KeyboardEvent) => { if (e.key === 'Escape') pin(null); };
    document.addEventListener('pointerdown', away);
    document.addEventListener('keydown', key);
    return () => { document.removeEventListener('pointerdown', away); document.removeEventListener('keydown', key); pin(null); };
  }, []);
}

/** The slice at an angle (0 is the top, clockwise). A finger is wide, so near a thin slice it takes the closest middle. */
export function sliceAt(slices: Slice[], angle: number, touch: boolean): string | null {
  const exact = slices.find((s) => angle >= s.from && angle < s.to)?.key ?? null;
  if (!touch) return exact;
  const far = (s: Slice) => { const d = Math.abs((s.from + s.to) / 2 - angle); return Math.min(d, 2 * Math.PI - d); };
  const thin = slices.filter((s) => s.to - s.from < 0.2 && far(s) < 0.16).sort((a, b) => far(a) - far(b))[0];
  return thin?.key ?? exact;
}
