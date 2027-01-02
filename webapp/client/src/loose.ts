// Months that lost their repeat, and the old copies they leave next to a repeat made again.
// The rules of the phones (LooseSeries.kt, LooseSeriesLinker.swift): rows in, a plan out.
import { goneOf, type Row } from './drive';
import { addMonths, dayIn, dayOf, monthOf, type Month } from './model';
import { monthFrom } from './real';
import { adjust, weekendOf } from './repeat';
import { AHEAD, change, dayFrom, dayValue, deleteTxs, derived, make, monthValue, onCard, statementFor, statement, type Change, type Ground } from './write';

type Kept = [id: string, row: Row];
export interface LinkPlan {
  kind: 'link';
  /** The opened row, which becomes the first one, and then the later months, one for each. */
  ids: string[]; from: Month; to: Month;
  /** Matching rows left alone: their month is already taken. */
  extra: number;
  /** Months to fill in if it repeats again. */
  missing: Month[];
  /** Another repeat with this name has some of these months: on another day the person picks, on the same day it can only be linked. */
  overlap: 'none' | 'other' | 'same';
}
export interface CopiesPlan {
  kind: 'copies'; ids: string[]; from: Month; to: Month; extra: number;
  /** Copies with another amount, each with its row of the repeat. */
  amounts: [copy: string, row: string][];
}
export type Repair = LinkPlan | CopiesPlan;

const num = (v: unknown) => (typeof v === 'number' ? v : 0), str = (v: unknown) => (typeof v === 'string' ? v : ''), yes = (v: unknown) => v === true || v === 1;
const planned = (r: Row) => dayFrom(r.unadjusted_date ?? r.date), day = (r: Row) => dayOf(planned(r));
const slot = (r: Row): Month => (r.series_period != null ? monthFrom(r.series_period) : r.budget_month_date != null ? monthFrom(r.budget_month_date) : monthOf(dayFrom(r.date)));
const parent = (r: Row) => str(r.parent_transaction_uuid), series = ([id, r]: Kept) => parent(r) || id;
const parts = (r: Row) => yes(r.has_installments) || !!num(r.installment_number) || !!num(r.total_installments);
const repeating = (r: Row) => yes(r.is_recurring) || (!!parent(r) && !parts(r));
const blocked = (r: Row) => !!str(r.wallet_transfer_uuid) || yes(r.is_statement_payment) || yes(r.is_credit_card_statement);
const sameItem = (a: Row, b: Row) => str(a.title).trim().toLowerCase() === str(b.title).trim().toLowerCase() && str(a.category) === str(b.category) && str(a.type) === str(b.type);
const sameMoney = (a: Row, b: Row) => str(a.credit_card_uuid) === str(b.credit_card_uuid) && str(a.fx_currency) === str(b.fx_currency);
const may = (g: Ground, r: Row, what: 'edit' | 'delete') => g.may?.(what, str(r.created_by_uid)) ?? true;
/** The first one that sorts before the others, by several reasons in order. */
const by = <T,>(...keys: ((x: T) => string | number | boolean)[]) => (a: T, b: T) => { for (const k of keys) { const x = k(a), y = k(b); if (x !== y) return x < y ? -1 : 1; } return 0; };

export function linkPlan(g: Ground, id: string): LinkPlan | undefined {
  const all = g.tables.transactions ?? new Map<string, Row>(), head = all.get(id);
  if (!head) return undefined;
  const heads = new Set([...all].filter(([k, r]) => parent(r) && parent(r) !== k).map(([, r]) => parent(r)));
  const loose = ([k, r]: Kept) => !blocked(r) && !heads.has(k) && !yes(r.is_recurring) && !parts(r) && (!parent(r) || !all.has(parent(r))) && may(g, r, 'edit');
  if (!loose([id, head])) return undefined;
  const on = day(head), first = slot(head);
  // A row that still names a lost first row belongs with the others that name it, or with rows on its own day:
  // a second salary on another day must not lend its months to the first one.
  const matches = [...all].filter(([k, r]) => k !== id && loose([k, r]) && sameItem(r, head) && sameMoney(r, head) && (!parent(r) || parent(r) === parent(head) || day(r) === on) && slot(r) >= first)
    .sort(by<Kept>(([, r]) => slot(r), ([, r]) => day(r) !== on, ([, r]) => num(r.amount) !== num(head.amount), ([k]) => k));
  const slots = new Set([first]), dates = new Set([monthOf(dayFrom(head.date))]), ids = [id];
  for (const [k, r] of matches) { const m = monthOf(dayFrom(r.date)); if (slots.has(slot(r)) || dates.has(m)) continue; slots.add(slot(r)); dates.add(m); ids.push(k); }
  // Only months that reach into the future are a lost repeat. Past rides and meals that share a name are not.
  const last = slot(all.get(ids.at(-1)!)!), now = monthOf(g.today);
  if (ids.length < 2 || last <= now) return undefined;
  const others = [...all].filter(([k, r]) => !ids.includes(k) && repeating(r) && sameItem(r, head));
  const busy = new Set(others.filter((x) => day(all.get(series(x)) ?? x[1]) === on).map(([, r]) => slot(r)));
  const missing: Month[] = [];
  for (let m = first; m <= addMonths(first > now ? first : now, AHEAD); m = addMonths(m, 1)) if (!slots.has(m) && !busy.has(m)) missing.push(m);
  return { kind: 'link', ids, from: first, to: last, extra: matches.length - ids.length + 1, missing, overlap: [...slots].some((m) => busy.has(m)) ? 'same' : others.some(([, r]) => slots.has(slot(r))) ? 'other' : 'none' };
}

/** No amount and no date changes. Months are added only when it repeats again. */
export function link(g: Ground, plan: LinkPlan, repeats: boolean): Change[] {
  const head = plan.ids[0], r = g.tables.transactions.get(head)!, out: Change[] = [], off = weekendOf(r.business_day_rule), card = str(r.credit_card_uuid), on = day(r);
  for (const id of plan.ids) out.push(change('transactions', id, { parent_transaction_uuid: head, ...(id === head ? { is_recurring: repeats } : {}) }));
  if (!repeats || plan.overlap === 'same') return out;
  // The value and the rate of another month stay there. The phones give a month its own.
  const same = Object.fromEntries(['title', 'category', 'type', 'amount', 'business_day_rule', 'fx_currency', 'fx_amount', 'fx_entry_rate_micros', 'fx_entry_rate_date', 'fx_fee_bps', 'fx_spread_micros'].filter((f) => r[f] != null).map((f) => [f, r[f]])) as Row;
  const removed = new Set([...goneOf(g.tables)].filter(([k, x]) => k.startsWith('transactions/') && parent(x) === head).map(([, x]) => slot(x)));
  for (const m of plan.missing) {
    if (removed.has(m)) continue;
    const date = dayIn(m, on), st = card ? statement(g, card, monthOf(statementFor(g, card, date)), out) : undefined;
    out.push(make('transactions', derived(`txinstance|${head}|${m.replace('-', '')}`), { ...same, date: dayValue(adjust(date, off)), unadjusted_date: dayValue(date), budget_month_date: monthValue(m), series_period: monthValue(m), is_recurring: false, has_installments: false, parent_transaction_uuid: head, ...(st ? onCard(card, st.id) : {}) }));
  }
  return out;
}

/** A copy made by hand can be on a day that a weekend moved. */
const REACH = 3;
const FX = ['fx_currency', 'fx_amount', 'fx_rate_micros', 'fx_rate_date', 'fx_rate_source', 'fx_locked_at', 'fx_entry_rate_micros', 'fx_entry_rate_date', 'fx_is_received', 'fx_fee_bps', 'fx_spread_micros'];
const differs = (row: Row, copy: Row) => (str(row.fx_currency) && str(row.fx_currency) === str(copy.fx_currency)
  ? ['fx_amount', 'fx_fee_bps', 'fx_spread_micros'].some((f) => num(row[f]) !== num(copy[f])) || (yes(copy.fx_is_received) && num(copy.amount) !== num(row.amount))
  : num(row.amount) !== num(copy.amount) || !!str(row.fx_currency) !== !!str(copy.fx_currency));

/** The old copies next to the repeat of a row. Only from today on: a past row is money that moved. */
function besides(g: Ground, id: string): CopiesPlan | undefined {
  const all = g.tables.transactions, opened = all.get(id), goesOn = (x: Kept) => !!str(x[1].repeat_rule) || yes(all.get(series(x))?.is_recurring);
  if (!opened || !repeating(opened) || !goesOn([id, opened])) return undefined;
  const own = series([id, opened]), split = new Set([...(g.tables.wallet_entries ?? [])].map(([, r]) => str(r.split_of_tx_uuid)).filter(Boolean));
  // Money that is linked to a family group stays too: its other side is somewhere else.
  const copies = [...all].filter((x) => { const [k, r] = x; return series(x) !== own && !blocked(r) && !split.has(k) && !str(r.family_transfer) && !goesOn(x) && !parts(r) && sameItem(r, opened) && sameMoney(r, opened) && planned(r) >= g.today && may(g, r, 'delete'); });
  const ids: string[] = [], amounts: [string, string][] = [];
  let extra = 0;
  for (const [k, r] of [...all].filter((x) => series(x) === own && planned(x[1]) >= g.today).sort(by<Kept>(([, x]) => planned(x)))) {
    const far = (x: Row) => Math.abs(day(x) - day(r)), near = copies.filter(([c, x]) => !ids.includes(c) && slot(x) === slot(r) && far(x) <= REACH).sort(by<Kept>(([, x]) => num(x.amount) !== num(r.amount), ([, x]) => far(x), ([c]) => c));
    if (!near.length) continue;
    ids.push(near[0][0]); extra += near.length - 1;
    if (differs(r, near[0][1])) amounts.push([near[0][0], k]);
  }
  const months = ids.map((c) => slot(all.get(c)!)).sort();
  return ids.length ? { kind: 'copies', ids, from: months[0], to: months.at(-1)!, extra, amounts } : undefined;
}

/** `old`: a month whose copy has another amount takes that amount first. */
export function dropCopies(g: Ground, plan: CopiesPlan, old: boolean): Change[] {
  const all = g.tables.transactions;
  return [...(old ? plan.amounts.map(([c, k]) => { const copy = all.get(c)!, r = all.get(k)!; return change('transactions', k, { amount: copy.amount, ...Object.fromEntries(FX.filter((f) => (copy[f] ?? null) !== (r[f] ?? null)).map((f) => [f, copy[f] ?? null])) }); }) : []), ...deleteTxs(g, plan.ids, false)];
}

/** What the details of a row offer. Deleting copies wins: to link them would keep every month twice. */
export function repairOf(g: Ground, id: string): Repair | undefined {
  const all = g.tables.transactions, r = all?.get(id);
  if (!r) return undefined;
  const mine = besides(g, id);
  if (mine) return mine;
  const lost = linkPlan(g, id);
  if (!lost || lost.overlap === 'same') {
    const heads = new Map<string, string>();
    for (const x of all) if (repeating(x[1]) && sameItem(x[1], r) && !heads.has(series(x))) heads.set(series(x), x[0]);
    for (const [, k] of [...heads].sort(([a], [b]) => (a < b ? -1 : 1))) { const p = besides(g, k); if (p?.ids.some((c) => c === id || lost?.ids.includes(c))) return p; }
  }
  return lost;
}
