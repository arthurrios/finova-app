// Ready-made splits: one choice that fills in the parts of every total. rules.md of all-wallets, section 11.
import type { Slot } from './split';

export type Preset = { kind: 'none' } | { kind: 'one'; id: string } | { kind: 'equal' } | { kind: 'percent'; of: Record<string, number> };
export const NONE: Preset = { kind: 'none' };
export const text = (p: Preset) => (p.kind === 'one' ? `one:${p.id}` : p.kind === 'equal' ? 'equal' : p.kind === 'percent' ? `percent:${Object.keys(p.of).filter((k) => p.of[k] > 0).sort().map((k) => `${k}=${p.of[k]}`).join()}` : '');
/** What is saved, with `known` the accounts there are. Anything that is not understood splits nothing. */
export function read(saved: string, known: string[]): Preset {
  if (saved === 'equal') return { kind: 'equal' };
  if (saved.startsWith('one:') && known.includes(saved.slice(4))) return { kind: 'one', id: saved.slice(4) };
  if (!saved.startsWith('percent:')) return NONE;
  const of: Record<string, number> = {};
  for (const x of saved.slice(8).split(',')) { const [, id, n] = /^([^=]+)=(\d{1,3})$/.exec(x) ?? []; if (!id || !Number(n)) return NONE; of[id] = Number(n); }
  return total(of) <= 100 ? { kind: 'percent', of } : NONE;
}
const total = (of: Record<string, number>) => Object.values(of).reduce((a, b) => a + b, 0);
export const accounts = (x: Slot) => (x.key === 'main' ? ['main'] : x.wallets);

/** The parts of a total, each in the money of its slot. `sum` in cents of the main currency. */
export function fill(p: Preset, slots: Slot[], sum: number): number[] {
  const all = slots.reduce((a, x) => a + accounts(x).length, 0), full = p.kind === 'equal' ? all : p.kind === 'percent' ? 100 : 1;
  const share = slots.map((x) => (p.kind === 'equal' ? accounts(x).length : p.kind === 'percent' ? accounts(x).reduce((a, id) => a + (p.of[id] ?? 0), 0) : p.kind === 'one' && accounts(x).includes(p.id) ? 1 : 0));
  const parts = share.map((n) => Math.floor((sum * n) / full));
  // The cents that are left go to the first ones, when the shares are the whole.
  if (share.reduce((a, b) => a + b, 0) === full) { let left = sum - parts.reduce((a, b) => a + b, 0); for (let i = 0; left > 0; i = (i + 1) % parts.length) if (share[i]) { parts[i]++; left--; } }
  // Another currency rounds down to its own cents. The first account in the main one takes what that leaves.
  let left = 0;
  slots.forEach((x, i) => { if (x.rate === 1) return; const own = x.rate ? Math.floor(parts[i] / x.rate + 1e-9) : 0; if (x.rate) left += parts[i] - own * x.rate; parts[i] = own; });
  const first = slots.findIndex((x, i) => x.rate === 1 && share[i]);
  if (first >= 0) parts[first] += Math.floor(left + 1e-6);
  return parts;
}
/** The parts are what the choice gives, so nobody moved them. Equal also among only those that have one: a wallet can be newer. Not for one alone: that is all in one wallet. */
export function follows(p: Preset, slots: Slot[], parts: number[], sum: number): boolean {
  const same = (q: number[], r: number[]) => q.length === r.length && q.every((c, i) => c === r[i]);
  if (same(fill(p, slots, sum), parts)) return true;
  const some = slots.filter((_, i) => parts[i] > 0);
  return p.kind === 'equal' && some.length > 1 && same(fill(p, some, sum), parts.filter((c) => c > 0));
}
/** The percentages to start from: of the parts as they are, or about equal. */
export function percents(slots: Slot[], parts: number[], sum: number): Record<string, number> {
  const has = sum > 0 && parts.some((c) => c > 0), ids = slots.flatMap(accounts);
  const out = (v: number[]) => { const missing = 100 - v.reduce((a, b) => a + b, 0), first = v.findIndex((n) => n > 0); return v.map((n, i) => (i === first ? n + missing : n)); };
  if (!has) return Object.fromEntries(ids.map((id, i) => [id, Math.floor(100 / ids.length) + (i < 100 % ids.length ? 1 : 0)]));
  // All of it is in wallets: then the whole percents make 100 too.
  const own = slots.map((x, i) => Math.floor(((parts[i] * x.rate) / sum) * 100 + 1e-9)), full = slots.reduce((a, x, i) => a + parts[i] * x.rate, 0) >= sum - slots.length;
  return Object.fromEntries((full ? out(own) : own).map((n, i) => [accounts(slots[i])[0], n]));
}
/** A slot's percent, never more than the others leave. */
export function setPercent(of: Record<string, number>, x: Slot, n: number): Record<string, number> {
  const rest = Object.fromEntries(Object.entries(of).filter(([id]) => !accounts(x).includes(id)));
  return { ...rest, [accounts(x)[0]]: Math.max(0, Math.min(Math.round(n), 100 - total(rest))) };
}
export const percentOf = (of: Record<string, number>, x: Slot) => accounts(x).reduce((a, id) => a + (of[id] ?? 0), 0);
