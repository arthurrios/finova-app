// From the rows of a bank's file to transactions: clean titles, a category, what is already in Nituva, and what to ask.
// The same rules as the phones (ImportPlanner, Titles, Categorizer on Android). Nothing is saved here.
import { amountOf, body, column, dateOf, isDebit, leadingDate, type Table } from './bank-file';
import { SHOPS } from './bank-shops';
import { fold } from './categories';
import type { Tx } from './model';

/** One row of the file, read. Below zero is money out. */
export interface Entry { line: number; raw: string; text: string; date?: string; cents?: number; /** The bank's own category. */ bank?: string; bad?: [Bad, string]; /** A line with the balance, not money that moved. */ balance?: boolean; rounded?: boolean; /** Money in both columns: only the person knows. */ both?: boolean; /** The balance printed beside it does not follow. */ off?: boolean; /** The card it was made with, on a bill with more than one. */ last4?: string }
export type Bad = 'date' | 'amount' | 'zero' | 'short';
/** new, twice (in this file) and like go in unless the person says no. The others stay out unless they say yes. */
export type State = 'new' | 'twice' | 'like' | 'same' | 'payment' | 'ask' | 'bad';
export interface PlanRow extends Entry { title: string; /** "3/10" */ part?: [number, number]; cat: string; state: State; /** The transaction it is, or looks like. */ other?: Tx }
/** What the person changed on one row, by its line in the file. */
export interface Choice { on?: boolean; cat?: string; title?: string; /** The row is money in, or out. */ income?: boolean; /** The card whose bill this paid. */ pays?: string }

// ---- Titles ----
const RAILS: [string, string][] = Object.entries({
  'transferencia enviada pelo pix': 'PIX', 'transferencia recebida pelo pix': 'PIX', 'transferencia enviada': 'Transferência', 'transferencia recebida': 'Transferência', 'pagamento de boleto': 'Boleto',
  'compra com cartao de credito': 'Crédito', 'compra com cartao de debito': 'Débito', 'compra no debito': 'Débito', 'compra no credito': 'Crédito', 'debito automatico': 'Débito automático', 'pagamento efetuado': 'Pagamento',
  'pix qrs': 'PIX', 'pix trf': 'PIX', 'pix enviado': 'PIX', 'pix recebido': 'PIX', saque: 'Saque', pagamento: 'Pagamento', boleto: 'Boleto', ted: 'TED', doc: 'DOC', pix: 'PIX',
});
const KEEP = new Set('PIX TED DOC CNPJ CPF S/A SA LTDA ME EPP IOF IPTU IPVA DARF FGTS INSS CEF BB ATM POS QR US UK TV CD'.split(' '));
const PART = /\s+(\d{1,2})\s*\/\s*(\d{1,2})\s*$/;
const partIn = (t: string): [number, number] | undefined => { const m = PART.exec(t), n = Number(m?.[1]), of = Number(m?.[2]); return m && of > 1 && n >= 1 && n <= of ? [n, of] : undefined; };
export interface Clean { title: string; rail?: string; part?: [number, number] }
export function clean(raw: string): Clean {
  const first = raw.normalize('NFC').replace(/\s+/g, ' ').trim();
  let t = first.replace(/(?<!\S)[-−+]?R\$(?!\S)/gi, ' ').replace(/\s+/g, ' ').trim().replace(/^\d{2}\/\d{2}\s+/, '');
  const part = partIn(t);
  if (part) t = t.replace(PART, '').replace(/[\s\-–—·:|]+(?:parcelas?|parc\.?)\s*$/i, '');
  t = t.replace(/\s+(?:AUT|DOC|NSU|REF)\s*[:.]?\s*\w{4,}\s*$/i, '').replace(/\s+\d{6,}\s*$/, '');
  const rail = RAILS.find(([p]) => fold(t).startsWith(p) && !/^\p{L}/u.test(t.slice(p.length)));
  if (rail) { t = t.slice(rail[0].length).replace(/^[ \-–—:·•]+/, ''); const c = /^(?:de|da|do|para|pelo|pela|em) (?=\S)/i.exec(t); if (c) t = t.slice(c[0].length); }
  const timed = t.replace(/^(?:(?:enviad[oa]|recebid[oa])\s+)?(?:\d{2}\/\d{2}\s+)?\d{2}:\d{2}\s+/i, '');
  t = (timed.trim() ? timed : t).replace(/^[ \-–—·•:,;/]+|[ \-–—·•:,;/]+$/g, '');
  const letters = t.match(/\p{L}/gu) ?? [];
  // Only what is all in capitals gets small letters, and short names of things keep theirs.
  if (letters.length && letters.filter((c) => c !== c.toLowerCase()).length / letters.length >= 0.9) t = t.split(' ').map((w, i) => (i && /^(d[aeo]s?|e|em|n[ao])$/i.test(w) ? w.toLowerCase() : KEEP.has(w.toUpperCase()) || (w.length <= 2 && /\p{L}/u.test(w)) ? w.toUpperCase() : w.toLowerCase().replace(/\p{L}/u, (c) => c.toUpperCase()))).join(' ');
  return { title: t.slice(0, 120).trim() || rail?.[1] || first, ...(rail ? { rail: rail[1] } : {}), ...(part ? { part } : {}) };
}

// ---- How alike two titles are ----
const words = (t: string) => new Set(fold(t).split(/[^\p{L}\p{N}]+/u).filter((w) => w.length > 2 && !/^\d+$/.test(w)));
const threes = (t: string) => { const s = `  ${fold(t)} `; return new Set(Array.from({ length: s.length - 2 }, (_, i) => s.slice(i, i + 3))); };
const both = <T,>(a: Set<T>, b: Set<T>) => [...a].filter((x) => b.has(x)).length;
export function alike(a: string, b: string): number {
  const x = threes(a), y = threes(b), dice = (2 * both(x, y)) / (x.size + y.size), p = words(a), q = words(b);
  if (!p.size || !q.size) return dice;
  const n = both(p, q), inside = n / Math.min(p.size, q.size);
  return Math.max(dice, n / (p.size + q.size - n), inside >= 0.8 ? inside : 0);
}
const bare = (t: string) => fold(t).replace(/\s+/g, ' ').replace(/ - installment parent$/, '').replace(PART, '').replace(/[\s\-–—·:|]+(?:parcela|parc\.?)?[\s\-–—·:|]*$/, '');
/** Two parts of one purchase. */
export const samePurchase = (a: string, b: string) => bare(a) === bare(b) || alike(bare(a), bare(b)) >= 0.8;

// ---- Categories ----
const RULES = SHOPS.map(([key, kind, first, names]) => ({ key, kind, first, names: names.split('|'), long: Math.max(...names.split('|').map((n) => n.length)) })).sort((a, b) => b.long - a.long || b.first - a.first);
const PAYS = ['pagamento de fatura', 'fatura cartao', 'pagto fatura', 'pagamento cartao de credito'], PAID = ['pagamento recebido', 'pagamento de fatura', 'pagamento fatura', 'pagto fatura'];
/** A guess from what the person chose before, the bank, and the names of shops. `named`: the category with a key. */
function guesser(past: Tx[], named: (key: string) => string | undefined, all: string[]) {
  const exact = new Map<string, Map<string, number>>(), byWord = new Map<string, Map<string, number>>(), add = (m: Map<string, Map<string, number>>, k: string, cat: string) => { const x = m.get(k) ?? new Map<string, number>(); x.set(cat, (x.get(cat) ?? 0) + 1); m.set(k, x); };
  const top = (x?: Map<string, number>) => [...(x ?? [])].sort((a, b) => b[1] - a[1])[0] as [string, number] | undefined, long = (t: string) => t.split(/[^\p{L}\p{N}]+/u).filter((w) => w.length > 3 && !/^\d+$/.test(w)), other = named('miscellaneous') ?? all[0] ?? '';
  for (const t of past) { const k = bare(t.title); if (!k) continue; add(exact, k, t.cat); for (const w of long(k)) add(byWord, w, t.cat); }
  return (c: Clean, income: boolean, bank?: string): string => {
    const t = bare(c.title), was = top(exact.get(t));
    if (was && (was[1] >= 2 || was[0] !== other)) return was[0];
    const votes = new Map<string, number>();
    for (const w of long(t)) for (const [cat, n] of byWord.get(w) ?? []) votes.set(cat, (votes.get(cat) ?? 0) + n);
    const vote = top(votes);
    if (vote && vote[1] >= 2) return vote[0];
    const said = bank && all.find((n) => fold(n) === fold(bank));
    if (said) return said;
    const shop = RULES.find((r) => (!r.kind || (r.kind === 'income') === income) && r.names.some((n) => t.includes(n)) && named(r.key));
    if (shop) return named(shop.key)!;
    const key = income && /salario|salary/.test(t) ? 'salary' : /fatura|cartao de credito/.test(t) ? 'creditCard' : c.rail === 'Boleto' ? 'bankSlip' : ['PIX', 'TED', 'DOC', 'Transferência'].includes(c.rail ?? '') ? 'transfer' : '';
    return (key && named(key)) || other;
  };
}

// ---- Rows ----
export function entries(t: Table): Entry[] {
  const s = t.shape, at = (r: string[], role: Parameters<typeof column>[1]) => (column(s, role) < 0 ? '' : r[column(s, role)] ?? '');
  return body(t.rows, s).map(({ line, cells }): Entry => {
    const raw = cells.filter((c) => c.trim()).join(' · '), day = at(cells, 'date'), lead = s.fused ? leadingDate(day, s.form) : undefined, text = at(cells, 'title') || lead?.rest || '', out: Entry = { line, raw, text, bank: at(cells, 'category') || undefined };
    if (cells.length !== t.width) return { ...out, text: text || raw, bad: ['short', ''] };
    if ((column(s, 'title') >= 0 || s.fused ? [text] : cells).some((c) => /^saldo( |$)/.test(fold(c)))) return { ...out, balance: true };
    const date = lead?.date ?? dateOf(day, s.form);
    if (!date) return { ...out, text: text || raw, bad: ['date', day] };
    const money = (role: 'amount' | 'debit' | 'credit') => amountOf(at(cells, role), s.mark), one = money('amount'), debit = money('debit'), credit = money('credit'), two = s.way === 'columns', a = Math.abs(debit?.cents ?? 0), b = Math.abs(credit?.cents ?? 0);
    const read = two ? (a ? debit : credit ?? debit) : one, cents = two ? b - a : !one ? 0 : s.way === 'flag' ? (isDebit(at(cells, 'flag')) ? -1 : 1) * Math.abs(one.cents) : s.way === 'plus' ? -one.cents : one.cents;
    if (!read) { const cell = two ? at(cells, 'debit') || at(cells, 'credit') : at(cells, 'amount'); return { ...out, text: text || raw, date, bad: [cell.trim() ? 'amount' : 'zero', cell] }; }
    if (!cents && !(a && b)) return { ...out, text: text || raw, date, bad: ['zero', ''] };
    return { ...out, date, cents: cents || -a, rounded: read.rounded || undefined, both: (two && !!a && !!b) || undefined };
  });
}
export interface Known { /** What is already where the rows go. */ here: Tx[]; /** Everything, to learn categories from. */ past: Tx[]; named: (key: string) => string | undefined; cats: string[]; /** It is the bill of a card. */ bill?: boolean; /** The day that bill is due. */ due?: string; /** The person still has to say how days or amounts are read. */ unsure?: boolean; /** A title for a payment of a card's bill, and for a row without one. */ payment: string; untitled: string }
const DAY = 86_400_000;
export function planRows(list: Entry[], k: Known): PlanRow[] {
  const keyOf = (date: string, cents: number, title: string, part?: [number, number]) => `${date}|${cents}|${fold(title)}|${part?.join('/') ?? ''}`, exact = new Map<string, Tx[]>(), amounts = new Map<number, Tx[]>(), push = <K,>(m: Map<K, Tx[]>, key: K, t: Tx) => { const l = m.get(key); if (l) l.push(t); else m.set(key, [t]); };
  for (const t of k.here) { const part = t.installment ?? partIn(t.title); push(exact, keyOf(t.date, t.cents, part ? t.title.replace(PART, '') : t.title, part), t); push(amounts, t.cents, t); }
  const guess = guesser(k.past, k.named, k.cats), used = new Map<string, number>(), seen = new Set<string>();
  // A bill prints the day of the purchase beside every part of it, and Nituva keeps the day of the bill.
  const taken = new Set<string>(), month = (d: string) => Number(d.slice(0, 4)) * 12 + Number(d.slice(5, 7));
  const partThere = (title: string, cents: number, date: string, part: [number, number]) => k.here.find((t) => t.installment?.[0] === part[0] && t.installment[1] === part[1] && t.cents === cents && !taken.has(t.id) && samePurchase(t.title, title)
    && (k.due ? month(t.date) === month(k.due) : [0, part[0] - 1].some((n) => Math.abs(month(t.date) - month(date) - n) <= 1)));
  return list.filter((e) => !e.balance).map((e): PlanRow => {
    const c = clean(e.text), title = c.title || k.untitled;
    if (e.bad || !e.date || !e.cents) return { ...e, title, cat: '', state: 'bad' };
    const { date, cents } = e, income = cents > 0, row = { ...e, title, part: c.part, cat: guess(c, income, e.bank) };
    if (e.both || k.unsure) return { ...row, state: 'ask' };
    const key = keyOf(date, cents, title, c.part), same = exact.get(key) ?? [], n = used.get(key) ?? 0;
    // Two equal coffees in Nituva and the same two in the file are the same two. A third is new.
    if (n < same.length) { used.set(key, n + 1); return { ...row, state: 'same', other: same[n] }; }
    const mine = c.part && partThere(title, cents, date, c.part);
    if (mine) { taken.add(mine.id); return { ...row, state: 'same', other: mine }; }
    const texts = [fold(e.text), fold(title)], pays = k.bill ? income && texts.some((t) => PAID.some((p) => t.includes(p)) || /^pagamento em \d{1,2}( de)? [a-z]{3}/.test(t)) : !income && (row.cat === k.named('creditCard') || texts.some((t) => PAYS.some((p) => t.includes(p))));
    if (pays) return { ...row, title: k.payment, cat: k.named('creditCard') ?? row.cat, state: 'payment' };
    if (same.length) { seen.add(key); return { ...row, state: 'new' }; }
    if (seen.has(key)) return { ...row, state: 'twice' };
    seen.add(key);
    const like = (amounts.get(cents) ?? []).filter((t) => Math.abs(Date.parse(t.date) - Date.parse(date)) <= 3 * DAY).map((t) => [t, alike(t.title, title)] as const).filter(([, s]) => s >= 0.6).sort((a, b) => b[1] - a[1])[0];
    return like ? { ...row, state: 'like', other: like[0] } : { ...row, state: 'new' };
  });
}
export const goesIn = (r: PlanRow, c: Choice = {}) => r.state !== 'bad' && !c.pays && (c.on ?? (r.state === 'ask' ? c.income !== undefined : r.state === 'new' || r.state === 'twice' || r.state === 'like'));
/** The amount a row goes in with, after what the person said about it. */
export const centsOf = (r: PlanRow, c: Choice = {}) => (c.income === undefined ? r.cents! : c.income ? Math.abs(r.cents!) : -Math.abs(r.cents!));
