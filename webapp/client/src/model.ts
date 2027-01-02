// The rules of the app with no screen in them: months, card statements, balances, allocations.
// Money is always whole cents, like in the app's database. Dates are text, YYYY-MM-DD.

import type { Pattern, Weekend } from './repeat';
import { LANG, tr } from './i18n';
import type { Link, Log } from './family';

import { ownerOf } from './accounts';

export type Month = string; // YYYY-MM
export interface Tx {
  id: string; date: string; title: string; cat: string;
  /** Signed: below zero is money going out. In the wallet's own currency. */
  cents: number;
  wallet: string;
  card?: string;
  repeats?: boolean;
  /** How it repeats, and where a day on a weekend goes. Missing when only a newer phone can say it. */
  pattern?: Pattern; weekend?: Weekend;
  /** Rows that came from the same repeat or installment plan. */
  series?: string;
  installment?: [number, number];
  /** Money moved between the person's own wallets: not income, not an expense. */
  transfer?: boolean;
  /** A card statement shown as one row. Worked out, never stored. */
  statement?: string;
  /** The month of the plan it counts in, when that is not the month of its date. */
  month?: Month;
  /** Real data: the statement the phone put it on. */
  stmt?: string;
  /** Real data: where the money of a transfer came from. */
  from?: string;
  /** The same on both sides of a transfer between the person's own wallets. */
  move?: string;
  /** All wallets: the wallet it is in, and its amount there when that is another currency. Worked out, never stored. */
  at?: string; was?: { cents: number; cur: string };
  /** All wallets: a transfer shown as one row. It is neither money in nor money out. */
  joined?: boolean;
  /** Counts in the balance, but is not a row of the list: see `listed`. */
  unlisted?: 'head' | 'leg' | 'received';
  /** One part of a split income: the id of that income. */
  partOf?: string;
  /** An income split between wallets: what went out of the main one. */
  sent?: number;
  /** Card installments: the day and the full value of the whole purchase. */
  purchase?: { date: string; cents: number };
  /** A whole card purchase shown as one row, with its number of installments. Worked out, never stored. */
  whole?: number;
  /** An installment that was paid early: shown, never counted. */
  early?: boolean;
  /** The payment that settled it. */
  paidBy?: string;
  /** The payment itself: installments paid before their month. */
  advance?: boolean;
  /** The purchase was cancelled: the credit that gives the money back. */
  refunded?: string;
  /** That credit itself. */
  refund?: boolean;
  /** How often it repeats, in words. Real data only. */
  every?: string;
  /** Real data: why this row is changed on the phone, not here. */
  locked?: string;
  /** Real data: its amount follows an exchange rate, so the phone changes it. */
  rated?: boolean;
  /** In a family group: who added it, and who changed what. */
  log?: Log;
  /** One side of money moved between Personal and a family group. Unlike `transfer`, it counts. */
  link?: Link;
  /** Received in another currency. `cents` is always in the wallet's own. */
  fx?: { cur: string; cents: number; rate?: number; /** The value was typed, so no rate changes it. */ typed: boolean };
}
export interface Card { id: string; name: string; last4: string; brand: string; color: string; closes: number; due: number; limit: number; main?: boolean; /** Whose it is, from which statement on (accounts.ts). None: the main wallet's. */ accounts?: string; /** Deleted, but its statements still count. */ gone?: boolean }
export interface Wallet { id: string; name: string; currency: string; opening: number; main?: boolean }
/** A plan that is not Main's: the one that wallets of a currency share (WalletBudgets.swift), a wallet's own, or the total for every wallet together. */
export interface Purse { /** Of its money. */ currency: string; /** One wallet's own plan. */ wallet?: string; /** For all wallets together. */ total?: boolean; /** The total of one of the person's own views. */ view?: string; /** The month an amount was set. It holds until the next one. */ budgets: Record<Month, number>; plans: { month: Month; cat: string; cents: number; /** Holds from its month on. */ on: boolean; /** Another repeat, made on a phone. */ every?: string }[] }
/** A name and the accounts added up in it: "main" or a wallet's id. */
export interface View { id: string; name: string; accounts: string[]; order: number }
export interface Tag { id: string; name: string; color: string; cats: string[]; /** The number of its color (PALETTE). */ tint?: number; /** The phones show the icon of this category. Only kept here. */ icon?: string }
export interface Category { name: string; icon: string; /** The number of its color, or none for the color of the app. */ tint?: number; /** What the phone calls it in its rows. */ key?: string; order: number; hidden?: boolean; /** A category of the app: its first name. None: the person made it. */ base?: string; /** And its first icon. */ plain?: string }
export interface Data {
  txs: Tx[]; cards: Card[]; wallets: Wallet[]; tags: Tag[];
  /** Made-up data: its categories, once one was changed. */
  cats?: Category[];
  budgets: Record<Month, number>;
  allocations: Record<Month, Record<string, number>>;
  purses?: Purse[];
  /** Wallets that the person took out of "All wallets". */
  out?: string[];
  views?: View[];
  /** Closed wallets. A card can still have statements of one. */
  archived?: string[];
  /** The ready-made split for every new total (presets.ts). */
  preset?: string;
  /** Spending of archived wallets: it still counts in the budget of its currency, and nowhere else. */
  closed?: Tx[];
  /** Statement id to the day it was, or will be, paid. */
  paid: Record<string, string>;
  /** Real data: the statements as the phone stored them, so their dates are not worked out again. */
  statements?: { id: string; card: string; closing: string; due: string; isPaid: boolean; paidOn?: string }[];
  /** What one unit of another currency is worth in the main one. */
  rates: Record<string, number>;
  /** Real data: installments paid early. Only for the lists. */
  early?: Tx[];
  /** Real data: how an allocation repeats, and who made it. By month and category. */
  about?: Record<Month, Record<string, { every?: string; log?: Log }>>;
}
export const budgetMonth = (t: Tx): Month => t.month ?? monthOf(t.date);

const two = (n: number) => String(n).padStart(2, '0');
export const iso = (y: number, m: number, d: number) => `${y}-${two(m)}-${two(d)}`;
export const monthOf = (date: string): Month => date.slice(0, 7);
/** The day alone, as the lists of the phones write it: "04". */
export const dayNumber = (date: string) => date.slice(8);
/** In a list with what is coming and what already happened, where one ends and the other begins. */
export const turnsAt = (list: { date: string }[], i: number, today: string) => i > 0 && list[i - 1].date > today !== list[i].date > today;
export const dayOf = (date: string) => Number(date.slice(8));
export const daysIn = (m: Month) => new Date(Date.UTC(Number(m.slice(0, 4)), Number(m.slice(5)), 0)).getUTCDate();
export const addMonths = (m: Month, n: number): Month => {
  const k = Number(m.slice(0, 4)) * 12 + Number(m.slice(5)) - 1 + n;
  return `${Math.floor(k / 12)}-${two((k % 12) + 1)}`;
};
/** A day of a month that always exists: 31 in April is the 30th. */
/** Where the month card starts: today in the current month, else the last day. */
export const startDay = (m: Month, today: string) => (monthOf(today) === m ? dayOf(today) : daysIn(m));
export const dayIn = (m: Month, day: number) => `${m}-${two(Math.min(day, daysIn(m)))}`;

const MONTHS = [tr('January'), tr('February'), tr('March'), tr('April'), tr('May'), tr('June'), tr('July'), tr('August'), tr('September'), tr('October'), tr('November'), tr('December')];
export const monthName = (m: Month) => MONTHS[Number(m.slice(5)) - 1];
export const monthShort = (m: Month) => monthName(m).slice(0, 3);
export const monthLabel = (m: Month) => `${monthShort(m)} ${m.slice(0, 4)}`;
/** The day and month of a date, in the order of the language. */
export const dayLabel = (date: string) => (LANG === 'pt' ? `${dayOf(date)} ${monthShort(monthOf(date)).toLowerCase()}` : `${monthShort(monthOf(date))} ${dayOf(date)}`);
export const dateLabel = (date: string) => `${dayLabel(date)}${LANG === 'pt' ? '' : ','} ${date.slice(0, 4)}`;
export const weekday = (date: string) => [tr('Sunday'), tr('Monday'), tr('Tuesday'), tr('Wednesday'), tr('Thursday'), tr('Friday'), tr('Saturday')][new Date(`${date}T00:00:00Z`).getUTCDay()];
export const ordinal = (n: number) => (LANG === 'pt' ? String(n) : n + (n % 100 > 10 && n % 100 < 14 ? 'th' : ['th', 'st', 'nd', 'rd'][n % 10] ?? 'th'));

export interface Statement { id: string; card: Card; closing: string; due: string; txs: Tx[]; total: number; /** What leaves the balance: the total less credit left from earlier statements. */ charged: number; status: 'Open' | 'Awaiting Payment' | 'Overdue' | 'Paid' | 'Scheduled'; paidOn?: string; payday: string }

/** Same rule as CreditCardService.swift: a purchase on the closing day is already on the next statement. */
export function statementDates(card: Card, date: string) {
  const month = monthOf(date);
  const closingMonth = dayOf(date) < Math.min(card.closes, daysIn(month)) ? month : addMonths(month, 1);
  return datesOf(card, closingMonth);
}
/** The days of the statement that closes in a month. */
export function datesOf(card: Card, closingMonth: Month) {
  const closing = dayIn(closingMonth, card.closes);
  const dueMonth = card.due > dayOf(closing) ? closingMonth : addMonths(closingMonth, 1);
  return { closing, due: dayIn(dueMonth, card.due) };
}

/** Same rule as CreditCardService.statementCharges: credit larger than its statement goes on to the next ones. */
function stored(data: Data, today: string): Statement[] {
  const byId = new Map<string, Tx[]>();
  for (const t of data.txs) if (t.stmt) { const l = byId.get(t.stmt); if (l) l.push(t); else byId.set(t.stmt, [t]); }
  const carry: Record<string, number> = {};
  const out: Statement[] = [];
  for (const s of [...data.statements!].sort((a, b) => a.closing.localeCompare(b.closing) || a.id.localeCompare(b.id))) {
    const card = data.cards.find((c) => c.id === s.card);
    const txs = byId.get(s.id);
    if (!card || !txs) continue;
    const total = txs.reduce((a, t) => a - t.cents, 0), net = total + (carry[s.card] ?? 0);
    carry[s.card] = Math.min(0, net);
    const status = s.isPaid ? (s.paidOn && s.paidOn > today ? 'Scheduled' : 'Paid') : today > s.due ? 'Overdue' : today >= s.closing ? 'Awaiting Payment' : 'Open';
    out.push({ id: s.id, card, closing: s.closing, due: s.due, txs: txs.sort((a, b) => a.date.localeCompare(b.date)), total, charged: Math.max(0, net), status, paidOn: s.paidOn, payday: s.due });
  }
  return out.sort((a, b) => b.due.localeCompare(a.due));
}

export function statements(data: Data, today: string): Statement[] {
  if (data.statements) return stored(data, today);
  const byId = new Map<string, Statement>();
  for (const tx of data.txs) {
    const card = tx.card && data.cards.find((c) => c.id === tx.card);
    if (!card) continue;
    const { closing, due } = statementDates(card, tx.date);
    const id = `${card.id}_${due}`;
    let s = byId.get(id);
    if (!s) {
      const paid = data.paid[id];
      const status = paid && paid <= today ? 'Paid' : today < closing ? 'Open' : today > due && !paid ? 'Overdue' : 'Awaiting Payment';
      s = { id, card, closing, due, txs: [], total: 0, charged: 0, status, paidOn: paid, payday: paid ?? due };
      byId.set(id, s);
    }
    s.txs.push(tx);
    s.total -= tx.cents;
  }
  for (const s of byId.values()) { s.charged = s.total; s.txs.sort((a, b) => a.date.localeCompare(b.date)); }
  return [...byId.values()].sort((a, b) => b.due.localeCompare(a.due));
}

/** Everything that moves a wallet, oldest first: card purchases are replaced by their statement. */
export function ledger(data: Data, wallet: string, today: string): (Tx & { after: number })[] {
  const w = data.wallets.find((x) => x.id === wallet)!;
  const rows = data.txs.filter((t) => t.wallet === wallet && !t.card);
  // A statement leaves the wallet that its card belonged to.
  for (const s of statements(data, today)) {
    if (s.charged && ownerOf(data, s.card.accounts, monthOf(s.closing)) === wallet) rows.push({ id: `st:${s.id}`, statement: s.id, date: s.payday, title: tr('{0} Statement', s.card.name), cat: tr('Credit Card'), cents: -s.charged, wallet });
  }
  rows.sort((a, b) => a.date.localeCompare(b.date));
  let after = w.opening;
  return rows.map((t) => ({ ...t, after: (after += t.cents) }));
}

/** The rows a person sees, with the same rules as MonthList.swift and WalletSplit.swift on the phone. The balance never
    reads this list. A card purchase shows once, on its day and at its full value, and moves no balance. An income split
    between wallets shows only what stayed. */
export function listed(data: Data, wallet: string, today: string): (Tx & { after: number })[] {
  const w = data.wallets.find((x) => x.id === wallet)!;
  const rows: Tx[] = ledger(data, wallet, today), groups = new Map<string, Tx[]>();
  for (const t of [...data.txs.filter((t) => t.card), ...(data.early ?? [])]) {
    if (t.wallet !== wallet) continue;
    if (t.card && t.installment && t.series) { const g = groups.get(t.series); if (g) g.push(t); else groups.set(t.series, [t]); } else rows.push(t);
  }
  // A purchase in parts shows where it began, also when its card went to another wallet on the way.
  const began = new Map<string, number>();
  for (const t of [...data.txs, ...(data.early ?? [])]) if (t.card && t.installment && t.series) began.set(t.series, Math.min(t.installment[0], began.get(t.series) ?? Infinity));
  for (const [series, parts] of groups) {
    const first = parts.reduce((a, t) => (t.installment![0] < a.installment![0] ? t : a));
    if (first.installment![0] !== began.get(series)) continue;
    const { installment, stmt: _stmt, month: _month, early: _early, ...rest } = first;
    rows.push({ ...rest, id: `whole:${series}`, whole: installment![1], date: first.purchase?.date ?? first.date, cents: first.purchase?.cents || parts.reduce((a, t) => a + t.cents, 0) });
  }
  // A split income first and its parts right after it, so the balance next to each row is right.
  const order = (t: Tx) => (t.sent ? 0 : t.unlisted === 'leg' ? 1 : 2);
  rows.sort((a, b) => a.date.localeCompare(b.date) || order(a) - order(b));
  let after = w.opening;
  const out: (Tx & { after: number })[] = [];
  for (const t of rows) {
    if (!t.card && !t.early) after += t.cents;
    if (!t.unlisted) out.push({ ...t, cents: t.sent ? Math.max(0, t.cents - t.sent) : t.cents, after: after - (t.sent ?? 0) });
  }
  return out;
}

/** Adds up listed rows. A statement already holds its purchases, so they never count together. */
export const sumListed = (rows: Tx[]) => { const bills = rows.some((t) => t.statement); return rows.reduce((a, t) => (t.early || t.joined || (bills && t.card) ? a : a + t.cents), 0); };

/** The balance at the end of each day of a month. */
export function dailyBalance(rows: { date: string; after: number }[], opening: number, month: Month): number[] {
  const out: number[] = [];
  let last = opening;
  let k = 0;
  for (let day = 1; day <= daysIn(month); day++) {
    const date = `${month}-${two(day)}`;
    while (k < rows.length && rows[k].date <= date) last = rows[k++].after;
    out.push(last);
  }
  return out;
}

export interface Allocation { cat: string; planned: number; used: number }
/** Spending counts in the month of the purchase, also on a card, like in the app. */
export function plan(data: Data, month: Month, wallet: string) {
  const spent: Record<string, number> = {};
  let used = 0;
  for (const t of data.closed ? [...data.txs, ...data.closed] : data.txs) {
    if (t.cents >= 0 || t.transfer || t.wallet !== wallet) continue;
    if (monthOf(t.date) === month) used -= t.cents;
    if (budgetMonth(t) === month) spent[t.cat] = (spent[t.cat] ?? 0) - t.cents;
  }
  const planned = data.allocations[month] ?? {};
  const allocations: Allocation[] = Object.entries(planned).map(([cat, cents]) => ({ cat, planned: cents, used: spent[cat] ?? 0 })).sort((a, b) => b.planned - a.planned);
  const outside = Object.entries(spent).filter(([cat]) => !(cat in planned)).map(([cat, used]) => ({ cat, used })).sort((a, b) => b.used - a.used);
  const sum = (list: number[]) => list.reduce((a, b) => a + b, 0);
  const budget = data.budgets[month] ?? 0;
  const allocated = sum(allocations.map((a) => a.planned));
  return { allocations, outside, budget, allocated, unallocated: budget - allocated, /** Dated in this month. */ used, /** Planned in this month. */ spent: sum(Object.values(spent)) };
}

export interface Missing { key: string; id: string; title: string; cat: string; every: string; cents: number }
/** Repeating and installment expenses of this month or a later one whose category has no allocation (BudgetAllocationService.missingAllocations). */
export function missing(data: Data, month: Month, today: string, wallet: string): Missing[] {
  if (month < monthOf(today)) return [];
  const planned = data.allocations[month] ?? {}, found = new Map<string, Missing & { date: string }>();
  for (const t of data.txs) {
    if (t.cents >= 0 || t.transfer || t.wallet !== wallet || budgetMonth(t) !== month || t.cat in planned || t.cat === tr('Credit Card') || !(t.repeats || t.installment)) continue;
    const key = `${t.series ?? t.id}|${t.cat}`, old = found.get(key), first = !old || t.date < old.date ? t : undefined;
    found.set(key, { key, cat: t.cat, cents: (old?.cents ?? 0) - t.cents, ...(first ? { id: t.id, title: t.title, date: t.date, every: t.installment ? tr('Installments') : t.every ?? tr('Every month') } : { id: old!.id, title: old!.title, date: old!.date, every: old!.every }) });
  }
  return [...found.values()].sort((a, b) => b.cents - a.cents || a.title.localeCompare(b.title));
}

export interface Filter { type: 'all' | 'income' | 'expense'; cat: string; method: 'all' | 'cash' | 'card'; repeats: boolean; installments: boolean; unplanned: boolean; text: string }
export const NO_FILTER: Filter = { type: 'all', cat: '', method: 'all', repeats: false, installments: false, unplanned: false, text: '' };
export function matches(t: Tx, f: Filter, planned: Record<string, number>) {
  if (f.type !== 'all' && t.joined) return false;
  if (f.type === 'income' && t.cents <= 0) return false;
  if (f.type === 'expense' && t.cents >= 0) return false;
  if (f.cat && t.cat !== f.cat) return false;
  if (f.method === 'cash' && (t.card || t.statement)) return false;
  if (f.method === 'card' && !t.card && !t.statement) return false;
  if (f.repeats && !t.repeats) return false;
  if (f.installments && !t.installment && !t.whole) return false;
  if (f.unplanned && (t.cents > 0 || t.statement || t.transfer || t.cat in planned)) return false;
  return !f.text || titleOf(t).includes(bare(f.text));
}
/** As people type it: "itau" finds "Itaú". */
const bare = (text: string) => text.normalize('NFD').replace(/\p{M}/gu, '').toLowerCase().trim();

const titles = new WeakMap<Tx, string>();
/** Made once for each row, not on every letter. */
const titleOf = (t: Tx) => { let x = titles.get(t); if (x == null) titles.set(t, (x = bare(t.title))); return x; };

/** A search looks in every month (search/rules.md of the project, for all apps). `next`: after today, the soonest first,
    and only the next one of a repeat, of installments or of a card's statements. `done`: today and before, newest first. */
export function search<T extends Tx>(rows: T[], f: Filter, today: string, plans: Data['allocations']): { next: T[]; done: T[] } {
  const found = rows.filter((t) => matches(t, f, plans[budgetMonth(t)] ?? {})), seen = new Set<string>();
  const first = (t: T) => { const key = t.statement ? `st:${t.title}` : t.series; if (!key) return true; if (seen.has(key)) return false; seen.add(key); return true; };
  return { next: found.filter((t) => t.date > today).sort((a, b) => a.date.localeCompare(b.date)).filter(first), done: found.filter((t) => t.date <= today).reverse() };
}

let decimals = 2;
/** How many digits the main currency has after the point. Yen has none. */
export const setDecimals = (n: number) => { decimals = n; };
/** "1,234.5" or "1234,50" to cents. null = not an amount. */
export function parseMoney(text: string, digits = decimals): number | null {
  const clean = text.replace(/[^\d.,]/g, '');
  const at = Math.max(clean.lastIndexOf('.'), clean.lastIndexOf(','));
  // A last group of exactly three digits is thousands: 1,234 is one thousand two hundred thirty-four.
  const pointed = at >= 0 && clean.length - at - 1 !== 3;
  const whole = (pointed ? clean.slice(0, at) : clean).replace(/[.,]/g, '');
  const part = (pointed ? clean.slice(at + 1) : '').slice(0, digits).padEnd(digits, '0');
  if (!whole && !pointed) return null;
  const cents = Number((whole || '0') + part);
  return Number.isSafeInteger(cents) && cents > 0 ? cents : null;
}

/** Cents split in parts that add up to the whole: the first ones carry the odd cents. */
export const split = (cents: number, parts: number) => Array.from({ length: parts }, (_, k) => Math.floor(cents / parts) + (k < cents % parts ? 1 : 0));
