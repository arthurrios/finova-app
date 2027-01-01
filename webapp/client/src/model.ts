// The rules of the app with no screen in them: months, card statements, balances, allocations.
// Money is always whole cents, like in the app's database. Dates are text, YYYY-MM-DD.

export type Month = string; // YYYY-MM
export interface Tx {
  id: string; date: string; title: string; cat: string;
  /** Signed: below zero is money going out. In the wallet's own currency. */
  cents: number;
  wallet: string;
  card?: string;
  repeats?: boolean;
  /** Rows that came from the same repeat or installment plan. */
  series?: string;
  installment?: [number, number];
  /** Money moved between the person's own wallets: not income, not an expense. */
  transfer?: boolean;
  /** A card statement shown as one row. Worked out, never stored. */
  statement?: string;
}
export interface Card { id: string; name: string; last4: string; brand: string; color: string; closes: number; due: number; limit: number; main?: boolean }
export interface Wallet { id: string; name: string; currency: 'USD' | 'EUR'; opening: number; main?: boolean }
export interface Tag { id: string; name: string; color: string; cats: string[] }
export interface Data {
  txs: Tx[]; cards: Card[]; wallets: Wallet[]; tags: Tag[];
  budgets: Record<Month, number>;
  allocations: Record<Month, Record<string, number>>;
  /** Statement id to the day it was, or will be, paid. */
  paid: Record<string, string>;
}

const two = (n: number) => String(n).padStart(2, '0');
export const iso = (y: number, m: number, d: number) => `${y}-${two(m)}-${two(d)}`;
export const monthOf = (date: string): Month => date.slice(0, 7);
export const dayOf = (date: string) => Number(date.slice(8));
export const daysIn = (m: Month) => new Date(Date.UTC(Number(m.slice(0, 4)), Number(m.slice(5)), 0)).getUTCDate();
export const addMonths = (m: Month, n: number): Month => {
  const k = Number(m.slice(0, 4)) * 12 + Number(m.slice(5)) - 1 + n;
  return `${Math.floor(k / 12)}-${two((k % 12) + 1)}`;
};
/** A day of a month that always exists: 31 in April is the 30th. */
export const dayIn = (m: Month, day: number) => `${m}-${two(Math.min(day, daysIn(m)))}`;

const MONTHS = ['January', 'February', 'March', 'April', 'May', 'June', 'July', 'August', 'September', 'October', 'November', 'December'];
export const monthName = (m: Month) => MONTHS[Number(m.slice(5)) - 1];
export const monthShort = (m: Month) => monthName(m).slice(0, 3);
export const monthLabel = (m: Month) => `${monthShort(m)} ${m.slice(0, 4)}`;
export const dateLabel = (date: string) => `${monthShort(monthOf(date))} ${dayOf(date)}, ${date.slice(0, 4)}`;
export const weekday = (date: string) => ['Sunday', 'Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday'][new Date(`${date}T00:00:00Z`).getUTCDay()];
export const ordinal = (n: number) => n + (n % 100 > 10 && n % 100 < 14 ? 'th' : ['th', 'st', 'nd', 'rd'][n % 10] ?? 'th');

export interface Statement { id: string; card: Card; closing: string; due: string; txs: Tx[]; total: number; status: 'Open' | 'Awaiting Payment' | 'Overdue' | 'Paid'; payday: string }

/** Same rule as CreditCardService.swift: a purchase on the closing day is already on the next statement. */
export function statementDates(card: Card, date: string) {
  const month = monthOf(date);
  const closingMonth = dayOf(date) < Math.min(card.closes, daysIn(month)) ? month : addMonths(month, 1);
  const closing = dayIn(closingMonth, card.closes);
  const dueMonth = card.due > dayOf(closing) ? closingMonth : addMonths(closingMonth, 1);
  return { closing, due: dayIn(dueMonth, card.due) };
}

export function statements(data: Data, today: string): Statement[] {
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
      s = { id, card, closing, due, txs: [], total: 0, status, payday: paid ?? due };
      byId.set(id, s);
    }
    s.txs.push(tx);
    s.total -= tx.cents;
  }
  for (const s of byId.values()) s.txs.sort((a, b) => a.date.localeCompare(b.date));
  return [...byId.values()].sort((a, b) => b.due.localeCompare(a.due));
}

/** Everything that moves a wallet, oldest first: card purchases are replaced by their statement. */
export function ledger(data: Data, wallet: string, today: string): (Tx & { after: number })[] {
  const w = data.wallets.find((x) => x.id === wallet)!;
  const rows = data.txs.filter((t) => t.wallet === wallet && !t.card);
  if (w.main) {
    for (const s of statements(data, today)) {
      rows.push({ id: `st:${s.id}`, statement: s.id, date: s.payday, title: `${s.card.name} Statement`, cat: 'Credit Card', cents: -s.total, wallet });
    }
  }
  rows.sort((a, b) => a.date.localeCompare(b.date));
  let after = w.opening;
  return rows.map((t) => ({ ...t, after: (after += t.cents) }));
}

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
  for (const t of data.txs) {
    if (t.cents < 0 && !t.transfer && t.wallet === wallet && monthOf(t.date) === month) spent[t.cat] = (spent[t.cat] ?? 0) - t.cents;
  }
  const planned = data.allocations[month] ?? {};
  const allocations: Allocation[] = Object.entries(planned).map(([cat, cents]) => ({ cat, planned: cents, used: spent[cat] ?? 0 })).sort((a, b) => b.planned - a.planned);
  const outside = Object.entries(spent).filter(([cat]) => !(cat in planned)).map(([cat, used]) => ({ cat, used })).sort((a, b) => b.used - a.used);
  const sum = (list: number[]) => list.reduce((a, b) => a + b, 0);
  const budget = data.budgets[month] ?? 0;
  const allocated = sum(allocations.map((a) => a.planned));
  return { allocations, outside, budget, allocated, unallocated: budget - allocated, used: sum(Object.values(spent)) };
}

export interface Filter { type: 'all' | 'income' | 'expense'; cat: string; method: 'all' | 'cash' | 'card'; repeats: boolean; installments: boolean; unplanned: boolean; text: string }
export const NO_FILTER: Filter = { type: 'all', cat: '', method: 'all', repeats: false, installments: false, unplanned: false, text: '' };
export function matches(t: Tx, f: Filter, planned: Record<string, number>) {
  if (f.type === 'income' && t.cents <= 0) return false;
  if (f.type === 'expense' && t.cents >= 0) return false;
  if (f.cat && t.cat !== f.cat) return false;
  if (f.method === 'cash' && (t.card || t.statement)) return false;
  if (f.method === 'card' && !t.card && !t.statement) return false;
  if (f.repeats && !t.repeats) return false;
  if (f.installments && !t.installment) return false;
  if (f.unplanned && (t.cents > 0 || t.statement || t.transfer || t.cat in planned)) return false;
  return !f.text || `${t.title} ${t.cat}`.toLowerCase().includes(f.text.toLowerCase());
}

/** "1,234.5" or "1234,50" to cents. null = not an amount. */
export function parseMoney(text: string): number | null {
  const clean = text.replace(/[^\d.,]/g, '');
  const at = Math.max(clean.lastIndexOf('.'), clean.lastIndexOf(','));
  // A last group of exactly three digits is thousands: 1,234 is one thousand two hundred thirty-four.
  const decimals = at >= 0 && clean.length - at - 1 !== 3;
  const whole = (decimals ? clean.slice(0, at) : clean).replace(/[.,]/g, '');
  const part = decimals ? clean.slice(at + 1).slice(0, 2).padEnd(2, '0') : '00';
  if (!whole && !decimals) return null;
  const cents = Number((whole || '0') + part);
  return Number.isSafeInteger(cents) && cents > 0 ? cents : null;
}

/** Cents split in parts that add up to the whole: the first ones carry the odd cents. */
export const split = (cents: number, parts: number) => Array.from({ length: parts }, (_, k) => Math.floor(cents / parts) + (k < cents % parts ? 1 : 0));
