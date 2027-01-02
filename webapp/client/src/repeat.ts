// How a transaction repeats: the same rules, text and ids as RepeatRule and RepeatSeries on the phones
// (docs/sync-wire-format.md, `repeat_rule`). Days are yyyy-mm-dd. Only plain functions.
import { addMonths, dayIn, dayOf, monthOf } from './model';

/** Where a day on a Saturday or a Sunday goes. Holidays are not known. */
export type Weekend = 'exact' | 'next' | 'previous';
/** `days`: 1 to 31, and 32 for the last workday. Empty for weeks: they keep the weekday of the first day. */
export interface Pattern { unit: 'w' | 'm'; every: number; days: number[]; until?: string }
export interface Rule extends Pattern { group: string; from: string; lane: string }
export interface Turn { /** Before any move off a weekend. The last workday is the last day of its month here. */ day: string; lane: string }
/** How far an edit goes. */
export type Scope = 'one' | 'later' | 'all';

export const LAST = 32;
const token = (d: number) => (d === LAST ? 'W' : String(d));
const number = (day: string) => day.replaceAll('-', '');
const iso = (n: string) => (/^\d{8}$/.test(n) ? `${n.slice(0, 4)}-${n.slice(4, 6)}-${n.slice(6)}` : '');
export const plusDays = (day: string, n: number) => { const d = new Date(`${day}T00:00:00Z`); d.setUTCDate(d.getUTCDate() + n); return d.toISOString().slice(0, 10); };
const weekend = (day: string) => [0, 6].includes(new Date(`${day}T00:00:00Z`).getUTCDay());
export function adjust(day: string, rule: Weekend): string { let d = day; if (rule !== 'exact') while (weekend(d)) d = plusDays(d, rule === 'next' ? 1 : -1); return d; }
/** The day a row is shown on. */
export const landing = (t: Turn, rule: Weekend) => adjust(t.day, t.lane === 'W' ? 'previous' : rule);

export const textOf = (r: Rule) => ['1', r.group, r.unit + r.every, r.days.map(token).join(), number(r.from), r.until ? number(r.until) : '', r.lane].join('|');
/** Nothing for a rule of a newer phone: such rows stay as they are. */
export function ruleOf(text: unknown): Rule | undefined {
  const p = typeof text === 'string' ? text.split('|') : [];
  if (p.length !== 7 || p[0] !== '1' || !p[1] || !/^[wm][1-9]\d*$/.test(p[2])) return undefined;
  const days = p[3].split(',').filter(Boolean).map((d) => (d === 'W' ? LAST : /^\d+$/.test(d) && Number(d) >= 1 && Number(d) <= 31 ? Number(d) : 0));
  if (days.includes(0) || (p[2][0] === 'm' && !days.length) || !iso(p[4]) || (p[5] && !iso(p[5]))) return undefined;
  return { group: p[1], unit: p[2][0] as 'w' | 'm', every: Number(p[2].slice(1)), days, from: iso(p[4]), ...(p[5] ? { until: iso(p[5]) } : {}), lane: p[6] };
}
/** Every month on one day without an end is what the phones always had. Its rows need no rule. */
export const isPlain = (p: Pattern, date: string) => p.unit === 'm' && p.every === 1 && !p.until && p.days.length === 1 && p.days[0] === dayOf(date);
export const samePattern = (a: Pattern, b: Pattern) => a.unit === b.unit && a.every === b.every && (a.until ?? '') === (b.until ?? '') && a.days.join() === b.days.join();

/** The days of a repeat that began on `from`, from `first` through `last`. */
export function turns(p: Pattern, from: string, first: string, last: string): Turn[] {
  const low = first > from ? first : from, high = p.until && p.until < last ? p.until : last, out: Turn[] = [];
  if (p.unit === 'w') {
    const step = 7 * p.every;
    for (let day = from; day <= high; day = plusDays(day, step)) if (day >= low) out.push({ day, lane: String(Math.floor((dayOf(day) - 1) / step)) });
    return out;
  }
  for (let m = monthOf(from); `${m}-01` <= high; m = addMonths(m, p.every)) for (const d of p.days) {
    const t = { day: dayIn(m, d === LAST ? 31 : d), lane: token(d) }, at = landing(t, 'exact');
    if (at >= low && at <= high) out.push(t);
  }
  return out.sort((a, b) => a.day.localeCompare(b.day) || a.lane.localeCompare(b.lane));
}
/** The next days to show in the form, as they will be saved. */
export const nextDays = (p: Pattern, date: string, rule: Weekend, n = 3) => (p.unit === 'm' && !p.days.length ? [] : turns(p, date, date, dayIn(addMonths(monthOf(date), 48), 31)).slice(0, n).map((t) => landing(t, rule)));

/** What the phones keep in `business_day_rule`. */
const WEEKEND: Record<string, Weekend> = { nextBusinessDay: 'next', previousBusinessDay: 'previous' };
export const weekendOf = (v: unknown): Weekend => WEEKEND[String(v)] ?? 'exact';
export const weekendKey = (w: Weekend) => Object.keys(WEEKEND).find((k) => WEEKEND[k] === w) ?? 'exact';
/** Two days of a repeat can land on one date. Each has its own second, or the iPhone takes one for a copy. */
export const secondsOf = (lane: string) => (lane === 'W' ? 32 : Number(lane) || 0);
