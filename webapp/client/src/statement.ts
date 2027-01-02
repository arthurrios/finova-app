// Reads the lines of a bank's PDF: which are transactions, which day they belong to, and the totals the bank printed.
// The same rules as the phones (domain/importer/pdf on Android). No bank has its own code.
import type { Entry } from './bank-plan';
import { monthNamed } from './bank-file';
import { fold as plain } from './categories';

/** A word and where it is on the page, from the top left. */
export interface Word { t: string; x: number; y: number; w: number; h: number }
export interface Page { height: number; words: Word[] }
export interface TextLine { page: number; y: number; h: number; words: Word[]; text: string }
export interface Info { /** The bill of a card, not a bank account. */ bill: boolean; last4?: string; start?: string; end?: string; due?: string; opening?: number; closing?: number; totalIn?: number; totalOut?: number; total?: number; before?: number; interest?: number }
/** What the rows add up to, beside what the bank printed. */
export interface Check { what: 'balance' | 'out' | 'in' | 'total'; rows: number; printed: number }
export interface Statement { info: Info; entries: Entry[]; check?: Check; cards: string[] }

const fold = (t: string) => plain(t).replace(/\s+/g, ' '), sum = (l: number[]) => l.reduce((a, b) => a + b, 0), mid = (l: number[]) => [...l].sort((a, b) => a - b)[l.length >> 1] ?? 0;
const line = (page: number, words: Word[]): TextLine => ({ page, y: Math.min(...words.map((w) => w.y)), h: mid(words.map((w) => w.h)), words, text: words.map((w) => w.t).join(' ') });
export function linesOf(pages: Page[]): TextLine[] {
  const all = pages.map((p, page) => {
    const near = Math.max(2, 0.4 * mid(p.words.map((w) => w.h))), c = (w: Word) => w.y + w.h / 2, rows: Word[][] = [];
    for (const w of [...p.words].sort((a, b) => c(a) - c(b))) { const last = rows[rows.length - 1]; if (last && Math.abs(c(w) - sum(last.map(c)) / last.length) <= near) last.push(w); else rows.push([w]); }
    return rows.map((r) => line(page, r.sort((a, b) => a.x - b.x)));
  });
  // What is at the edge of most pages is a header or a footer.
  const key = (l: TextLine) => l.text.toLowerCase().replace(/\d/g, '#').replace(/\s+/g, ' ').trim(), edge = (l: TextLine) => l.y < pages[l.page].height * 0.12 || l.y > pages[l.page].height * 0.88, on = new Map<string, Set<number>>();
  for (const l of all.flat()) if (edge(l)) on.set(key(l), (on.get(key(l)) ?? new Set()).add(l.page));
  return all.flat().filter((l) => !/^(\d+\s+de\s+\d+|p[aá]gina\s+\d+(\s+de\s+\d+)?)$/i.test(l.text.trim()) && !(edge(l) && (on.get(key(l))?.size ?? 0) >= 2 && on.get(key(l))!.size * 2 >= pages.length));
}

// ---- Days and amounts in a line ----
interface Day { d: number; m: number; y?: number }
const iso = (y: number, m: number, d: number) => { const t = new Date(Date.UTC(y, m - 1, d)); return t.getUTCMonth() === m - 1 && t.getUTCDate() === d ? t.toISOString().slice(0, 10) : undefined; };
const FULL = ['janeiro', 'fevereiro', 'marco', 'abril', 'maio', 'junho', 'julho', 'agosto', 'setembro', 'outubro', 'novembro', 'dezembro'];
const monthOf = (w: string) => { const t = fold(w).replace(/[^a-z]/g, ''), m = t.length >= 3 ? monthNamed(t) : 0; return m && (t.length === 3 || FULL[m - 1].startsWith(t)) ? m : 0; };
/** The day a line starts with, and how many words it takes. */
function lead(words: Word[]): [Day, number] | undefined {
  const [a, b, c] = words.map((w) => w.t), s = /^(\d{1,2})\/(\d{1,2})(?:\/(\d{4}|\d{2}))?$/.exec(a ?? ''), ok = (d: number, m: number) => d >= 1 && d <= 31 && m >= 1 && m <= 12;
  if (s && ok(+s[1], +s[2])) return [{ d: +s[1], m: +s[2], y: s[3] ? (s[3].length === 2 ? 2000 : 0) + +s[3] : undefined }, 1];
  const m = monthOf(b ?? '');
  if (!/^\d{1,2}$/.test(a ?? '') || !ok(+a, m)) return undefined;
  return /^\d{4}$/.test(c ?? '') ? [{ d: +a, m, y: +c }, 3] : [{ d: +a, m }, 2];
}
function days(t: string): string[] {
  const out = new Map<number, string>();
  for (const r of [/(\d{1,2}) de ([a-z]+) de (\d{4})/g, /(\d{1,2})\/(\d{1,2})\/(\d{4})/g, /(\d{1,2}) ([a-z]{3,9})\.? (\d{4})/g]) for (const m of t.matchAll(r)) { const mm = Number(m[2]) || monthOf(m[2]), day = mm ? iso(+m[3], mm, +m[1]) : undefined; if (day && !out.has(m.index)) out.set(m.index, day); }
  return [...out].sort((a, b) => a[0] - b[0]).map(([, d]) => d);
}
interface Amount { cents: number; sign?: 1 | -1; from: number }
const CORE = /^[-−+]?(?:R\$)?[-−+]?\(?(?:\d{1,3}(?:\.\d{3})+|\d+),\d{2}\)?[-−]?$/;
function amountAt(w: Word[], end: number): Amount | undefined {
  let i = end - 1, mark = '';
  const near = (a: number, b: number, most: number, times: number) => w[b].x - (w[a].x + w[a].w) <= Math.max(most, times * Math.max(w[a].h, w[b].h));
  if (i >= 1 && ['D', 'C', '(+)', '(-)'].includes(w[i].t) && CORE.test(w[i - 1].t) && near(i - 1, i, 48, 4)) mark = w[i--].t;
  if (i < 0 || !CORE.test(w[i].t)) return undefined;
  let from = i;
  if (from && w[from - 1].t === 'R$' && near(from - 1, from, 6, 1)) from--;
  if (from && /^[-−+](R\$)?$/.test(w[from - 1].t) && near(from - 1, from, 6, 1)) from--;
  const t = w.slice(from, i + 1).map((x) => x.t).join(''), n = Number(w[i].t.replace(/\D/g, '')), sign = /[-−(]/.test(t) || mark === 'D' || mark === '(-)' ? -1 : t.includes('+') || mark === 'C' || mark === '(+)' ? 1 : undefined;
  return { cents: sign === -1 ? -n : n, sign, from };
}
/** One or two at the end: the amount, then the balance. */
const amounts = (w: Word[]): Amount[] => { const last = amountAt(w, w.length), first = last && amountAt(w, last.from); return !last ? [] : first ? [first, last] : [last]; };

// ---- What the document says about itself ----
const TOTALS = ['total desta fatura', 'total da fatura', 'total da sua fatura'], starts = (t: string, l: string[]) => l.some((x) => t.startsWith(x));
export function infoOf(lines: TextLine[], first: TextLine[] = lines.filter((l) => !l.page)): Info {
  const text = lines.map((l) => fold(l.text)), all = text.join('\n'), dated = lines.findIndex((l, i) => lead(l.words) && !(days(text[i]).length >= 2 && /\s(a|ate)\s/.test(text[i]))), head = dated < 0 ? lines.length : dated;
  const bill = (all.includes('fatura') && all.includes('vencimento')) || text.some((t) => starts(t, TOTALS)) || text.slice(0, head).some((t) => /fatura d[oe] (seu )?cartao/.test(t));
  const account = /conta[:\s]+([\d.-]{4,})/.exec(all)?.[1].replace(/\D/g, ''), card = /(?:•|\*){2,}\s*(\d{4})/.exec(all)?.[1] ?? (bill ? /\bfinal\s+(\d{4})\b/.exec(all)?.[1] : undefined), out: Info = { bill };
  out.last4 = (bill && card) || (account && account.length >= 4 ? account.slice(-4) : undefined);
  for (const t of text) { const d = days(t); if (!out.start && d.length >= 2 && /\s(a|ate)\s/.test(t)) [out.start, out.end] = d; if (!out.due && t.includes('vencimento') && d.length) out.due = d[0]; }
  if (!out.start) for (const t of [...text.slice(0, head), ...first.slice(0, Math.max(0, first.findIndex((l) => lead(l.words)))).map((l) => fold(l.text))]) {
    const a = /\b(\d{1,2}) a (\d{1,2})\/(\d{1,2})\/(\d{4})\b/.exec(t), b = /^(?:mes|mes de referencia)\s*:\s*([a-z]+)\s*\/\s*(\d{4})\b/.exec(t), m = b ? monthOf(b[1]) : 0;
    if (a) [out.start, out.end] = [iso(+a[4], +a[3], +a[1]), iso(+a[4], +a[3], +a[2])]; else if (m) [out.start, out.end] = [iso(+b![2], m, 1), new Date(Date.UTC(+b![2], m, 0)).toISOString().slice(0, 10)];
    if (out.start && out.end) break;
  }
  for (let i = 0; i < head; i++) {
    const a = amounts(lines[i].words), t = text[i];
    if (a.length !== 1) continue;
    const c = a[0].cents;
    if (/^saldo (inicial|anterior)/.test(t)) out.opening ??= c; else if (t.startsWith('saldo final')) out.closing ??= c; else if (t.startsWith('total de entradas')) out.totalIn ??= Math.abs(c); else if (t.startsWith('total de saidas')) out.totalOut ??= Math.abs(c);
    else if (t.startsWith('total a pagar')) out.total ??= Math.abs(c); else if (t.startsWith('fatura anterior')) out.before ??= c; else if (t.startsWith('rendimento')) out.interest ??= c;
  }
  if (bill && out.total === undefined) for (let i = 0; i < lines.length && out.total === undefined; i++) { const a = starts(text[i], TOTALS) ? amounts(lines[i].words) : []; if (a.length === 1) out.total = Math.abs(a[0].cents); }
  return out;
}

// ---- Rows ----
interface Table { day: number; text: number }
const tableIn = (l: TextLine): Table | undefined => {
  const t = l.words.map((w) => fold(w.t)), d = t.findIndex((w) => w === 'data' || w === 'dia'), x = t.findIndex((w) => /^(historico|descricao|lancamento)/.test(w));
  return t.length <= 14 && t.includes('valor') && d >= 0 && d < x && !amounts(l.words).length ? { day: l.words[d].x, text: l.words[x].x } : undefined;
};
/** The names of the columns, in this line or in this one and the next. */
function tableAt(lines: TextLine[], i: number): [Table, number] | undefined {
  const a = lines[i], one = tableIn(a), b = lines[i + 1];
  if (one) return [one, 1];
  if (!b || b.page !== a.page || b.y - (a.y + a.h) > Math.max(a.h, b.h) || amounts(a.words).length) return undefined;
  const two = tableIn(line(a.page, [...a.words, ...b.words].sort((x, y) => x.x - y.x)));
  return two && [two, 2];
}
interface Row { date: string; text: string; raw: string; cents: number; balance?: number; last4?: string }
const SKIP = ['saldo', 'total', 'subtotal', 'continua', 'pagamento minimo', 'limite'], SLACK = 8, MASK = /^[•*]{2,}(\d{4})?$/;
export function rowsOf(lines: TextLine[], info: Info, today: string): { rows: Row[]; unread: string[]; sections: { last4: string; total?: number }[] } {
  const rows: Row[] = [], unread: string[] = [], sections: { last4: string; total?: number }[] = [], first = lines.findIndex((_, i) => tableAt(lines, i));
  let day: Day | undefined, way: 1 | -1 | undefined, begun = false, last: { row: Row; page: number; x: number; bottom: number; h: number; mid: number } | undefined, card: string | undefined, table: Table | undefined, held: { text: string; raw: string } | undefined, past = first < 0 ? -1 : first - 1;
  for (const [i, l] of lines.entries()) {
    if (i <= past) continue;
    const top = tableAt(lines, i);
    if (top) { table = top[0]; past = i + top[1] - 1; last = undefined; continue; }
    const before = held;
    held = undefined;
    let words = l.words, dated = lead(words);
    if (table && dated && Math.abs(words[0].x - table.day) > 3 * SLACK && words[0].x > table.text - SLACK) dated = undefined;
    if (info.bill && !dated) {
      // A bill can have a part for each card, with its own total.
      const t = fold(l.text), a = amounts(words), no = /(?:\bfinal|(?:•|\*){2,})\s*(\d{4})\b/.exec(t)?.[1], of = a.length === 1 && starts(t, ['subtotal', 'total do cartao', 'total cartao', 'total final', 'total parcial']) ? sections.find((s) => s.last4 === (no ?? card)) : undefined;
      if (of) { of.total = Math.abs(a[0].cents); last = undefined; continue; }
      if (!a.length && no && (begun || /final|virtual|adicional|cartao/.test(t))) { if (!sections.some((s) => s.last4 === no)) sections.push({ last4: no }); card = no; last = undefined; continue; }
    }
    if (dated) { day = dated[0]; begun = true; words = words.slice(dated[1]); }
    if (!begun) continue;
    const text = fold(words.map((w) => w.t).join(' ')), inText = table ? words.filter((w) => w.x >= table!.text - SLACK) : words;
    if (table && starts(fold(inText.map((w) => w.t).join('')), SKIP.map((s) => s.replace(' ', '')))) { last = undefined; continue; }
    if (starts(text, ['total de entradas', 'entradas', 'creditos'])) { way = 1; last = undefined; continue; }
    if (starts(text, ['total de saidas', 'saidas', 'debitos'])) { way = -1; last = undefined; continue; }
    if (starts(text, SKIP)) { last = undefined; continue; }
    const a = amounts(words), money = a[0];
    if (!money) {
      // A line with no amount belongs to the row above, or in a table to the one below when that is nearer.
      const next = lines[i + 1], m = l.y + l.h / 2, x = l.words[0].x;
      if (table && !dated && words.length && Math.abs(x - table.text) <= SLACK && next?.page === l.page && Math.abs(next.words[0].x - table.day) <= 3 * SLACK && lead(next.words) && amounts(next.words).length && next.y + next.h / 2 - m < (last?.page === l.page ? m - last.mid : Infinity)) {
        held = { text: [before?.text, l.text].filter(Boolean).join(' '), raw: [before?.raw, l.text].filter(Boolean).join(' ') };
      } else if (!dated && last?.page === l.page && words.length && l.y - last.bottom <= 2.2 * Math.max(last.h, l.h, 1) && Math.abs(x - last.x) <= 4) { last.row.text += ` ${l.text}`; last.row.raw += ` ${l.text}`; last.bottom = l.y + l.h; }
      continue;
    }
    if (table && !dated && (words[0]?.x ?? 0) < table.text - SLACK) { last = undefined; continue; }
    const date = day && (dated || !info.bill) ? dayOf(day, info, today) : undefined;
    let named = words.slice(0, money.from).filter((w) => !table || w.x >= table.text - SLACK), own = card;
    const mask = MASK.exec(named[0]?.t ?? '');
    if (mask) { named = named.slice(1); if (mask[1]) own = mask[1]; else if (/^\d{4}$/.test(named[0]?.t ?? '')) { own = named[0].t; named = named.slice(1); } }
    const title = [before?.text, ...named.map((w) => w.t)].filter(Boolean).join(' ').trim();
    if (!date || !title) { unread.push(l.text); last = undefined; continue; }
    const size = Math.abs(money.cents), cents = info.bill ? (money.sign === -1 || /estorno|credito|pagamento recebido/.test(fold(title)) ? size : -size) : (money.sign ?? way) ? (money.sign ?? way)! * size : money.cents;
    const row: Row = { date, text: title, raw: [before?.raw, l.text].filter(Boolean).join(' '), cents, balance: a[1]?.cents, last4: info.bill ? own : undefined };
    rows.push(row);
    last = { row, page: l.page, x: named[0]?.x ?? table?.text ?? l.words[0].x, bottom: l.y + l.h, h: l.h, mid: l.y + l.h / 2 };
  }
  return { rows, unread, sections };
}
/** A day without a year is in the year before the end of the statement. */
function dayOf(d: Day, info: Info, today: string) { const end = info.end ?? info.due ?? today; return iso(d.y ?? Number(end.slice(0, 4)) - Number(d.m > Number(end.slice(5, 7))), d.m, d.d); }
/** Rows whose printed balance does not follow from the one before, whichever way the file runs. */
export function breaks(rows: { cents: number; balance?: number }[], opening?: number): number[] {
  const run = (order: number[], from?: number) => { let now = from; return order.filter((i) => { const r = rows[i], was = now === undefined ? undefined : now + r.cents; if (r.balance === undefined) { now = was; return false; } now = r.balance; return was !== undefined && was !== r.balance; }); };
  const on = rows.map((_, i) => i), a = run(on, opening), b = run([...on].reverse()), best = a.length <= b.length ? a : b, n = rows.filter((r) => r.balance !== undefined).length;
  return best.length * 2 > n ? [] : best;
}
const isPaid = (t: string) => /pagamento recebido|pagamento (de )?fatura|pagto fatura/.test(fold(t)) || /^pagamento em \d/.test(fold(t));
export function readStatement(pages: Page[], today: string): Statement {
  const lines = linesOf(pages), info = infoOf(lines), { rows, unread, sections } = rowsOf(lines, info, today), listed = [...rows];
  // Interest that is only in the summary is money too.
  if (!info.bill && (info.interest ?? 0) > 0 && rows.length && !rows.some((r) => r.cents === info.interest && fold(r.text).includes('rendimento'))) rows.push({ date: info.end ?? rows.map((r) => r.date).sort().at(-1)!, text: 'Rendimento', raw: 'Rendimento', cents: info.interest! });
  const into = (l: Row[]) => sum(l.filter((r) => r.cents > 0).map((r) => r.cents)), out = (l: Row[]) => -sum(l.filter((r) => r.cents < 0).map((r) => r.cents)), checks: Check[] = [];
  if (info.bill) { if (info.total !== undefined) checks.push({ what: 'total', rows: info.before !== undefined ? info.before + out(rows) - into(rows) : out(rows) - into(rows.filter((r) => !isPaid(r.text))), printed: info.total }); }
  else {
    if (info.opening !== undefined && info.closing !== undefined) checks.push({ what: 'balance', rows: info.opening + into(rows) - out(rows), printed: info.closing });
    if (info.totalOut !== undefined) checks.push({ what: 'out', rows: out(listed), printed: info.totalOut });
    if (info.totalIn !== undefined) checks.push({ what: 'in', rows: into(listed), printed: info.totalIn });
  }
  const odd = new Set(breaks(rows, info.opening));
  return {
    info, check: checks.find((c) => c.rows !== c.printed) ?? checks[0], cards: [...new Set([...(info.last4 ? [info.last4] : []), ...sections.map((s) => s.last4)])],
    entries: [...rows.map((r, i): Entry => ({ line: i + 1, raw: r.raw, text: r.text, date: r.date, cents: r.cents, off: odd.has(i) || undefined, last4: r.last4 })), ...unread.map((raw, i): Entry => ({ line: rows.length + i + 1, raw, text: raw, bad: ['date', ''] }))],
  };
}
