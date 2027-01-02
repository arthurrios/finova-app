// Turns what a person does on the web into the same row changes the phone apps write
// (docs/sync-wire-format.md). Only plain functions: nothing here talks to Google or to the screen.
import type { Row, Tables, Value } from './drive';
import type { Like } from './allocate';
import { fold } from './categories';
import { type Category, addMonths, datesOf, dayIn, dayOf, monthOf, statementDates, type Card, type Month, type View } from './model';
import { monthFrom, SETTING } from './real';
import { adjust, isPlain, landing, plusDays, ruleOf, samePattern, secondsOf, textOf, turns, weekendKey, weekendOf, type Pattern, type Rule, type Scope, type Turn, type Weekend } from './repeat';
import { planOfView, viewText } from './views';

/** One row and only the fields that change. */
export interface Change { t: string; id: string; v: Row }
export interface NewTx { title: string; cat: string; cents: number; date: string; card?: string; mode: 'once' | 'monthly' | 'installments'; parts: number; /** "main", or the id of another wallet: once only. */ wallet?: string; /** How it repeats, when that is not every month on its day. */ repeat?: Pattern; weekend?: Weekend }
export interface TxEdit { title?: string; cat?: string; cents?: number; date?: string; card?: string; weekend?: Weekend }
/** What a rule needs to know: the rows, the login that owns them, today, and the key of a category. */
export interface Ground { tables: Tables; space: string; /** A family group, when the rows are its own. */ group?: string; today: string; keyOf: (category: string) => string; /** In a family group: may this login change or delete a transaction that `by` made. */ may?: (what: 'edit' | 'delete', by: string) => boolean }

/** The phone fills a repeat this many months ahead, and adds months later with the same ids. */
export const AHEAD = 36;
/** "Count every month" for the balance, as the phone stores it: the smallest whole number of 64 bits. */
export const ALL_HISTORY = -(2 ** 63);

const num = (v: unknown) => (typeof v === 'number' ? v : typeof v === 'boolean' ? Number(v) : 0);
const str = (v: unknown) => (typeof v === 'string' ? v : '');
const yes = (v: unknown) => v === true || v === 1;
const at = (date: string, hour: number) => Math.round(new Date(Number(date.slice(0, 4)), Number(date.slice(5, 7)) - 1, Number(date.slice(8) || 1), hour).getTime() / 1000);
/** Noon, so a small change of time zone keeps the day. */
export const dayValue = (date: string) => at(date, 12);
export const monthValue = (m: Month) => at(`${m}-01`, 0);
export const dayFrom = (v: unknown) => { const d = new Date(num(v) * 1000); return `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}-${String(d.getDate()).padStart(2, '0')}`; };
export const seconds = () => Math.floor(Date.now() / 1000);
const packed = (currency: string) => [...currency].reduce((n, c) => n * 256 + c.charCodeAt(0), 0);
const yyyymm = (m: Month) => m.replace('-', '');

// Ids. The same name gives the same id on every device (DeterministicIdentity.v5), so two devices that make the same month make one row.
function sha1(bytes: number[]): number[] {
  const roll = (x: number, n: number) => (x << n) | (x >>> (32 - n)), b = [...bytes, 0x80];
  while (b.length % 64 !== 56) b.push(0);
  const bits = bytes.length * 8;
  b.push(0, 0, 0, 0, (bits >>> 24) & 255, (bits >>> 16) & 255, (bits >>> 8) & 255, bits & 255);
  const h = [0x67452301, 0xefcdab89, 0x98badcfe, 0x10325476, 0xc3d2e1f0];
  for (let i = 0; i < b.length; i += 64) {
    const w = Array.from({ length: 16 }, (_, k) => (b[i + 4 * k] << 24) | (b[i + 4 * k + 1] << 16) | (b[i + 4 * k + 2] << 8) | b[i + 4 * k + 3]);
    for (let k = 16; k < 80; k++) w.push(roll(w[k - 3] ^ w[k - 8] ^ w[k - 14] ^ w[k - 16], 1));
    let [a, c, d, e, f] = h;
    for (let k = 0; k < 80; k++) {
      const [x, y] = k < 20 ? [(c & d) | (~c & e), 0x5a827999] : k < 40 ? [c ^ d ^ e, 0x6ed9eba1] : k < 60 ? [(c & d) | (c & e) | (d & e), 0x8f1bbcdc] : [c ^ d ^ e, 0xca62c1d6];
      const t = (roll(a, 5) + x + f + y + w[k]) | 0;
      f = e; e = d; d = roll(c, 30); c = a; a = t;
    }
    [a, c, d, e, f].forEach((v, k) => { h[k] = (h[k] + v) | 0; });
  }
  return h.flatMap((v) => [(v >>> 24) & 255, (v >>> 16) & 255, (v >>> 8) & 255, v & 255]);
}
const SPACE = '6E9C1B7A4F3D4A219E628D5C0A17B3F4'.match(/../g)!.map((x) => parseInt(x, 16));
export function derived(name: string) {
  const b = sha1([...SPACE, ...new TextEncoder().encode(name)]).slice(0, 16);
  b[6] = (b[6] & 0x0f) | 0x50; b[8] = (b[8] & 0x3f) | 0x80;
  return b.map((x) => x.toString(16).padStart(2, '0')).join('').replace(/^(.{8})(.{4})(.{4})(.{4})/, '$1-$2-$3-$4-').toUpperCase();
}
export const fresh = () => crypto.randomUUID().toUpperCase();
/** A new row. The mark matters when a row with the same id was deleted before: it comes back. */
export const make = (t: string, id: string, v: Row): Change => ({ t, id, v: { ...v, _deleted: false } });
export const change = (t: string, id: string, v: Row): Change => ({ t, id, v });
export const gone = (t: string, id: string): Change => ({ t, id, v: { _deleted: true } });

/** The first rows of someone who starts here: the currency and what they have today. */
export const startRows = (currency: string, cents: number): Change[] => [
  make('settings', SETTING.currency, { value: packed(currency) }), make('settings', SETTING.offset, { value: cents }), make('settings', SETTING.start, { value: ALL_HISTORY }),
];

/** The statement of a card that closes in a month: the one that exists, or a new row in `out`. */
export function statement(g: Ground, card: string, closingMonth: Month, out: Change[]) {
  for (const [id, r] of [...(g.tables.credit_card_statements ?? []), ...out.filter((c) => c.t === 'credit_card_statements').map((c) => [c.id, c.v] as const)]) {
    if (str(r.credit_card_uuid) === card && monthOf(dayFrom(r.closing_date)) === closingMonth) return { id, due: dayFrom(r.due_date), closingMonth };
  }
  const c = cardOf(g, card), closing = dayIn(closingMonth, c.closes), due = dayIn(c.due > dayOf(closing) ? closingMonth : addMonths(closingMonth, 1), c.due);
  const id = derived(`statement|${card}|${yyyymm(closingMonth)}`);
  out.push(make('credit_card_statements', id, { credit_card_uuid: card, closing_date: dayValue(closing), due_date: dayValue(due), is_paid: false, is_dates_overridden: false, created_at: seconds() }));
  return { id, due, closingMonth };
}
const cardOf = (g: Ground, id: string) => { const r = g.tables.credit_cards?.get(id); return { closes: num(r?.closing_day) || 1, due: num(r?.due_day) || 1 } as Card; };
const statementOn = (g: Ground, card: string, date: string, out: Change[]) => statement(g, card, monthOf(statementDates(cardOf(g, card), date).closing), out);
/** The day that the bill with a purchase on this day closes. */
export const statementFor = (g: Ground, card: string, date: string) => statementDates(cardOf(g, card), date).closing;
export const onCard = (card: string, st: string): Row => ({ credit_card_uuid: card, statement_uuid: st, is_credit_card_statement: false });

/** A repeat or installments in a wallet that is not the main one (WalletSeries.swift). The first row's id names the series. */
function walletSeries(g: Ground, n: NewTx, wallet: string): Change[] {
  const first = monthOf(n.date), now = monthOf(g.today), cents = Math.abs(n.cents), head = fresh(), parts = n.mode === 'installments' ? n.parts : 0, each = parts ? Math.floor(cents / parts) : cents;
  const end = parts ? addMonths(first, parts - 1) : addMonths(first > now ? first : now, AHEAD), out: Change[] = [];
  for (let m = first, k = 1; m <= end; m = addMonths(m, 1), k++) {
    const date = dayValue(dayIn(m, dayOf(n.date)));
    out.push(make('wallet_entries', k === 1 ? head : derived(parts ? `walletinstallment|${head}|${k}` : `walletinstance|${head}|${yyyymm(m)}`), {
      wallet_uuid: wallet, kind: n.cents > 0 ? 'income' : 'expense', amount_minor: parts && k === 1 ? cents - each * (parts - 1) : each, date, title: n.title, category: g.keyOf(n.cat), created_at: seconds(),
      series_uuid: head, series_kind: parts ? 'installments' : 'recurring', series_period: monthValue(m), business_day_rule: 'exact', unadjusted_date: date, ...(parts ? { installment_number: k, total_installments: parts, original_amount_minor: cents } : {}),
    }));
  }
  return out;
}

export function addTx(g: Ground, n: NewTx): Change[] {
  const out: Change[] = [], first = monthOf(n.date), cents = Math.abs(n.cents);
  if (n.wallet && n.wallet !== 'main' && !n.card && n.mode !== 'once') return walletSeries(g, n, n.wallet);
  // A purchase on a card is a row of the card. The card says whose it is.
  if (n.wallet && n.wallet !== 'main' && !n.card) return [make('wallet_entries', fresh(), { wallet_uuid: n.wallet, kind: n.cents > 0 ? 'income' : 'expense', amount_minor: cents, date: dayValue(n.date), title: n.title, category: g.keyOf(n.cat), created_at: seconds() })];
  const same: Row = { title: n.title, category: g.keyOf(n.cat), type: n.cents > 0 ? 'income' : 'expense', business_day_rule: 'exact' };
  const when = (date: string): Row => ({ date: dayValue(date), budget_month_date: monthValue(monthOf(date)), unadjusted_date: dayValue(date), series_period: monthValue(monthOf(date)) });
  if (n.mode === 'installments') {
    const head = fresh(), plan = { original_amount: cents, total_installments: n.parts };
    out.push(make('transactions', head, { ...same, title: `${n.title} - Installment Parent`, amount: 0, date: dayValue(n.date), budget_month_date: monthValue(first), is_recurring: false, has_installments: true, ...plan }));
    const each = Math.floor(cents / n.parts);
    let last: ReturnType<typeof statement> | undefined;
    for (let k = 0; k < n.parts; k++) {
      const date = dayIn(addMonths(first, k), dayOf(n.date));
      // On a card, each part is on the statement after the one before, and counts on the day that one is due.
      last = n.card ? (last ? statement(g, n.card, addMonths(last.closingMonth, 1), out) : statementOn(g, n.card, date, out)) : undefined;
      out.push(make('transactions', derived(`installment|${head}|${k + 1}`), {
        ...same, ...when(date), ...plan, amount: each + (k ? 0 : cents - each * n.parts), installment_number: k + 1, parent_transaction_uuid: head, is_recurring: false, has_installments: false,
        ...(last ? { ...onCard(n.card!, last.id), date: dayValue(last.due), budget_month_date: monthValue(monthOf(last.due)) } : {}),
      }));
    }
    return out;
  }
  const head = fresh(), row = (id: string, date: string, more: Row) => {
    const st = n.card ? statementOn(g, n.card, date, out) : undefined;
    out.push(make('transactions', id, { ...same, ...when(date), amount: cents, is_recurring: false, has_installments: false, ...(st ? onCard(n.card!, st.id) : {}), ...more }));
  };
  if (n.mode === 'once') { row(head, n.date, {}); return out; }
  const now = monthOf(g.today), end = addMonths(first > now ? first : now, AHEAD), off = n.card ? 'exact' : n.weekend ?? 'exact';
  const placed = (day: string): Row => (off === 'exact' ? {} : { date: dayValue(adjust(day, off)), business_day_rule: weekendKey(off) });
  if (n.repeat && !isPlain(n.repeat, n.date)) {
    const rule: Rule = { ...n.repeat, group: head, from: n.date, lane: '' }, heads = new Map<string, string>();
    for (const t of turns(rule, n.date, n.date, dayIn(end, 31))) { const id = turnId(rule, t); if (!heads.has(t.lane)) heads.set(t.lane, id); row(id, t.day, { ...turnDays(t, off), parent_transaction_uuid: heads.get(t.lane)!, repeat_rule: textOf({ ...rule, lane: t.lane }) }); }
    return out;
  }
  row(head, n.date, { is_recurring: true, parent_transaction_uuid: head, ...placed(n.date) });
  for (let m = addMonths(first, 1); m <= end; m = addMonths(m, 1)) row(derived(`txinstance|${head}|${yyyymm(m)}`), dayIn(m, dayOf(n.date)), { parent_transaction_uuid: head, ...placed(dayIn(m, dayOf(n.date))) });
  return out;
}
const turnId = (r: Rule, t: Turn) => derived(`txrepeat|${r.group}|${t.lane}|${t.day.replaceAll('-', '')}`);
/** Where one day of a repeat is, and the month it counts in: the month of the day before it moved off a weekend. */
const turnDays = (t: Turn, off: Weekend): Row => ({ date: dayValue(landing(t, off)) + secondsOf(t.lane), unadjusted_date: dayValue(t.day) + secondsOf(t.lane), budget_month_date: monthValue(monthOf(t.day)), series_period: monthValue(monthOf(t.day)), business_day_rule: weekendKey(t.lane === 'W' ? 'previous' : off) });

/** The rows of a repeat: those of its group, or those of its first row. */
function family(g: Ground, r: Row, id: string): [string, Row][] {
  const rule = ruleOf(r.repeat_rule), head = str(r.parent_transaction_uuid) || id;
  return [...g.tables.transactions].filter(([k, x]) => (rule ? ruleOf(x.repeat_rule)?.group === rule.group : k === head || str(x.parent_transaction_uuid) === head));
}
const plannedDay = (r: Row) => dayFrom(r.unadjusted_date ?? r.date);
/** The days a row repeats on. A plain repeat is on the largest day it has: short months cut it. */
export function patternOf(g: Ground, id: string): Pattern | undefined {
  const r = g.tables.transactions?.get(id);
  if (!r || num(r.installment_number) || (!str(r.parent_transaction_uuid) && !yes(r.is_recurring))) return undefined;
  const rule = ruleOf(r.repeat_rule);
  if (rule) return { unit: rule.unit, every: rule.every, days: rule.days, ...(rule.until ? { until: rule.until } : {}) };
  return str(r.repeat_rule) ? undefined : { unit: 'm', every: 1, days: [Math.max(...family(g, r, id).map(([, x]) => dayOf(plannedDay(x))))] };
}

/** An edit of more than one row of a repeat, and maybe a new repeat (RepeatSeries.edit on the phone). Only what the person changed is written,
    so each day keeps its own amount. New days start with the opened row, never before today: earlier rows stay where they are. */
export function editSeries(g: Ground, id: string, to: TxEdit, scope: Scope, repeat?: Pattern): Change[] {
  const target = g.tables.transactions?.get(id);
  if (!target) return [];
  const rule = ruleOf(target.repeat_rule), own = family(g, target, id), from = plannedDay(target), out: Change[] = [], rows = new Map(own.map(([k, r]) => [k, { ...r }]));
  const shown = dayFrom(target.date), moved = !!to.date && to.date !== shown, picked = moved ? to.date! : from, was = patternOf(g, id);
  let next = repeat && was && !samePattern(repeat, was) ? repeat : undefined;
  // A new date here is a new day for the repeat.
  if (!next && moved && was) next = was.unit === 'w' ? was : { ...was, days: [...new Set([...was.days.filter((d) => (rule ? String(d) !== rule.lane && !(d === 32 && rule.lane === 'W') : false)), dayOf(picked)])].sort((a, b) => a - b) };
  const put = (r: Row, v: Row) => { for (const [f, x] of Object.entries(v)) if ((r[f] ?? null) !== x) r[f] = x; };
  const value: Row = { ...(to.title != null && to.title !== str(target.title) ? { title: to.title } : {}), ...(to.cat != null && g.keyOf(to.cat) !== str(target.category) ? { category: g.keyOf(to.cat) } : {}),
    ...(to.cents != null && Math.abs(to.cents) !== num(target.amount) ? { amount: Math.abs(to.cents) } : {}), ...(to.cents != null && (to.cents > 0 ? 'income' : 'expense') !== str(target.type) ? { type: to.cents > 0 ? 'income' : 'expense' } : {}) };
  const card = 'card' in to ? to.card ?? '' : str(target.credit_card_uuid), newCard = card !== str(target.credit_card_uuid), off = card ? 'exact' : to.weekend ?? weekendOf(target.business_day_rule), newOff = (ruleOf(target.repeat_rule)?.lane !== 'W' || !!next) && off !== weekendOf(target.business_day_rule);
  const onStatement = (r: Row) => put(r, str(r.credit_card_uuid) ? { statement_uuid: statementOn(g, str(r.credit_card_uuid), plannedDay(r), out).id } : {});
  for (const r of rows.values()) {
    if (scope === 'later' && plannedDay(r) < from) continue;
    put(r, value);
    if (newCard) { put(r, card ? { credit_card_uuid: card, is_credit_card_statement: false } : { credit_card_uuid: null, statement_uuid: null }); onStatement(r); }
    if (newOff && ruleOf(r.repeat_rule)?.lane !== 'W') put(r, { business_day_rule: weekendKey(off), date: dayValue(adjust(plannedDay(r), off)) + secondsOf(ruleOf(r.repeat_rule)?.lane ?? '') });
  }
  const made: Change[] = [], left: string[] = [];
  if (next) {
    const start = moved && next.unit === 'w' ? picked : from, group = rule?.group ?? fresh(), now: Rule = { ...next, group, from: start, lane: '' }, first = start < from ? start : from, cut = first > g.today ? first : g.today;
    const all = [...rows].sort(([a, x], [b, y]) => plannedDay(x).localeCompare(plannedDay(y)) || a.localeCompare(b)), pool = all.filter(([, r]) => plannedDay(r) >= cut), past = all.filter(([, r]) => plannedDay(r) < cut);
    const head = (r: Row, k: string) => str(r.parent_transaction_uuid) || k, anchor = (k: string, r: Row) => Math.max(...all.filter(([j, x]) => head(x, j) === head(r, k)).map(([, x]) => dayOf(plannedDay(x)))), lane = (k: string, r: Row) => ruleOf(r.repeat_rule)?.lane ?? String(anchor(k, r));
    // A month that the person deleted in between stays deleted.
    const lanes = new Set(next.days.map((d) => (d === 32 ? 'W' : String(d)))), holes = new Set<string>();
    for (const l of new Set(all.map(([k, r]) => lane(k, r)))) {
      const mine = all.filter(([k, r]) => lane(k, r) === l), has = new Set(mine.map(([, r]) => monthOf(plannedDay(r)))), old = ruleOf(mine.at(-1)![1].repeat_rule) ?? { ...was!, from: plannedDay(mine[0][1]) };
      if (old.unit === 'm') for (const t of turns({ ...old, days: [l === 'W' ? 32 : Number(l)], until: undefined }, old.from, plannedDay(mine[0][1]), plannedDay(mine.at(-1)![1]))) if (!has.has(monthOf(t.day))) for (const x of lanes.has(l) ? [l] : lanes) holes.add(`${x} ${monthOf(t.day)}`);
    }
    const thisMonth = monthOf(g.today), end = addMonths(monthOf(start) > thisMonth ? monthOf(start) : thisMonth, AHEAD), days = turns(now, start, cut, dayIn(end, 31)).filter((t) => !holes.has(`${t.lane} ${monthOf(t.day)}`));
    // Which row goes to which day: first the same day, then the nearest one of the month.
    const match: ([string, Row] | undefined)[] = days.map((t) => { const k = pool.findIndex(([, r]) => plannedDay(r) === t.day); return k < 0 ? undefined : pool.splice(k, 1)[0]; });
    const far = (a: string, b: string) => Math.abs(Date.parse(a) - Date.parse(b)), near = days.flatMap((t, k) => pool.filter(([, r]) => monthOf(plannedDay(r)) === monthOf(t.day)).map((x) => ({ k, x, n: far(plannedDay(x[1]), t.day) }))).sort((a, b) => a.n - b.n || a.k - b.k);
    for (const { k, x } of near) if (!match[k] && pool.includes(x)) { match[k] = x; pool.splice(pool.indexOf(x), 1); }
    const like = new Map<string, Row>(), heads = new Map<string, string>(), opened = rows.get(id)!;
    days.forEach((t, k) => { if (match[k] && !like.has(t.lane)) like.set(t.lane, match[k]![1]); });
    days.forEach((t, k) => {
      const old = match[k], base = old?.[1] ?? like.get(t.lane) ?? opened, mine = str(base.credit_card_uuid) ? 'exact' : ruleOf(base.repeat_rule)?.lane === 'W' ? off : weekendOf(base.business_day_rule), key = old?.[0] ?? (g.tables.transactions.has(turnId(now, t)) ? fresh() : turnId(now, t));
      if (!heads.has(t.lane)) heads.set(t.lane, key);
      const v: Row = { ...(old && plannedDay(old[1]) === t.day && weekendOf(old[1].business_day_rule) === (t.lane === 'W' ? 'previous' : mine) ? {} : turnDays(t, mine)), is_recurring: false, parent_transaction_uuid: heads.get(t.lane)!, repeat_rule: textOf({ ...now, lane: t.lane }) };
      if (old) { const other = plannedDay(old[1]) !== t.day; put(old[1], v); if (other) onStatement(old[1]); return; }
      const r: Row = { title: base.title, category: base.category, type: base.type, amount: base.amount, has_installments: false, ...(str(base.credit_card_uuid) ? { credit_card_uuid: base.credit_card_uuid, is_credit_card_statement: false } : {}), ...turnDays(t, mine), ...v };
      onStatement(r);
      made.push(make('transactions', key, r));
    });
    // The old days end before the new ones start.
    const last = plusDays(cut, -1);
    for (const [k, r] of past) { const before = ruleOf(r.repeat_rule) ?? { unit: 'm', every: 1, days: [anchor(k, r)], group, from: plannedDay(r), lane: lane(k, r) }; put(r, { is_recurring: false, repeat_rule: textOf({ ...before, group, until: before.until && before.until < last ? before.until : last }) }); }
    for (const [k] of pool) { left.push(k); rows.delete(k); }
  }
  const seen = new Set<string>();
  return [...out.filter((c) => !seen.has(c.id) && seen.add(c.id)), ...own.flatMap(([k, r]) => { const x = rows.get(k), v = x && Object.fromEntries(Object.entries(x).filter(([f, y]) => (r[f] ?? null) !== y)); return v && Object.keys(v).length ? [change('transactions', k, v)] : []; }), ...made,
    ...left.map((k) => change('transactions', k, { parent_transaction_uuid: k, repeat_rule: null, _deleted: true }))];
}

/** Changes one transaction only, also when it is part of a repeat. */
export function editTx(g: Ground, id: string, to: TxEdit): Change[] {
  const entry = g.tables.wallet_entries?.get(id);
  if (entry) {
    const v: Row = { ...(to.title != null ? { title: to.title } : {}), ...(to.cat != null ? { category: g.keyOf(to.cat) } : {}), ...(to.cents != null ? { amount_minor: Math.abs(to.cents), kind: to.cents > 0 ? 'income' : 'expense' } : {}), ...(to.date && to.date !== dayFrom(entry.date) ? { date: dayValue(to.date), ...(entry.unadjusted_date == null ? {} : { unadjusted_date: dayValue(to.date) }) } : {}) };
    for (const f of Object.keys(v)) if (v[f] === (entry[f] ?? null)) delete v[f];
    return Object.keys(v).length ? [change('wallet_entries', id, v)] : [];
  }
  const r = g.tables.transactions?.get(id);
  if (!r) return [];
  const out: Change[] = [], v: Row = {};
  const put = (field: string, value: Value) => { if ((r[field] ?? null) !== value) v[field] = value; };
  if (to.title != null) put('title', to.title);
  if (to.cat != null) put('category', g.keyOf(to.cat));
  if (to.cents != null) { put('amount', Math.abs(to.cents)); put('type', to.cents > 0 ? 'income' : 'expense'); }
  const old = { date: dayFrom(r.date), card: str(r.credit_card_uuid) }, date = to.date ?? old.date, card = 'card' in to ? to.card ?? '' : old.card;
  // The parts of a card purchase follow their statements, so their day and card stay.
  if ((date !== old.date || card !== old.card) && !(old.card && num(r.installment_number))) {
    if (date !== old.date) {
      Object.assign(v, { date: dayValue(date), unadjusted_date: dayValue(date), budget_month_date: monthValue(monthOf(date)) });
      if (!str(r.parent_transaction_uuid)) v.series_period = monthValue(monthOf(date));
    }
    if (card) Object.assign(v, onCard(card, statementOn(g, card, date, out).id)); else if (old.card) Object.assign(v, { credit_card_uuid: null, statement_uuid: null });
  }
  return Object.keys(v).length ? [...out, change('transactions', id, v)] : [];
}

export const setCategory = (g: Ground, ids: string[], cat: string): Change[] => ids.flatMap((id) => ['transactions', 'wallet_entries'].filter((t) => g.tables[t]?.has(id)).map((t) => change(t, id, { category: g.keyOf(cat) })));

/** A rule is 1|group|unit|days|first day|last day|lane. It ends on `last`, unless it ended before. */
function ended(rule: string, last: string) { const p = rule.split('|'); if (p.length < 7 || (p[5] && p[5] <= last)) return null; p[5] = last; return p.join('|'); }
const dayBefore = (date: string) => { const d = new Date(`${date}T00:00:00Z`); d.setUTCDate(d.getUTCDate() - 1); return d.toISOString().slice(0, 10).replaceAll('-', ''); };

/** `stop`: these are the last months of a repeat, so it must not go on after them. */
export function deleteTxs(g: Ground, ids: string[], stop: boolean): Change[] {
  const all = g.tables.transactions ?? new Map<string, Row>(), entries = g.tables.wallet_entries ?? new Map<string, Row>();
  // Both sides of a transfer go together.
  const moves = new Set(ids.map((id) => str(all.get(id)?.wallet_transfer_uuid) || str(entries.get(id)?.transfer_uuid)).filter(Boolean));
  const del = new Set([...ids.filter((id) => all.has(id)), ...[...all].filter(([, r]) => moves.has(str(r.wallet_transfer_uuid))).map(([id]) => id)]);
  const out = [...new Set([...ids.filter((id) => entries.has(id)), ...[...entries].filter(([, r]) => moves.has(str(r.transfer_uuid))).map(([id]) => id)])].map((id) => gone('wallet_entries', id));
  // The phone fills a repeat again unless the whole series says where it ended.
  if (stop) for (const series of new Set(ids.map((id) => entries.get(id)).filter((r) => str(r?.series_kind) === 'recurring').map((r) => str(r!.series_uuid)))) {
    const last = addMonths(ids.map((id) => entries.get(id)).filter((r) => str(r?.series_uuid) === series).map((r) => monthFrom(r!.series_period)).sort()[0], -1);
    for (const [id, r] of entries) if (str(r.series_uuid) === series) { const same = out.find((c) => c.id === id); if (same) same.v.series_end_period = monthValue(last); else out.push(change('wallet_entries', id, { series_end_period: monthValue(last) })); }
  }
  const ruleOf = (id: string) => str(all.get(id)?.repeat_rule), groupOf = (id: string) => ruleOf(id).split('|')[1] ?? '';
  const ending = new Set(stop ? [...del].map(groupOf).filter(Boolean) : []);
  // A row that leaves its rule is removed for good. One that keeps it means "not this month", so the phone never makes it again.
  for (const id of del) out.push(ending.has(groupOf(id)) ? change('transactions', id, { parent_transaction_uuid: id, repeat_rule: null, _deleted: true }) : gone('transactions', id));
  for (const group of ending) {
    const last = dayBefore([...del].filter((id) => groupOf(id) === group).map((id) => dayFrom(all.get(id)!.unadjusted_date ?? all.get(id)!.date)).sort()[0]);
    for (const [id] of all) { const rule = !del.has(id) && groupOf(id) === group ? ended(ruleOf(id), last) : null; if (rule) out.push(change('transactions', id, { repeat_rule: rule })); }
  }
  for (const head of new Set([...del].filter((id) => !ruleOf(id)).map((id) => str(all.get(id)!.parent_transaction_uuid) || id))) {
    const left = [...all].filter(([id, r]) => id !== head && !del.has(id) && str(r.parent_transaction_uuid) === head), h = all.get(head);
    if (!h) continue;
    if (yes(h.has_installments)) { if (!left.length) out.push(gone('transactions', head)); continue; }
    if (!del.has(head)) { if (stop && yes(h.is_recurring)) out.push(change('transactions', head, { is_recurring: false })); continue; }
    // The first month goes, the others stay: the next month becomes the first one.
    if (!left.length) continue;
    const next = left.sort(([, a], [, b]) => num(a.series_period) - num(b.series_period))[0][0];
    out.push(change('transactions', next, { is_recurring: !stop && yes(h.is_recurring), parent_transaction_uuid: next }));
    for (const [id] of left) if (id !== next) out.push(change('transactions', id, { parent_transaction_uuid: next }));
  }
  return out;
}

/** `cents` null takes the allocation away. `later`: also in the months after `m`. */
export function setAllocation(g: Ground, m: Month, cat: string, cents: number | null, later: boolean): Change[] {
  const key = g.keyOf(cat), all = [...(g.tables.budget_allocations ?? [])].filter(([, r]) => str(r.category_key).replace(/^category\./, '') === key).map(([id, r]) => ({ id, r, m: monthFrom(r.month_date) }));
  const here = all.filter((a) => a.m === m), after = later ? all.filter((a) => a.m > m) : [];
  if (cents == null) {
    const del = [...here, ...after], out = del.map((a) => (later && str(a.r.repeat_rule) ? change('budget_allocations', a.id, { repeat_rule: null, _deleted: true }) : gone('budget_allocations', a.id)));
    const groups = new Set(later ? del.map((a) => str(a.r.repeat_rule).split('|')[1]).filter(Boolean) : []);
    for (const a of all) { const rule = str(a.r.repeat_rule); if (a.m < m && groups.has(rule.split('|')[1])) { const next = ended(rule, dayBefore(`${m}-01`)); if (next) out.push(change('budget_allocations', a.id, { repeat_rule: next })); } }
    if (later) for (const head of new Set(del.map((a) => str(a.r.parent_allocation_uuid)))) if (head && !del.some((a) => a.id === head) && g.tables.budget_allocations.has(head)) out.push(change('budget_allocations', head, { is_recurring: false }));
    return out;
  }
  if (here.length) return [...here, ...after].filter((a) => num(a.r.allocated_amount) !== cents).map((a) => change('budget_allocations', a.id, { allocated_amount: cents }));
  // A new repeat takes the place of what this category had planned later, like on the phone.
  const head = fresh(), base = { category_key: key, allocated_amount: cents }, out = after.map((a) => gone('budget_allocations', a.id));
  out.push(make('budget_allocations', head, { ...base, month_date: monthValue(m), is_recurring: later }));
  const now = monthOf(g.today), end = addMonths(m > now ? m : now, AHEAD);
  if (later) for (let k = addMonths(m, 1); k <= end; k = addMonths(k, 1)) out.push(make('budget_allocations', derived(`allocinstance|${head}|${yyyymm(k)}`), { ...base, month_date: monthValue(k), is_recurring: true, parent_allocation_uuid: head }));
  return out;
}

/** Main has a row for each month. `later`: also the next months, as far as a repeat is made, in place of what they had. */
export function setBudget(g: Ground, m: Month, cents: number, later = false): Change[] {
  if (later) {
    const now = monthOf(g.today), has = [...(g.tables.budgets ?? [])].map(([, r]) => monthFrom(r.month_date)).filter((k) => k > m), months = new Set(has);
    if (cents) for (let k = addMonths(m, 1); k <= addMonths(m > now ? m : now, AHEAD); k = addMonths(k, 1)) months.add(k);
    return [m, ...[...months].sort()].flatMap((k) => setBudget(g, k, cents));
  }
  const old = [...(g.tables.budgets ?? [])].find(([, r]) => monthFrom(r.month_date) === m);
  return [old ? change('budgets', old[0], { amount: cents }) : make('budgets', derived(`budget|${g.space}|${g.group ?? ''}|${yyyymm(m)}`), { month_date: monthValue(m), amount: cents })];
}

/** Where a plan that is not Main's is kept: the total ("all"), the one of a view ("view:<id>"), a wallet's own ("wallet:<id>"), or what a currency shares. */
export const planKey = (p: { currency: string; wallet?: string; total?: boolean; view?: string }) => (p.total ? 'all' : p.view ? planOfView(p.view) : p.wallet ? `wallet:${p.wallet}` : p.currency);

/** From this month on, in place of what later months had. 0 ends it. `later` false: only this month, so the next one gets what it had. */
export function setPlanBudget(g: Ground, plan: string, m: Month, cents: number, later = true): Change[] {
  const rows = [...(g.tables.currency_budgets ?? [])].filter(([, r]) => str(r.currency) === plan), old = rows.find(([, r]) => monthFrom(r.month_date) === m), next = addMonths(m, 1);
  if (!later && !rows.some(([, r]) => monthFrom(r.month_date) === next)) {
    const before = rows.filter(([, r]) => monthFrom(r.month_date) <= m).sort(([, a], [, b]) => monthFrom(a.month_date).localeCompare(monthFrom(b.month_date))).at(-1);
    return [m, next].flatMap((k, i) => setPlanBudget({ ...g, tables: { ...g.tables, currency_budgets: new Map(rows.filter(([, r]) => monthFrom(r.month_date) <= k)) } }, plan, k, i ? num(before?.[1].amount) : cents));
  }
  return [...(later ? rows.filter(([, r]) => monthFrom(r.month_date) > m).map(([id]) => gone('currency_budgets', id)) : []), old ? change('currency_budgets', old[0], { amount: cents }) : make('currency_budgets', derived(`currencybudget|${g.group ? `group:${g.group}` : g.space}|${plan}|${yyyymm(m)}`), { currency: plan, month_date: monthValue(m), amount: cents, created_at: seconds() })];
}

/** `cents` null takes it away. `later`: one row that goes on from this month. If not, a row for this month only, which wins over one that goes on. */
/** How far a change goes. "keep": with the repeat that the amount already has. */
export type Later = boolean | 'keep';
export function setPlanAllocation(g: Ground, plan: string, m: Month, cat: string, cents: number | null, how: Later): Change[] {
  const key = g.keyOf(cat), T = 'currency_budget_allocations', on = (r: Row) => r.is_recurring == null || yes(r.is_recurring);
  const all = [...(g.tables[T] ?? [])].filter(([, r]) => str(r.currency) === plan && str(r.category_key).replace(/^category\./, '') === key).map(([id, r]) => ({ id, r, m: monthFrom(r.month_date) }));
  const rule = (r: Row) => str(r.repeat_rule).split('|')[1], mine = how === 'keep' && all.find((a) => a.m === m && rule(a.r));
  if (mine) return all.filter((a) => a.m >= m && rule(a.r) === rule(mine.r)).map((a) => (cents == null ? gone(T, a.id) : change(T, a.id, { allocated_amount: cents })));
  const later = how === 'keep' ? all.some((a) => a.m <= m && on(a.r)) : how;
  const here = all.filter((a) => a.m === m && on(a.r) === later), out = all.filter((a) => later && (a.m > m || (a.m === m && !on(a.r)))).map((a) => gone(T, a.id));
  // Taken away while an earlier row still goes on: a zero stops it. Nothing goes on: the row can go.
  const goesOn = all.some((a) => on(a.r) && (later ? a.m < m : a.m <= m));
  if (cents == null && !goesOn) return [...out, ...here.map((a) => gone(T, a.id))];
  return [...out, ...(here.length ? here.map((a) => change(T, a.id, { allocated_amount: cents ?? 0 })) : [make(T, fresh(), { currency: plan, category_key: key, month_date: monthValue(m), allocated_amount: cents ?? 0, is_recurring: later, created_at: seconds() })])];
}

/** The phones know these names. Anything else is "other". */
const brandKey = (brand: string) => (['visa', 'mastercard', 'amex', 'elo', 'hipercard'].includes(brand.toLowerCase()) ? brand.toLowerCase() : 'other');
export function addCard(g: Ground, c: Card): Change[] {
  const others = [...(g.tables.credit_cards ?? [])], main = !!c.main || !others.length;
  return [...(main ? others.filter(([, r]) => yes(r.is_default)).map(([id]) => change('credit_cards', id, { is_default: false })) : []),
    make('credit_cards', fresh(), { name: c.name, last_four_digits: c.last4, card_brand: brandKey(c.brand), closing_day: c.closes, due_day: c.due, credit_limit: c.limit || null, card_color: c.color, ...(c.accounts ? { accounts: c.accounts } : {}), is_default: main, created_at: seconds() })];
}
/** Only what is different. New days also move the statements that are still open (CardRepository.save and CardCycleChange on the phone). */
export function editCard(g: Ground, id: string, c: Card): Change[] {
  const r = g.tables.credit_cards?.get(id);
  if (!r) return [];
  const main = !!c.main && !yes(r.is_default), to: Row = { name: c.name, last_four_digits: c.last4, card_brand: brandKey(c.brand), closing_day: c.closes, due_day: c.due, credit_limit: c.limit || null, card_color: c.color, accounts: c.accounts || null, is_default: !!c.main };
  const same: Row = { ...r, card_brand: brandKey(str(r.card_brand)), credit_limit: num(r.credit_limit) || null, accounts: str(r.accounts) || null, is_default: yes(r.is_default) };
  const v = Object.fromEntries(Object.entries(to).filter(([f, x]) => (same[f] ?? null) !== x));
  return [...(main ? [...g.tables.credit_cards].filter(([k, x]) => k !== id && yes(x.is_default)).map(([k]) => change('credit_cards', k, { is_default: false })) : []),
    ...(Object.keys(v).length ? [change('credit_cards', id, v)] : []), ...('closing_day' in v || 'due_day' in v ? cycleChange(g, id, c) : [])];
}
/** The card leaves the lists. What was bought with it, and its statements, stay. */
export const deleteCard = (id: string): Change[] => [gone('credit_cards', id)];

/** Only statements that did not close yet take the new days: one that closed says what the person was charged. */
function cycleChange(g: Ground, card: string, c: Card): Change[] {
  interface St { id: string; closing: string; due: string; fixed: boolean; open: boolean; isNew?: boolean }
  const before = [...(g.tables.credit_card_statements ?? [])].filter(([, r]) => str(r.credit_card_uuid) === card).map(([id, r]): St => { const closing = dayFrom(r.closing_date); return { id, closing, due: dayFrom(r.due_date), fixed: yes(r.is_dates_overridden), open: closing > g.today && !yes(r.is_paid) }; });
  const list = new Map(before.map((s) => [s.id, s])), old = new Map(list), dropped: string[] = [];
  const rows = [...(g.tables.transactions ?? [])].filter(([, r]) => str(r.credit_card_uuid) === card && !yes(r.is_credit_card_statement)), at = new Map(rows.map(([id, r]) => [id, str(r.statement_uuid)])), day = new Map<string, string>();
  for (const s of before) if (s.open) list.set(s.id, { ...s, ...datesOf(c, monthOf(s.closing)) });
  // Two open ones in one month become one: the one with most purchases.
  for (const m of new Set([...list.values()].map((s) => monthOf(s.closing)))) {
    const same = [...list.values()].filter((s) => monthOf(s.closing) === m);
    if (same.length < 2 || !same.every((s) => s.open)) continue;
    const count = (s: St) => [...at.values()].filter((x) => x === s.id).length, [keep, ...drop] = same.sort((a, b) => count(b) - count(a) || a.id.localeCompare(b.id));
    for (const d of drop) { for (const [id, x] of at) if (x === d.id) at.set(id, keep.id); list.delete(d.id); dropped.push(d.id); }
  }
  // A part of a purchase counts on the day its statement is due.
  for (const [id, r] of rows) { const s = num(r.installment_number) ? list.get(at.get(id)!) : undefined; if (s?.open && dayFrom(r.date) !== s.due) day.set(id, s.due); }
  // Other purchases still ahead go to the statement of their day. What the person moved by hand stays.
  for (const [id, r] of rows) {
    const date = dayFrom(r.unadjusted_date ?? r.date), now = at.get(id)!, was = old.get(now);
    if (yes(r.is_statement_overridden) || (num(r.installment_number) && now) || (was && was.closing <= g.today)) continue;
    const { closing, due } = statementDates(c, date);
    if (closing <= g.today) continue;
    const all = [...list.values()], to = all.find((s) => s.closing === closing) ?? all.filter((s) => monthOf(s.closing) === monthOf(closing)).sort((a, b) => a.id.localeCompare(b.id))[0] ?? { id: derived(`statement|${card}|${yyyymm(monthOf(closing))}`), closing, due, fixed: false, open: true, isNew: true };
    list.set(to.id, to); at.set(id, to.id);
  }
  return [
    ...[...list.values()].flatMap((s) => { const o = old.get(s.id), v: Row = { ...(o?.closing === s.closing ? {} : { closing_date: dayValue(s.closing) }), ...(o?.due === s.due ? {} : { due_date: dayValue(s.due) }) };
      return s.isNew ? [make('credit_card_statements', s.id, { credit_card_uuid: card, ...v, is_paid: false, is_dates_overridden: false, created_at: seconds() })] : Object.keys(v).length ? [change('credit_card_statements', s.id, v)] : []; }),
    ...rows.flatMap(([id, r]) => { const d = day.get(id), v: Row = { ...(at.get(id) === str(r.statement_uuid) ? {} : { statement_uuid: at.get(id)! }), ...(d ? { date: dayValue(d), budget_month_date: monthValue(monthOf(d)) } : {}) }; return Object.keys(v).length ? [change('transactions', id, v)] : []; }),
    ...dropped.map((id) => gone('credit_card_statements', id)),
  ];
}
export const setAccounts = (id: string, accounts: string | null): Change[] => [change('credit_cards', id, { accounts })];
export const pay = (id: string, cents: number, date: string): Change[] => [change('credit_card_statements', id, { is_paid: true, paid_amount: cents, paid_date: dayValue(date) })];
/** One payment for installments that are still to come. They stop counting, and the payment counts instead: on `card`'s next open statement, or as
    its own debit on the day (FinanceRepository.payInstallmentsEarly). `title` is in the person's language, as on the phones. */
export const payEarly = (g: Ground, ids: string[], date: string, card: string | undefined, title: string): Change[] => oneFor(g, ids, date, card, title, false);
/** One credit for everything that is still to come. Those installments keep counting, so the two cancel each other out
    (FinanceRepository.cancelInstallmentPurchase). */
export const cancelPurchase = (g: Ground, ids: string[], card: string | undefined, title: string): Change[] => oneFor(g, ids, g.today, card, title, true);
function oneFor(g: Ground, ids: string[], date: string, card: string | undefined, title: string, back: boolean): Change[] {
  const rows = ids.map((id) => g.tables.transactions.get(id)).filter((r): r is Row => !!r && !str(r.settled_by_transaction_uuid) && !(back && str(r.cancelled_by_transaction_uuid))), id = fresh(), total = rows.reduce((a, r) => a + num(r.amount), 0), out: Change[] = [];
  if (!rows.length || rows.length !== ids.length) return [];
  let on = card ? statementOn(g, card, date, out) : undefined;
  for (let k = 0; on && k < 24; k++) { const r = g.tables.credit_card_statements?.get(on.id); if (!r || (!yes(r.is_paid) && dayFrom(r.closing_date) > date)) break; on = statement(g, card!, addMonths(on.closingMonth, 1), out); }
  return [...out, make('transactions', id, { title, category: 'creditCard', type: back ? 'income' : 'expense', amount: total, original_amount: total, date: dayValue(date), unadjusted_date: dayValue(date), budget_month_date: monthValue(monthOf(date)), series_period: monthValue(monthOf(date)), business_day_rule: 'exact', is_recurring: false, has_installments: false, ...(back ? { is_cancellation_refund: true } : { is_early_payment: true }), ...(on ? onCard(card!, on.id) : {}) }),
    ...ids.map((k) => change('transactions', k, { [back ? 'cancelled_by_transaction_uuid' : 'settled_by_transaction_uuid']: id }))];
}
/** The installments go back to their statements, and the payment is deleted. */
export const undoEarly = (g: Ground, id: string): Change[] => [...[...g.tables.transactions].filter(([, r]) => str(r.settled_by_transaction_uuid) === id).map(([k]) => change('transactions', k, { settled_by_transaction_uuid: null })), gone('transactions', id)];
/** The credit is deleted, and the purchase is not cancelled any more. */
export const undoCancel = (g: Ground, id: string): Change[] => [...[...g.tables.transactions].filter(([, r]) => str(r.cancelled_by_transaction_uuid) === id).map(([k]) => change('transactions', k, { cancelled_by_transaction_uuid: null })), gone('transactions', id)];
export const unpay = (id: string): Change[] => [change('credit_card_statements', id, { is_paid: false, paid_amount: null, paid_date: null })];

/** Between the main balance and another wallet, as WalletService.transfer: an ordinary row on the main side and an entry on the other. */
export function transfer(main: string, wallet: { id: string; name: string; currency: string }, out: boolean, mainCents: number, walletCents: number, date: string, digits: (cur: string) => number): Change[] {
  const id = fresh(), same = wallet.currency === main;
  return [
    make('transactions', fresh(), { title: `${out ? 'To' : 'From'} ${wallet.name}`, category: 'transfer', type: out ? 'expense' : 'income', amount: mainCents, date: dayValue(date), budget_month_date: monthValue(monthOf(date)), is_recurring: false, has_installments: false, business_day_rule: 'exact', unadjusted_date: dayValue(date), series_period: monthValue(monthOf(date)), wallet_transfer_uuid: id }),
    make('wallet_entries', fresh(), { wallet_uuid: wallet.id, kind: out ? 'transfer_in' : 'transfer_out', amount_minor: walletCents, date: dayValue(date), transfer_uuid: id, counter_currency: main, counter_amount_minor: mainCents, rate_micros: Math.round((mainCents / walletCents) * 1e6 * 10 ** (digits(wallet.currency) - digits(main))), market_rate_micros: same ? 1e6 : null, created_at: seconds() }),
  ];
}

/** Between two wallets that are not the main one: an entry on each side, and no ordinary row. */
export function transferBetween(main: string, from: { id: string; currency: string }, to: { id: string; currency: string }, sent: number, got: number, date: string, digits: (cur: string) => number): Change[] {
  const id = fresh(), side = (w: typeof from, kind: string, cents: number, o: typeof from, theirs: number) => make('wallet_entries', fresh(), {
    wallet_uuid: w.id, kind, amount_minor: cents, date: dayValue(date), transfer_uuid: id, counter_currency: o.currency, counter_amount_minor: theirs, created_at: seconds(),
    // The main currency for one of this wallet's: known only when one of the two is the main one.
    rate_micros: o.currency === main && w.currency !== main ? Math.round((theirs / cents) * 1e6 * 10 ** (digits(w.currency) - digits(main))) : w.currency === main && o.currency !== main ? Math.round((cents / theirs) * 1e6 * 10 ** (digits(o.currency) - digits(main))) : w.currency === main ? 1e6 : null,
  });
  return [side(from, 'transfer_out', sent, to, got), side(to, 'transfer_in', got, from, sent)];
}

export interface WalletForm { name: string; currency: string; /** What was in it on `date`. Below zero is possible. */ opening: number; date: string }
/** WalletService.createWallet. */
export const addWallet = (g: Ground, w: WalletForm): Change[] => [make('wallets', fresh(), {
  name: w.name.trim(), currency: w.currency, opening_balance_minor: w.opening, opening_date: dayValue(w.date), sort_order: g.tables.wallets?.size ?? 0, is_archived: false,
  cost_spread_micros: 0, cost_fee_bps: 0, cost_iof_bps: null, cost_fixed_fee_minor: 0, cost_fixed_fee_currency: w.currency, created_at: seconds(),
})];
export function editWallet(g: Ground, id: string, to: { name: string; opening: number }): Change[] {
  const r = g.tables.wallets?.get(id), v: Row = { ...(str(r?.name) === to.name.trim() ? {} : { name: to.name.trim() }), ...(num(r?.opening_balance_minor) === to.opening ? {} : { opening_balance_minor: to.opening }) };
  return r && Object.keys(v).length ? [change('wallets', id, v)] : [];
}
/** The wallet, all that is in it, and both sides of its transfers: the other side goes back as if they never happened. */
/** `cards`: what its cards say afterwards (accounts.without). */
export function deleteWallet(g: Ground, id: string, cards: { id: string; accounts: string | null }[] = []): Change[] {
  const ids = [...(g.tables.wallet_entries ?? [])].filter(([, r]) => str(r.wallet_uuid) === id).map(([k]) => k);
  const own = ['currency_budgets', 'currency_budget_allocations'].flatMap((t) => [...(g.tables[t] ?? [])].filter(([, r]) => str(r.currency) === `wallet:${id}`).map(([k]) => gone(t, k)));
  return [...deleteTxs(g, ids, false), ...own, ...cards.flatMap((c) => setAccounts(c.id, c.accounts)), gone('wallets', id)];
}
/** The main balance has no row of its own, so its name is a setting. Empty: "Main" again. */
export const nameMain = (name: string): Change[] => [make('settings', SETTING.mainName, { value: name.trim().slice(0, 40) })];

/** Which wallets "All wallets" leaves out. It goes along to the person's phones. */
/** `group`: the same choice for a family group. It is the person's own, so it is kept with their Personal. */
export const leaveOut = (ids: string[], group?: string): Change[] => [make('settings', group ? settingFor('allWalletsOut', group) : SETTING.walletsOut, { value: ids.join(',') })];
/** The id of a setting of this person for one family group (DeterministicIdentity.v5). */
export const settingFor = (name: string, group: string) => derived(`setting|${name}|${group}`);

/** A new view, or what an old one is now. It is the person's own, so it goes along to their phones. */
export const putView = (v: View, group?: string): Change[] => [make('settings', v.id, { value: viewText(v, group) })];
/** The view and its total. The wallets in it stay as they are. */
export const deleteView = (g: Ground, id: string): Change[] => [...['currency_budgets', 'currency_budget_allocations'].flatMap((t) => [...(g.tables[t] ?? [])].filter(([, r]) => str(r.currency) === planOfView(id)).map(([k]) => gone(t, k))), gone('settings', id)];

/** The ready-made split for every new total. */
export const keepPreset = (text: string, group?: string): Change[] => [make('settings', group ? settingFor('walletSplit', group) : SETTING.walletSplit, { value: text })];

/** What takes a list of changes back. A row that was made is deleted, a field that changed gets its old value. */
export const reverse = (tables: Tables, changes: Change[]): Change[] => changes.map(({ t, id, v }) => {
  const r = tables[t]?.get(id);
  return r ? change(t, id, Object.fromEntries(Object.keys(v).map((f) => [f, f === '_deleted' ? false : r[f] ?? null]))) : gone(t, id);
});

/** A row of the app's own categories is only in Drive once a phone sent it. */
const categoryRow = (g: Ground, key: string, v: Row): Change => {
  const id = [...(g.tables.categories ?? [])].find(([, r]) => str(r.key) === key)?.[0];
  return id ? change('categories', id, v) : make('categories', `builtin.${key}`, { key, is_builtin: true, ...v });
};
const asset = (icon: string) => `lucide_icon${icon}`;
/** CategoryRepository.create and update. Its first name, or none, gives one of the app's own categories its name back. */
export function saveCategory(g: Ground, old: Category | undefined, to: { name: string; icon: string; tint?: number }, order: number): Change[] {
  const name = to.name.trim(), color_index = to.tint ?? null;
  if (!old) { const id = crypto.randomUUID().toLowerCase(); return [make('categories', id, { key: `custom_${id}`, is_builtin: false, name, name_language: null, icon_asset: asset(to.icon), color_index, sort_order: order, is_hidden: false, created_at: seconds() })]; }
  const first = old.base != null && (!name || fold(name) === fold(old.base)), named = !first && name !== old.name;
  return [categoryRow(g, old.key!, { ...(first ? { name: null, name_language: null } : named ? { name, name_language: null } : {}), icon_asset: to.icon === old.plain ? null : asset(to.icon), color_index })];
}
export const hideCategory = (g: Ground, key: string, hidden: boolean): Change[] => [categoryRow(g, key, { is_hidden: hidden })];
/** Only the rows whose place changed. */
export const orderCategories = (g: Ground, was: Category[], now: Category[]): Change[] => now.filter((c) => c.key && was.find((x) => x.key === c.key)?.order !== c.order).map((c) => categoryRow(g, c.key!, { sort_order: c.order }));
/** One that a row still points at stays: that row would lose its name. */
export function deleteCategory(g: Ground, key: string): Change[] {
  if (['transactions', 'wallet_entries', 'budget_allocations', 'currency_budget_allocations'].some((t) => [...(g.tables[t]?.values() ?? [])].some((r) => str(r.category_key ?? r.category).replace(/^category\./, '') === key))) return [];
  return [...(g.tables.categories ?? [])].filter(([, r]) => str(r.key) === key && str(r.key).startsWith('custom_')).map(([id]) => gone('categories', id));
}
export const keepTags = (text: string): Change[] => [make('settings', SETTING.tags, { value: text })];

/** An allocation that follows a repeat. Only in months where the category has none: what the person planned stays. */
export function allocateLike(g: Ground, cat: string, x: Like): Change[] {
  const key = g.keyOf(cat), taken = new Set([...(g.tables.budget_allocations?.values() ?? [])].filter((r) => str(r.category_key).replace(/^category\./, '') === key).map((r) => monthFrom(r.month_date))), free = x.months.filter(({ m }) => !taken.has(m));
  if (!free.length) return [];
  const row = (m: Month, times: number): Row => ({ category_key: key, allocated_amount: x.perTime * times, month_date: monthValue(m) }), group = fresh();
  if (x.plain) return free.map(({ m, times }, k) => (k ? make('budget_allocations', derived(`allocinstance|${group}|${yyyymm(m)}`), { ...row(m, times), is_recurring: true, parent_allocation_uuid: group }) : make('budget_allocations', group, { ...row(m, times), is_recurring: true })));
  const repeat_rule = textOf({ ...x.pattern, group, from: x.start, lane: String(x.perTime) });
  return free.map(({ m, times }) => make('budget_allocations', derived(`allocrepeat|${group}|${yyyymm(m)}`), { ...row(m, times), is_recurring: false, repeat_rule }));
}

/** The balance is a start and every row after it, so a correction moves the start. Nothing else changes. */
export const adjustBalance = (g: Ground, by: number): Change[] => (!by ? [] : g.group
  ? [change('groups', g.group, { balance_offset: num(g.tables.groups?.get(g.group)?.balance_offset) + by })]
  : [make('settings', SETTING.offset, { value: num(g.tables.settings?.get(SETTING.offset)?.value) + by })]);

const RATE = ['fx_rate_micros', 'fx_rate_date', 'fx_rate_source', 'fx_locked_at'];
const micros = (cents: number, paid: number, apart: number) => Math.round((cents / paid) * 10 ** (6 + apart)), worth = (paid: number, rate: number, apart: number) => Math.round((paid * rate) / 10 ** (6 + apart));
/** The parts of a split income, each in the income's currency. */
function splitParts(g: Ground, id: string) {
  const cur = str(g.tables.transactions?.get(id)?.fx_currency).toUpperCase();
  return [...(g.tables.wallet_entries ?? [])].filter(([, r]) => str(r.split_of_tx_uuid) === id).map(([entry, r]) => {
    const wallet = str(g.tables.wallets?.get(str(r.wallet_uuid))?.currency).toUpperCase(), same = wallet === cur;
    return { entry, r, wallet, same, paid: same ? num(r.amount_minor) : num(r.split_source_minor) };
  });
}
/** What the main wallet sent to each part follows the income (WalletService.repriceInPlace). What arrived changes only in another currency. */
function splitAgain(g: Ground, id: string, cents: number, digits: (from: string) => number, main: string): Change[] {
  const r = g.tables.transactions.get(id)!, cur = str(r.fx_currency).toUpperCase(), rate = micros(cents, num(r.fx_amount), digits(cur));
  return splitParts(g, id).flatMap((p) => {
    const sent = worth(p.paid, rate, digits(cur)), market = p.wallet === main ? 1e6 : num(p.r.market_rate_micros), got = p.same ? p.paid : market > 0 ? Math.round((sent * 10 ** (6 + digits(p.wallet))) / market) - num(p.r.cost_fixed_fee_minor) : 0;
    const leg = [...g.tables.transactions].find(([, x]) => str(x.wallet_transfer_uuid) && str(x.wallet_transfer_uuid) === str(p.r.transfer_uuid))?.[0];
    if (!leg || sent <= 0 || got <= 0) return [];
    return [change('transactions', leg, { amount: sent }), change('wallet_entries', p.entry, { amount_minor: got, counter_amount_minor: sent, rate_micros: micros(sent, got, digits(p.wallet)) })];
  });
}
/** What one typed value is for: the part that stayed in the main wallet, or the whole income when nothing stayed. */
export function stayed(g: Ground, id: string): number {
  const whole = num(g.tables.transactions?.get(id)?.fx_amount), rest = whole - splitParts(g, id).reduce((a, p) => a + p.paid, 0);
  return rest || whole;
}
/** FxEditPlanner.received: what the bank really paid. From then on no rate changes it. In a split income it is the value of the part that
    stayed, so the whole row is worth that plus what the parts sent, at the same rate. `digits`: of a currency, beyond those of the main one. */
export function finalValue(g: Ground, id: string, cents: number, digits: (from: string) => number, main = ''): Change[] {
  const r = g.tables.transactions?.get(id), whole = num(r?.fx_amount), paid = stayed(g, id);
  if (!r || paid <= 0 || cents <= 0) return [];
  const apart = digits(str(r.fx_currency).toUpperCase()), rate = micros(cents, paid, apart), sent = paid < whole ? splitParts(g, id).map((p) => p.paid) : [];
  let amount = sent.length ? worth(whole, rate, apart) : cents;
  // The parts depend on the amount and the amount on the parts: a few rounds settle both.
  for (let k = 0; sent.length && k < 8; k++) { const at = micros(amount, whole, apart), next = cents + sent.reduce((a, p) => a + worth(p, at, apart), 0); if (next === amount) break; amount = next; }
  return [change('transactions', id, { amount, fx_rate_micros: rate, fx_is_received: true, fx_locked_at: r.fx_locked_at ?? seconds() }), ...splitAgain(g, id, amount, digits, main)];
}
/** And back: the row follows the rate again. A phone gives it the newest one. `rate`: one unit in the main currency. */
export function followRate(g: Ground, id: string, rate: number | undefined, digits: (from: string) => number, main = ''): Change[] {
  const r = g.tables.transactions?.get(id), micros = rate ? rate * 1e6 : num(r?.fx_entry_rate_micros) || num(r?.fx_rate_micros);
  if (!r || !micros) return [];
  const cents = Math.round(num(r.fx_amount) * (Math.max(0, micros - num(r.fx_spread_micros)) / 1e6) * 10 ** -digits(str(r.fx_currency).toUpperCase()) * (1 - num(r.fx_fee_bps) / 1e4));
  return [change('transactions', id, { amount: cents, fx_is_received: false, ...Object.fromEntries(RATE.map((f) => [f, null])) }), ...splitAgain(g, id, cents, digits, main)];
}
