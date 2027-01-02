// Reads a file from a bank into a table, and works out which column is what. The same rules as the phones
// (domain/importer on Android). Only plain functions: nothing here leaves the browser.
import { fold } from './categories';

export interface Line { line: number; cells: string[]; /** Cells of a spreadsheet that hold a number, not text. */ numbers?: Set<number> }
export type Problem = 'read' | 'empty' | 'big' | 'rows' | 'quote' | 'format' | 'locked' | 'table' | 'pdf' | 'password' | 'wrong-password';
export class BankFileError extends Error { constructor(readonly why: Problem, readonly detail: string | number = '') { super(why); } }
export const MAX_BYTES = 10 * 1024 * 1024, MAX_LINES = 50_000;

// ---- What kind of file ----
export type Kind = 'zip' | 'ole' | 'pdf' | 'rtf' | 'binary' | 'text';
const starts = (d: Uint8Array, ...b: number[]) => d.length >= b.length && b.every((x, i) => d[i] === x);
export function kindOf(d: Uint8Array): Kind {
  if (starts(d, 0x50, 0x4b)) return 'zip';
  if (starts(d, 0xd0, 0xcf, 0x11, 0xe0)) return 'ole';
  if (String.fromCharCode(...d.subarray(0, 1024)).includes('%PDF')) return 'pdf';
  if (starts(d, 0x7b, 0x5c, 0x72, 0x74, 0x66)) return 'rtf';
  if (starts(d, 0xff, 0xfe) || starts(d, 0xfe, 0xff)) return 'text';
  const some = d.subarray(0, 4096), odd = some.reduce((n, b) => n + Number(b < 9 || (b > 13 && b < 32) || b === 127), 0);
  return some.length && odd / some.length > 0.02 ? 'binary' : 'text';
}
/** Bytes as text: UTF-8 when it is, else what Brazilian banks still use. `damaged`: some letters could not be read. */
export function textOf(d: Uint8Array): { text: string; damaged: boolean } {
  const as = (name: string, strict = false) => new TextDecoder(name, { fatal: strict }).decode(d).replace(/^\uFEFF/, '');
  if (starts(d, 0xff, 0xfe)) return { text: as('utf-16le'), damaged: false };
  if (starts(d, 0xfe, 0xff)) return { text: as('utf-16be'), damaged: false };
  try { return { text: as('utf-8', true), damaged: false }; } catch { /* not clean UTF-8 */ }
  const loose = as('utf-8'), bad = loose.split('\uFFFD').length - 1, good = (loose.match(/[\u0080-\uFFFC]/g) ?? []).length, old = as('windows-1252');
  return bad / (bad + good) <= 0.01 || /[ÃÂ][\u0080-\u00BF]/.test(old) ? { text: loose, damaged: true } : { text: old, damaged: false };
}

// ---- Text with separators ----
export function split(text: string, by: string, max = MAX_LINES): Line[] {
  const rows: Line[] = [];
  let cells: string[] = [], field = '', spaces = '', line = 1, from = 1, quoted = false;
  const endField = () => { cells.push(field); field = ''; spaces = ''; };
  const endRow = () => {
    endField();
    if (cells.length > 1 || cells[0]) { if (rows.length >= max) throw new BankFileError('rows', max); rows.push({ line: from, cells }); }
    cells = []; from = line;
  };
  for (let i = 0; i < text.length; i++) {
    const c = text[i];
    if (quoted) {
      if (c === '"') { if (text[i + 1] === '"') { field += '"'; i++; } else quoted = false; }
      else if (c === '\n' || c === '\r') { if (c === '\r' && text[i + 1] === '\n') i++; line++; field += '\n'; }
      else field += c;
    } else if (c === '"' && !field) { spaces = ''; quoted = true; }
    else if (c === by) endField();
    else if (c === '\n' || c === '\r') { if (c === '\r' && text[i + 1] === '\n') i++; line++; endRow(); }
    else if (c === ' ' || c === '\t') { if (field) spaces += c; }
    else { field += spaces + c; spaces = ''; }
  }
  if (quoted) throw new BankFileError('quote', from);
  if (field || spaces || cells.length) endRow();
  return rows;
}
/** The number of cells most rows have, and how many of the rows have it. */
export function usual(rows: Line[]): [number, number] {
  const n = new Map<number, number>();
  for (const r of rows) n.set(r.cells.length, (n.get(r.cells.length) ?? 0) + 1);
  const best = [...n].sort((a, b) => b[1] - a[1] || b[0] - a[0])[0];
  return best ? [best[0], best[1] / rows.length] : [0, 0];
}
const MARKS = [';', ',', '\t', '|'], count = (t: string, r: RegExp) => (t.match(r) ?? []).length;
function separatorOf(text: string): string {
  const some = text.split('\n').slice(0, 200).join('\n');
  let best = '', score = 0;
  for (const m of MARKS) {
    let rows: Line[] = [];
    try { rows = split(some, m, 500); } catch { continue; }
    const [width, part] = usual(rows), s = width < 2 ? 0 : part * Math.log2(width);
    if (s > score) { best = m; score = s; }
  }
  // "1.234,56" in a file split by commas: the commas are cents.
  return !best || (best === ',' && count(some, /\d,\d{2}(?!\d)/g) > count(some, /\d\.\d{2}(?!\d)/g)) ? ';' : best;
}
export function tableOf(text: string): Line[] {
  if (!text.trim()) throw new BankFileError('empty');
  const said = /^sep=(.)\s*$/i.exec(text.split('\n')[0].trim()), body = said ? text.slice(text.indexOf('\n') + 1) : text, by = said?.[1] ?? separatorOf(text);
  const rows = split(body, by);
  if (!rows.length) throw new BankFileError('empty');
  if (usual(rows)[0] >= 2) return rows;
  for (const m of MARKS) if (m !== by) try { const r = split(body, m); if (usual(r)[0] >= 2) return r; } catch { /* not this one */ }
  return rows;
}

// ---- Amounts ----
/** The mark before the cents. The other one groups thousands. */
export type Decimal = ',' | '.';
const LIMIT = 100_000_000_00;
/** Cents, or undefined when it is not an amount. `rounded`: it had more than two decimals. */
export function amountOf(raw: string, mark: Decimal): { cents: number; rounded: boolean } | undefined {
  let t = raw.trim(), minus = false;
  if (/^\(.*\)$/.test(t)) { minus = true; t = t.slice(1, -1); }
  const dc = /\d\s*([DC])$/i.exec(t);
  if (dc) { minus = dc[1].toUpperCase() === 'D'; t = t.slice(0, -1).trim(); }
  if (/^[-−]/.test(t)) { minus = true; t = t.slice(1); } else if (/[-−]$/.test(t)) { minus = true; t = t.slice(0, -1); }
  t = t.replace(/^\+/, '').replace(/[R$€£\s−]/g, '').replaceAll(mark === ',' ? '.' : ',', '').replace(mark, '.');
  // "R$ -10,00": the minus is after the sign of the currency.
  if (/^-/.test(t)) { minus = true; t = t.slice(1); }
  if (!/^(\d+\.?\d*|\.\d+)(e[+-]?\d+)?$/i.test(t)) return undefined;
  const exact = Number(`${Number(t)}e2`), v = Number.isFinite(exact) ? exact : Number(t) * 100, cents = Math.round(v + 1e-7);
  if (!(cents <= LIMIT)) return undefined;
  return { cents: minus && cents ? -cents : cents, rounded: Math.abs(cents - v) > 1e-6 };
}
/** Which mark is the decimal one, and whether an amount in the file proves it. */
export function decimalOf(values: string[], guess: Decimal = ','): [Decimal, boolean] {
  for (const v of values) { if (/^[^\d]*-?\d{1,3}(\.\d{3})+,\d{1,2}[^\d]*$/.test(v)) return [',', true]; if (/^[^\d]*-?\d{1,3}(,\d{3})+\.\d{1,2}[^\d]*$/.test(v)) return ['.', true]; }
  const all = values.join('\n'), n = (r: RegExp) => count(all, r), c2 = n(/,\d{2}(?!\d)/g), c3 = n(/,\d{3}(?!\d)/g), d2 = n(/\.\d{2}(?!\d)/g), d3 = n(/\.\d{3}(?!\d)/g);
  if (c2 && c2 >= d2) return [',', !c3 || d3 > 0];
  if (d2) return ['.', !d3 || c3 > 0];
  return [guess, false];
}

// ---- Dates ----
export type DateForm = 'dmy' | 'mdy' | 'ymd' | 'text';
const MONTHS = [['jan'], ['fev', 'feb'], ['mar'], ['abr', 'apr'], ['mai', 'may'], ['jun'], ['jul'], ['ago', 'aug'], ['set', 'sep'], ['out', 'oct'], ['nov'], ['dez', 'dec']];
export const monthNamed = (w: string) => MONTHS.findIndex((m) => m.includes(fold(w).slice(0, 3))) + 1;
/** A day at the start of a text, and what is left after it. */
export function leadingDate(raw: string, form: DateForm): { date: string; rest: string } | undefined {
  const t = raw.trim();
  let y = 0, m = 0, d = 0, x: RegExpExecArray | null;
  if (form === 'ymd') { if (!(x = /^(\d{4})([-/.])(\d{1,2})\2(\d{1,2})(?!\d)/.exec(t))) return undefined; [y, m, d] = [+x[1], +x[3], +x[4]]; }
  else if (form === 'text') { if (!(x = /^(\d{1,2})(?: de | |-|\/)(\p{L}{3,10})\.?(?: de | |-|\/)(\d{4})(?!\d)/iu.exec(t))) return undefined; [y, m, d] = [+x[3], monthNamed(x[2]), +x[1]]; }
  else { if (!(x = /^(\d{1,2})([-/.])(\d{1,2})\2(\d{4}|\d{2})(?!\d)/.exec(t))) return undefined; y = +x[4] < 100 ? 2000 + +x[4] : +x[4]; [d, m] = form === 'dmy' ? [+x[1], +x[3]] : [+x[3], +x[1]]; }
  const day = new Date(Date.UTC(y, m - 1, d));
  if (y < 1980 || y > new Date().getFullYear() + 5 || day.getUTCMonth() !== m - 1 || day.getUTCDate() !== d) return undefined;
  // A time after the day belongs to it.
  const rest = t.slice(x[0].length).replace(/^(?:T|\s+)\d{1,2}:\d{2}(?::\d{2}(?:[.,]\d+)?)?(?:Z|[+-]\d{2}:?\d{2})?(?=\s|$)/i, '');
  return rest && !/^\s/.test(rest) ? undefined : { date: day.toISOString().slice(0, 10), rest: rest.trim() };
}
export const dateOf = (raw: string, form: DateForm) => { const x = leadingDate(raw, form); return x && !x.rest ? x.date : undefined; };
const FORMS: DateForm[] = ['dmy', 'ymd', 'mdy', 'text'];
const hits = (values: string[], fused: boolean) => { const v = values.filter((x) => x.trim()).slice(0, 200); return v.length ? Math.max(...FORMS.map((f) => v.filter((x) => (fused ? leadingDate(x, f) : dateOf(x, f))).length)) / v.length : 0; };
/** How sure: 1 nothing else fits, 0.8 the days run in order, 0.4 day and month could be swapped, 0 they contradict. */
export function formOf(values: string[]): [DateForm, number] {
  // A row that is not a day at all says nothing about the others.
  const v = values.filter((x) => FORMS.some((f) => leadingDate(x, f))), fits = FORMS.filter((f) => v.every((x) => leadingDate(x, f)));
  if (!v.length || !fits.length) return ['dmy', 0];
  if (!(fits.includes('dmy') && fits.includes('mdy'))) return [fits[0], 1];
  const order = (f: DateForm) => {
    const d = v.map((x) => Date.parse(leadingDate(x, f)!.date)), up = d.slice(1).filter((x, i) => x >= d[i]).length, down = d.slice(1).filter((x, i) => x <= d[i]).length;
    return (Math.max(up, down) / (d.length - 1)) * 0.6 + Math.max(0, 1 - (Math.max(...d) - Math.min(...d)) / 86_400_000 / 400) * 0.4;
  };
  if (v.length < 8) return ['dmy', 0.4];
  const a = order('dmy'), b = order('mdy');
  return a > b + 0.15 ? ['dmy', 0.8] : b > a + 0.15 ? ['mdy', 0.8] : ['dmy', 0.4];
}

// ---- Columns ----
export type Role = 'date' | 'title' | 'amount' | 'debit' | 'credit' | 'balance' | 'category' | 'id' | 'flag' | '';
/** minus: below zero is money out. plus: above zero is, as on a card bill. columns: one for each way. flag: a D or C says it. */
export type Way = 'minus' | 'plus' | 'columns' | 'flag';
export interface Shape { roles: Role[]; header: boolean; skip: number; form: DateForm; mark: Decimal; way: Way; /** The day and the description are in one column. */ fused: boolean }
export interface Sure { date: number; mark: number; way: number; title: number }
export interface Table { rows: Line[]; width: number; names: string[]; shape: Shape; sure: Sure; damaged?: boolean }
const NAMES: [Role, string[]][] = [
  ['date', ['data', 'data lancamento', 'data movimento', 'data da compra', 'dt', 'dt lancamento', 'date', 'posted', 'posted date', 'transaction date', 'booking date']],
  ['title', ['descricao', 'historico', 'lancamento', 'detalhes', 'estabelecimento', 'titulo', 'title', 'description', 'memo', 'details', 'payee', 'merchant', 'narrative']],
  ['amount', ['valor', 'valor r$', 'valor (r$)', 'montante', 'quantia', 'amount', 'value', 'transaction amount']],
  ['debit', ['debito', 'saida', 'saidas', 'pagamento', 'debit', 'withdrawal', 'money out', 'paid out']],
  ['credit', ['credito', 'entrada', 'entradas', 'recebimento', 'credit', 'deposit', 'money in', 'paid in']],
  ['balance', ['saldo', 'saldo atual', 'balance', 'running balance']],
  ['category', ['categoria', 'category', 'tipo de transacao']],
  ['id', ['documento', 'doc', 'num doc', 'numero do documento', 'identificador', 'id', 'reference', 'transaction id']],
  ['flag', ['d/c', 'dc', 'tipo', 'natureza', 'debito/credito']],
];
const says = (name: string, role: Role) => !!name && NAMES.find(([r]) => r === role)![1].some((k) => fold(name).includes(k));
const DEBIT = ['d', '-', 'debito', 'debit', 'deb', 'db'], FLAGS = [...DEBIT, 'c', '+', 'credito', 'credit', 'cred', 'cr'];
export const isDebit = (v: string) => DEBIT.includes(fold(v));
const blank = (r: Line) => r.cells.every((c) => !c.trim());
const isHeader = (r: Line) => {
  const f = r.cells.filter((c) => c.trim());
  if (f.length < 2 || f.some((c) => hits([c], false) || amountOf(c, ','))) return false;
  const known = f.filter((c) => { const t = fold(c), words = t.split(/[ /().-]/); return NAMES.some(([, l]) => l.some((k) => t === k || words.includes(k) || (k.includes(' ') && t.includes(k)))); }).length;
  return known >= 2 && known * 2 >= f.length;
};
/** The rows under the names of the columns. */
export const body = (rows: Line[], s: Pick<Shape, 'skip' | 'header'>) => rows.slice(s.skip).filter((r) => !blank(r)).slice(s.header ? 1 : 0);

export function understand(rows: Line[], first: Decimal = ','): Table {
  const width = usual(rows.filter((r) => !blank(r)))[0], fail = new BankFileError('table');
  if (width < 2) throw fail;
  const named = rows.slice(0, 15).findIndex((r) => r.cells.length === width && isHeader(r));
  const skip = named >= 0 ? named : rows.findIndex((r) => r.cells.length === width && r.cells.filter((c) => c.trim()).length * 2 >= width);
  if (skip < 0) throw fail;
  const top = rows[skip].cells, header = named >= 0 || (rows.length - skip > 1 && top.every((c) => c.trim() && !hits([c], false) && !amountOf(c, ',')) && new Set(top.map(fold)).size === top.length);
  const data = body(rows, { skip, header }).filter((r) => r.cells.length === width);
  if (!data.length) throw fail;
  const names = top.map((c) => (header ? c : ''));
  const cols = names.map((name, i) => {
    const values = data.map((r) => r.cells[i]), full = values.filter((v) => v.trim()), n = Math.max(full.length, 1), got = full.map((v) => amountOf(v, first)).filter((x) => !!x), flags = new Set(full.map(fold));
    return {
      i, name, values, full, day: hits(full, false), number: full.length ? got.length / n : 0, minus: got.some((x) => x.cents < 0), letters: full.filter((v) => /\p{L}/u.test(v)).length / n,
      words: full.reduce((s, v) => s + v.trim().split(/\s+/).length, 0) / n, kinds: new Set(full).size / n, flag: full.length > 0 && flags.size <= 3 && [...flags].every((f) => FLAGS.includes(f)),
    };
  });
  type Col = (typeof cols)[number];
  const best = (list: Col[], score: (c: Col) => number) => [...list].sort((a, b) => score(b) - score(a) || a.i - b.i)[0] as Col | undefined;
  const roles: Role[] = cols.map(() => '');
  const clean = best(cols.filter((c) => c.day >= (says(c.name, 'date') ? 0.6 : 0.9)), (c) => c.day + (says(c.name, 'date') ? 0.5 : 0)), fused = clean ? undefined : best(cols.filter((c) => hits(c.full, true) >= 0.9), (c) => hits(c.full, true)), day = clean ?? fused;
  if (day) roles[day.i] = 'date';
  const [form, dateSure] = day ? formOf(day.full) : (['dmy', 0] as const);

  const roleOf = (c: Col): Role => {
    if (c.flag) return 'flag';
    let role: Role = '', long = 0;
    for (const [r, l] of NAMES) for (const k of l) if (fold(c.name).includes(k) && k.length > long) { role = r; long = k.length; }
    return role;
  };
  const numeric = cols.filter((c) => c !== day && c.number >= 0.8), flag = cols.find((c) => c.flag), value = (c: Col, r: number) => amountOf(c.values[r], first)?.cents ?? 0;
  let way: Way = 'minus', waySure = 0;
  const pair = (() => {
    const l = numeric.filter((c) => !['balance', 'amount'].includes(roleOf(c)));
    for (const a of l) for (const b of l) if (a.i < b.i && data.length >= 4 && data.filter((_, r) => !!value(a, r) !== !!value(b, r)).length / data.length >= 0.9) return [a, b] as const;
  })();
  // The balance moves by exactly this column: it proves which way the money goes.
  const proof = (() => {
    if (data.length < 3) return;
    for (const b of numeric) for (const a of numeric) {
      if (a === b) continue;
      let same = 0, against = 0, seen = 0;
      for (let r = 1; r < data.length; r++) {
        const was = amountOf(b.values[r - 1], first), is = amountOf(b.values[r], first), x = amountOf(a.values[r], first);
        if (!was || !is || !x) continue;
        seen++;
        if (is.cents - was.cents === x.cents) same++; else if (is.cents - was.cents === -x.cents) against++;
      }
      if (seen >= 2 && Math.max(same, against) / seen >= 0.8) return [a, b, same > against] as const;
    }
  })();
  if (pair) {
    const [a, b] = pair, flipped = says(a.name, 'credit') || says(b.name, 'debit'), straight = says(a.name, 'debit') || says(b.name, 'credit'), swap = flipped && !straight;
    roles[a.i] = swap ? 'credit' : 'debit'; roles[b.i] = swap ? 'debit' : 'credit'; way = 'columns'; waySure = flipped !== straight ? 1 : 0.4;
  } else if (proof) {
    roles[proof[0].i] = 'amount'; roles[proof[1].i] = 'balance'; way = proof[2] ? 'minus' : 'plus'; waySure = 1;
  } else {
    const money = best(numeric.filter((c) => !says(c.name, 'balance')), (c) => c.number + (says(c.name, 'amount') ? 1 : 0) + (c.minus ? 0.3 : 0));
    if (money) roles[money.i] = 'amount';
    if (money && flag) { roles[flag.i] = 'flag'; way = 'flag'; waySure = 1; } else if (money) waySure = 0.4;
  }
  const money = cols.filter((c) => ['amount', 'debit', 'credit'].includes(roles[c.i])), [mark, proven] = decimalOf(money.flatMap((c) => c.full), first);
  if (!fused) { const t = best(cols.filter((c) => !roles[c.i] && c.letters >= 0.5 && c.full.length * 2 > data.length), (c) => c.letters + Math.min(c.words / 4, 1) + c.kinds + (says(c.name, 'title') ? 1.5 : 0)); if (t) roles[t.i] = 'title'; }
  for (const c of cols) if (!roles[c.i]) { const r = roleOf(c); roles[c.i] = ['balance', 'category', 'id', 'flag'].includes(r) && !roles.includes(r) ? r : ''; }
  return { rows, width, names, shape: { roles, header, skip, form, mark, way, fused: !!fused }, sure: { date: dateSure, mark: money.length ? (proven ? 1 : 0.4) : 0, way: waySure, title: fused || roles.includes('title') ? 1 : 0 } };
}
/** How sure the days of this shape are. */
export const daysOf = (t: Table, s: Shape) => (column(s, 'date') < 0 ? [] : body(t.rows, s).map((r) => r.cells[column(s, 'date')] ?? ''));
export const column = (s: Shape, role: Role) => s.roles.indexOf(role);
/** Enough to read rows: a day and some money, and a way that fits the columns. */
export const ready = (s: Shape) => column(s, 'date') >= 0 && ways(s).includes(s.way);
export const ways = (s: Shape): Way[] => [...(column(s, 'amount') >= 0 ? (['minus', 'plus', ...(column(s, 'flag') >= 0 ? ['flag'] : [])] as Way[]) : []), ...(column(s, 'debit') >= 0 || column(s, 'credit') >= 0 ? (['columns'] as Way[]) : [])];
/** One column gets a role: whoever had it, or can't be together with it, loses it. */
export function assign(s: Shape, role: Role, to: number): Shape {
  const out = role === 'amount' ? ['amount', 'debit', 'credit'] : role === 'debit' || role === 'credit' ? [role, 'amount'] : [role];
  const roles = s.roles.map((r, i) => (i === to ? role : out.includes(r) ? '' : r)), next = { ...s, roles, fused: s.fused && !roles.includes('title') }, can = ways(next);
  return { ...next, way: role === 'flag' && can.includes('flag') ? 'flag' : can.includes(next.way) ? next.way : can[0] ?? next.way };
}

/** Any file a bank gives, but a PDF, as a table. */
export async function readTable(d: Uint8Array): Promise<Table> {
  if (!d.length) throw new BankFileError('empty');
  if (d.length > MAX_BYTES) throw new BankFileError('big', MAX_BYTES / 1024 / 1024);
  const kind = kindOf(d);
  if (kind === 'text') { const { text, damaged } = textOf(d); return { ...understand(tableOf(text)), damaged }; }
  if (kind !== 'zip' && kind !== 'ole') throw new BankFileError(kind === 'pdf' ? 'pdf' : 'format');
  const { sheetRows } = await import('./sheet'), rows = await sheetRows(d, kind), made = understand(rows, '.');
  // Cells with numbers are written with a dot. Amounts typed as text follow the person's own way.
  const money = ['amount', 'debit', 'credit'].map((r) => column(made.shape, r as Role)).filter((i) => i >= 0);
  const typed = rows.flatMap((r) => money.filter((i) => !r.numbers?.has(i)).map((i) => r.cells[i] ?? '')).filter((c) => /\d/.test(c) && amountOf(c, ','));
  const [mark, proven] = typed.length ? decimalOf(typed) : (['.', true] as const);
  if (mark === '.') return { ...made, shape: { ...made.shape, mark }, sure: { ...made.sure, mark: proven ? 1 : 0.4 } };
  const again = understand(rows.map((r) => ({ ...r, cells: r.cells.map((c, i) => (r.numbers?.has(i) ? c.replace('.', ',') : c)) })), ',');
  return { ...again, shape: { ...again.shape, mark }, sure: { ...again.sure, mark: proven ? 1 : 0.4 } };
}
