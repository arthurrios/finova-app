// What a reviewed bank file changes in the rows. Plain functions, like write.ts.
import { samePurchase } from './bank-plan';
import type { Row } from './drive';
import { addMonths, monthOf, type Month } from './model';
import { addTx, change, dayFrom, dayValue, derived, fresh, make, monthValue, onCard, pay, statement, statementFor, type Change, type Ground } from './write';

export interface Ready { title: string; cat: string; /** Below zero is money out. */ cents: number; date: string; part?: [number, number] }
/** Where the rows go. `bill`: the month that the bill closes in, when the file is one bill of a card. */
export interface Target { wallet: string; card?: string; bill?: Month }
export interface Payment { card: string; date: string; cents: number }
export interface Done { changes: Change[]; /** Parts of purchases that were already there, and got the amount and the bill of the file. */ matched: number; /** Parts of the same purchases that come along. */ others: number; /** Bills that are paid now. */ paid: number }

const num = (v: unknown) => (typeof v === 'number' ? v : 0), str = (v: unknown) => (typeof v === 'string' ? v : ''), months = (m: Month) => Number(m.slice(0, 4)) * 12 + Number(m.slice(5, 7));
/** The bill of a card in the month it is due: some cards close the month before. */
export const billOf = (card: { closes: number; due: number }, due: string): Month => addMonths(monthOf(due), card.due > card.closes ? 0 : -1);

export function importRows(g: Ground, rows: Ready[], to: Target, paid: Payment[] = []): Done {
  const out: Change[] = [], done: Done = { changes: out, matched: 0, others: 0, paid: 0 };
  // Every part of a purchase on this card: those that are there, and those this file brings.
  const parts = to.card ? [...(g.tables.transactions ?? [])].filter(([, r]) => num(r.installment_number) && str(r.credit_card_uuid) === to.card).map(([id, r]) => ({ id, r, used: false, mine: false })) : [];
  const closing = (id: unknown): Month | undefined => { const r = g.tables.credit_card_statements?.get(str(id)) ?? out.find((c) => c.t === 'credit_card_statements' && c.id === id)?.v; return r && monthOf(dayFrom(r.closing_date)); };
  const near = (a: number, b: number) => Math.abs(a - b) <= Math.max(100, b * 0.05);
  for (const x of rows) {
    const cents = Math.abs(x.cents), on = to.card ? to.bill ?? monthOf(statementFor(g, to.card, x.date)) : undefined;
    if (!to.card || !x.part || x.cents > 0) {
      const title = x.part ? `${x.title} ${x.part.join('/')}` : x.title, rows = addTx({ ...g, tables: to.bill ? { ...g.tables, credit_card_statements: new Map() } : g.tables }, { title, cat: x.cat, cents: x.cents, date: x.date, mode: 'once', parts: 1, wallet: to.wallet, ...(to.bill ? {} : { card: to.card }) });
      // On a bill of the bank, the row is on that bill, whatever its day says.
      if (to.bill) { const s = statement(g, to.card!, to.bill, out); rows[0].v = { ...rows[0].v, ...onCard(to.card!, s.id), is_statement_overridden: true }; }
      out.push(...rows.filter((c) => c.t !== 'credit_card_statements' || !out.some((o) => o.id === c.id)));
      continue;
    }
    const [n, of] = x.part, same = parts.filter((p) => num(p.r.total_installments) === of && samePurchase(str(p.r.title), x.title) && near(num(p.r.amount), cents));
    const apart = (p: (typeof parts)[number]) => { const m = closing(p.r.statement_uuid); return m ? Math.abs(months(m) + n - num(p.r.installment_number) - months(on!)) : 99; };
    const first = (l: typeof parts) => l.filter((p) => apart(p) <= 1).sort((a, b) => apart(a) - apart(b))[0];
    const was = first(same.filter((p) => !p.used && num(p.r.installment_number) === n));
    if (was) {
      was.used = true;
      const s = statement(g, to.card, on!, out), v: Row = {};
      if (num(was.r.amount) !== cents) v.amount = cents;
      if (str(was.r.statement_uuid) !== s.id) Object.assign(v, { statement_uuid: s.id, date: dayValue(s.due), budget_month_date: monthValue(monthOf(s.due)) });
      if (Object.keys(v).length) out.push(change('transactions', was.id, v));
      if (!was.mine) done.matched++; else done.others--;
      continue;
    }
    const row = (k: number, head: string, whole: number) => {
      const s = statement(g, to.card!, addMonths(on!, k - n), out), when = { date: dayValue(s.due), unadjusted_date: dayValue(s.due), budget_month_date: monthValue(monthOf(s.due)), series_period: monthValue(monthOf(s.due)) };
      const c = make('transactions', derived(`installment|${head}|${k}`), { title: x.title, category: g.keyOf(x.cat), type: 'expense', business_day_rule: 'exact', ...when, amount: cents, original_amount: whole, total_installments: of, installment_number: k, parent_transaction_uuid: head, is_recurring: false, has_installments: false, ...onCard(to.card!, s.id) });
      out.push(c); parts.push({ id: c.id, r: c.v, used: k === n, mine: true });
    };
    // The purchase is there without this part.
    const kin = first(same.filter((p) => num(p.r.installment_number) !== n && str(p.r.parent_transaction_uuid))), head = kin && str(kin.r.parent_transaction_uuid);
    if (head && !parts.some((p) => str(p.r.parent_transaction_uuid) === head && num(p.r.installment_number) === n)) { row(n, head, num(kin.r.original_amount) || cents * of); continue; }
    const own = fresh(), start = addMonths(monthOf(statement(g, to.card, on!, out).due), 1 - n);
    out.push(make('transactions', own, { title: `${x.title} - Installment Parent`, category: g.keyOf(x.cat), type: 'expense', business_day_rule: 'exact', amount: 0, date: dayValue(`${start}-01`), budget_month_date: monthValue(start), is_recurring: false, has_installments: true, original_amount: cents * of, total_installments: of }));
    for (let k = 1; k <= of; k++) row(k, own, cents * of);
    done.others += of - 1;
  }
  // A payment in the account pays the bill that was due nearest to that day.
  const taken = new Set<string>();
  for (const p of paid) {
    const gap = (r: Row) => Math.abs(num(r.due_date) - dayValue(p.date)) / 86_400, bill = [...(g.tables.credit_card_statements ?? [])].filter(([, r]) => str(r.credit_card_uuid) === p.card && gap(r) <= 25).sort((a, b) => gap(a[1]) - gap(b[1]))[0];
    if (!bill || bill[1].is_paid === true || bill[1].is_paid === 1 || taken.has(bill[0])) continue;
    taken.add(bill[0]); out.push(...pay(bill[0], Math.abs(p.cents), p.date)); done.paid++;
  }
  return done;
}

// ---- Files added before ----
/** One file that was added from this browser: its name, and the rows it made with how each one was. */
export interface Imported { at: number; name: string; /** The same file again gives the same mark. */ mark: string; count: number; rows: [string, string, string][] }
const LOOK = ['title', 'amount', 'amount_minor', 'date', 'category', 'type', 'kind'];
/** How a row is, in a few letters: enough to see that someone changed it. */
const lookOf = (r: Row) => LOOK.map((k) => String(r[k] ?? '')).join('|').split('').reduce((h, c) => Math.imul(h, 31) + c.charCodeAt(0) | 0, 7).toString(36);
export const imported = (name: string, mark: string, count: number, changes: Change[], at = Date.now()): Imported => ({ at, name, mark, count, rows: changes.filter((c) => (c.t === 'transactions' || c.t === 'wallet_entries') && c.v._deleted === false).map((c) => [c.t, c.id, lookOf(c.v)]) });
/** Takes the rows of a file away. What someone changed after stays, and so does the purchase it is a part of. */
export function takeOut(tables: Ground['tables'], x: Imported): { changes: Change[]; kept: number } {
  const there = x.rows.flatMap(([t, id, was]) => { const r = tables[t]?.get(id); return r ? [{ t, id, r, same: lookOf(r) === was }] : []; }), out = new Set(there.filter((a) => a.same).map((a) => a.id));
  for (const [id, r] of tables.transactions ?? []) if (!out.has(id)) out.delete(str(r.parent_transaction_uuid));
  return { changes: there.filter((a) => out.has(a.id)).map((a) => ({ t: a.t, id: a.id, v: { _deleted: true } })), kept: there.filter((a) => !a.same).length };
}
