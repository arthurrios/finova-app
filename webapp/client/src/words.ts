import type { Word } from './statement';

/** Pieces of text, which can be a letter or a whole line, as words. */
export function wordsOf(pieces: { t: string; x: number; y: number; w: number; size: number; end?: boolean }[]): Word[] {
  const out: Word[] = [];
  let open: Word | undefined;
  for (const p of pieces) {
    const h = p.size * 0.7, each = p.w / Math.max(1, p.t.length), y = p.y - h;
    for (const m of p.t.matchAll(/\S+|\s+/g)) {
      if (!m[0].trim()) { open = undefined; continue; }
      const x = p.x + m.index * each, w = m[0].length * each, high = Math.max(h, open?.h ?? 0);
      if (open && Math.abs(x - open.x - open.w) <= Math.max(1, 0.3 * high) && Math.abs(y + h / 2 - open.y - open.h / 2) <= 0.5 * high) { open.t += m[0]; open.w = Math.max(open.w, x + w - open.x); open.h = high; }
      else { open = { t: m[0], x, y, w, h }; out.push(open); }
    }
    if (p.end) open = undefined;
  }
  return out;
}
