// An allocation made from something that repeats: the same amount and the same repeat (AllocationDrafts and AllocationRepeats on the phones).
import { addMonths, budgetMonth, dayIn, monthOf, type Data, type Missing, type Month } from './model';
import { turns, type Pattern } from './repeat';

/** How far ahead a repeat is made. */
const AHEAD = 36;
/** `pattern`: by month it has no day, because its amount is for the whole month. `perTime`: for each week of a repeat by weeks. */
export interface Like { pattern: Pattern; start: string; perTime: number; months: { m: Month; times: number }[]; /** Every month, without an end. */ plain: boolean }

/** From this month on, never before. Nothing when no day is left. */
export function like(p: Pattern, date: string, today: string, cents: number): Like | undefined {
  const low = monthOf(date) > monthOf(today) ? date : `${monthOf(today)}-01`, first = turns(p, date, low, dayIn(addMonths(monthOf(low), 48), 31))[0]?.day;
  if (!first) return undefined;
  const byWeek = p.unit === 'w', last = p.until && turns(p, date, date, p.until).at(-1)?.day, start = byWeek ? first : `${monthOf(first)}-01`;
  const pattern: Pattern = byWeek ? p : { unit: 'm', every: p.every, days: [1], ...(last ? { until: dayIn(monthOf(last), 31) } : {}) }, count = new Map<Month, number>();
  for (const t of turns(pattern, start, start, dayIn(addMonths(monthOf(first), AHEAD), 31))) count.set(monthOf(t.day), (count.get(monthOf(t.day)) ?? 0) + 1);
  return { pattern, start, perTime: cents * (byWeek ? 1 : Math.max(1, p.days.length)), months: [...count].map(([m, times]) => ({ m, times })), plain: !byWeek && p.every === 1 && !p.until };
}
/** For a repeating or installment expense that has no allocation in `month`. */
export function likeMissing(d: Data, x: Missing, month: Month, today: string): Like | undefined {
  const t = d.txs.find((y) => y.id === x.id);
  if (!t) return undefined;
  const of = t.series ? d.txs.filter((y) => y.series === t.series) : [t], last = of.map(budgetMonth).sort().at(-1)!;
  if (t.installment) return like({ unit: 'm', every: 1, days: [1], until: dayIn(last, 31) }, `${month}-01`, today, x.cents);
  if (t.pattern?.unit !== 'w') return like({ unit: 'm', every: t.pattern?.every ?? 1, days: [1], ...(t.pattern?.until ? { until: dayIn(last, 31) } : {}) }, `${month}-01`, today, x.cents);
  return like(t.pattern, t.date, today, Math.ceil(x.cents / Math.max(1, of.filter((y) => budgetMonth(y) === month).length)));
}
