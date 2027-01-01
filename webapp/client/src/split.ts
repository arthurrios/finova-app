// A total, and how it is divided between the wallets. The sums of the split window, without the screen.
// The rules: all-wallets/rules.md of the project, section 3, "The split form".
import { partsOf, planned } from './all';
import { addMonths, budgetMonth, monthOf, type Data, type Month, type Purse, type View } from './model';
import { digits } from './real';
import { walletsOf } from './views';
import { AHEAD, planKey, type Later } from './write';

/** One plan that can be given a part. `cat` is "" for the limit of the month. Money in `currency`. */
export interface Slot { /** "main", or where the plan is kept (planKey). */ key: string; name: string; currency: string; wallets: string[]; shared?: boolean; cents: number; used: number; /** Cents of the main currency for one of this one's. 0: not known. */ rate: number; color: string }
export const MAIN = 'main';
const COLORS = ['var(--mag)', '#2A9DB0', '#F0A020', '#5B7CFA', '#2E9E5B', '#E4572E', '#8D6E63', '#9AA02C'];

/** `view`: only the plans that its wallets follow, and its own total. */
export function slotsOf(data: Data, m: Month, cat: string, sign: (cur: string) => string, view?: View | null): { slots: Slot[]; /** Of archived wallets: part of the sum, and nobody can change it. */ fixed: number; typed: number } {
  const main = data.wallets.find((w) => w.main)!, parts = partsOf(data, m);
  const rate = (cur: string) => (cur === main.currency ? 1 : (data.rates[cur] ?? 0) * 10 ** (digits(main.currency) - digits(cur)));
  const of = (p: { budget: number; cats: Map<string, number> }) => (cat ? p.cats.get(cat) ?? 0 : p.budget);
  const inMonth = (t: { date: string; month?: Month; cat: string }) => (cat ? t.cat === cat && budgetMonth(t as Data['txs'][number]) === m : monthOf(t.date) === m);
  const spent = (ids: string[], closed?: string) => [...data.txs.filter((t) => ids.includes(t.wallet)), ...(closed ? (data.closed ?? []).filter((t) => t.was!.cur === closed && !parts.some((p) => p.kind === 'own' && !p.wallets.length && data.purses?.some((x) => x.wallet === t.wallet))) : [])].reduce((a, t) => (t.cents < 0 && !t.transfer && inMonth(t) ? a - t.cents : a), 0);
  const slots: Slot[] = [], done = new Set<string>();
  for (const w of data.wallets) {
    if (done.has(w.id)) continue;
    const shared = parts.find((p) => p.kind === 'shared' && p.wallets.includes(w.id)), own = parts.find((p) => p.kind !== 'shared' && p.wallets.includes(w.id));
    const ids = shared?.wallets ?? [w.id], part = shared ?? own;
    for (const id of ids) done.add(id);
    slots.push({ key: w.main ? MAIN : shared ? w.currency : planKey({ currency: w.currency, wallet: w.id }), name: ids.length > 1 ? `All ${sign(w.currency).trim()} wallets` : w.name, currency: w.currency, wallets: ids, ...(shared ? { shared: true } : {}), cents: part ? of(part) : 0, used: spent(ids, shared ? w.currency : undefined), rate: rate(w.currency), color: COLORS[slots.length % COLORS.length] });
  }
  const total = data.purses?.find((p) => (view ? p.view === view.id : p.total)), ids = view && walletsOf(data, view).map((w) => w.id);
  return { slots: ids ? slots.filter((x) => x.wallets.some((w) => ids.includes(w))) : slots, fixed: ids ? 0 : parts.filter((p) => !p.wallets.length).reduce((a, p) => a + of(p) * rate(p.currency), 0), typed: of(planned(total, m)) };
}

/** `total` null: nothing typed, so the total is the sum. `parts` in the money of each slot. */
export interface Split { total: number | null; parts: number[] }
export const sumOf = (s: Split, slots: Slot[], fixed: number) => s.parts.reduce((a, c, i) => a + c * slots[i].rate, fixed);
/** The most that one part can have: what the others left. In the main currency. */
export const mostOf = (s: Split, slots: Slot[], fixed: number, i: number) => (s.total == null ? Infinity : Math.max(0, s.total - sumOf(s, slots, fixed) + s.parts[i] * slots[i].rate));
/** Parts that are already above the total take it along. */
export const open = (typed: number, slots: Slot[], fixed: number): Split => { const parts = slots.map((x) => x.cents); return { total: typed > 0 ? Math.max(typed, Math.round(sumOf({ total: null, parts }, slots, fixed))) : null, parts }; };
/** A total is never under its parts. */
export const setTotal = (s: Split, slots: Slot[], fixed: number, cents: number | null): Split => ({ ...s, total: cents ? Math.max(cents, Math.round(sumOf(s, slots, fixed))) : null });
const put = (s: Split, i: number, cents: number): Split => ({ ...s, parts: s.parts.map((c, k) => (k === i ? cents : c)) });
/** Half a cent: sums of converted money are not whole. */
const fits = (x: number, most: number) => x <= most + 0.5;
/** An amount in the main currency as a part, in the slot's money. Rounded down when rounding up would not fit. */
function into(slot: Slot, main: number, most: number) { const c = Math.round(main / slot.rate); return fits(c * slot.rate, most) ? c : Math.max(0, Math.floor(most / slot.rate + 1e-9)); }

/** A typed part, in the slot's money. `over`: what was asked, when it did not fit and the most was used. */
export function typePart(s: Split, slots: Slot[], fixed: number, i: number, cents: number): { split: Split; over?: number } {
  const most = mostOf(s, slots, fixed, i);
  if (!slots[i].rate || fits(cents * slots[i].rate, most)) return { split: put(s, i, cents) };
  return { split: put(s, i, into(slots[i], most, most)), over: cents };
}
/** The part as it was asked, with a total that has room for it. */
export function makeRoom(s: Split, slots: Slot[], fixed: number, i: number, cents: number): Split { const next = put(s, i, cents); return { ...next, total: Math.round(sumOf(next, slots, fixed)) }; }

/** Round steps of about 1/200 of the total: 1, 2, 5 or 10 times a power of ten, and never under one whole unit. */
export function stepOf(total: number, unit: number) { const r = total / 200, p = 10 ** Math.floor(Math.log10(r || 1)); return Math.max(unit, [1, 2, 5, 10].map((k) => k * p).find((k) => k >= r - 1e-9) ?? unit); }
/** A slider at `main`, in the main currency: in round steps, and exactly on the most at the end. */
export function slide(s: Split, slots: Slot[], fixed: number, i: number, main: number, unit: number): Split {
  if (s.total == null || !slots[i].rate) return s;
  const most = mostOf(s, slots, fixed, i), step = stepOf(s.total, unit), near = Math.round(main / step) * step, v = near > most || most - near < step / 2 ? most : Math.max(0, near);
  return put(s, i, into(slots[i], v, most));
}

export interface PlanEdit { key: string; cents: number }
/** Amounts of one month and category, and how far they go. */
export interface PlanSet { m: Month; cat: string; edits: PlanEdit[]; later: Later }
/** The same change on made-up data. Real data goes through write.ts. */
export function putPlan(d: Data, m: Month, cat: string, { key, cents }: PlanEdit, later: boolean): Data {
  if (key === MAIN) {
    if (!cat) { const budgets = { ...d.budgets, [m]: cents }; if (later) for (const k of [...Object.keys(budgets), ...(cents ? Array.from({ length: AHEAD }, (_, n) => addMonths(m, n + 1)) : [])]) if (k > m) budgets[k] = cents; return { ...d, budgets }; }
    const allocations = { ...d.allocations, [m]: d.allocations[m] ?? {} };
    for (const k of Object.keys(allocations)) if (k === m || (later && k > m)) { const { [cat]: _old, ...rest } = allocations[k]; allocations[k] = cents ? { ...rest, [cat]: cents } : rest; }
    return { ...d, allocations };
  }
  const id = key.startsWith('wallet:') ? key.slice(7) : undefined, view = key.startsWith('view:') ? key.slice(5) : undefined, all = d.purses ?? [], main = d.wallets.find((w) => w.main)!;
  const p: Purse = all.find((x) => planKey(x) === key) ?? { currency: id ? d.wallets.find((w) => w.id === id)!.currency : key === 'all' || view ? main.currency : key, ...(id ? { wallet: id } : view ? { view } : key === 'all' ? { total: true } : {}), budgets: {}, plans: [] };
  const next: Purse = cat ? { ...p, plans: [...p.plans.filter((x) => x.cat !== cat || (later ? x.month < m : x.month !== m || x.on)), { month: m, cat, cents, on: later }] } : { ...p, budgets: { ...(later ? Object.fromEntries(Object.entries(p.budgets).filter(([k]) => k < m)) : { [addMonths(m, 1)]: planned(p, m).budget, ...p.budgets }), [m]: cents } };
  return { ...d, purses: [...all.filter((x) => planKey(x) !== key), next] };
}
