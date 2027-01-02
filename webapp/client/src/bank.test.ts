import { describe, expect, it } from 'vitest';
import { amountOf, assign, BankFileError, dateOf, decimalOf, formOf, kindOf, leadingDate, readTable, tableOf, textOf, understand, type Shape } from './bank-file';
import { alike, clean, entries, goesIn, planRows, samePurchase, type Entry, type Known } from './bank-plan';
import SHEETS from './bank-sheets.test.json';
import { billOf, importRows } from './bank-write';
import type { Row } from './drive';
import type { Tx } from './model';
import { breaks, infoOf, linesOf, readStatement, rowsOf, type Info, type TextLine, type Word } from './statement';
import { wordsOf } from './words';
import { dayFrom, dayValue, type Change, type Ground } from './write';

const bytes = (t: string) => new TextEncoder().encode(t), NAMES: Record<string, string> = { miscellaneous: 'Other', groceries: 'Market', transportation: 'Transport', creditCard: 'Credit card', transfer: 'Transfer', salary: 'Salary', subscriptions: 'Subscriptions' };
const known = (here: Tx[] = [], more: Partial<Known> = {}): Known => ({ here, past: here, named: (k) => NAMES[k], cats: Object.values(NAMES), payment: 'Card bill payment', untitled: 'Untitled', ...more });
const tx = (date: string, cents: number, title: string, more: Partial<Tx> = {}): Tx => ({ id: `${title}-${date}`, date, cents, title, cat: 'Other', wallet: 'main', ...more });
const entry = (line: number, date: string, cents: number, text: string): Entry => ({ line, date, cents, text, raw: text });

describe('values in a bank file', () => {
  it('reads amounts in both ways of writing them', () => {
    const br = (t: string) => amountOf(t, ',')?.cents, us = (t: string) => amountOf(t, '.')?.cents;
    expect(['1.234,56', '-12,50', '12,50-', '(12,50)', 'R$ 7,25', 'R$ -7,25', '-R$ 7,25', '5,00 D', '5,00 C', '+3.000,00', '100', '−1,10'].map(br)).toEqual([123456, -1250, -1250, -1250, 725, -725, -725, -500, 500, 300000, 10000, -110]);
    expect(['1,234.56', '-0.29', '1.005', '19.999', '1e3'].map(us)).toEqual([123456, -29, 101, 2000, 100000]);
    expect(amountOf('19.999', '.')!.rounded).toBe(true); expect(amountOf('0.29', '.')!.rounded).toBe(false);
    expect(['', 'abc', '12/03', '9999999999999', '1,2,3'].map(br)).toEqual(Array(5).fill(undefined));
  });
  it('finds the mark of the cents', () => {
    expect(decimalOf(['10,00', '1.234,56'])).toEqual([',', true]); expect(decimalOf(['1,234.56'])).toEqual(['.', true]);
    expect(decimalOf(['10,00'])).toEqual([',', true]); expect(decimalOf(['10.50'])).toEqual(['.', true]); expect(decimalOf(['10', '20'])).toEqual([',', false]);
  });
  it('reads days, with a time or a text after them', () => {
    expect(dateOf('31/01/2027', 'dmy')).toBe('2027-01-31'); expect(dateOf('2027-01-31T10:20:30-03:00', 'ymd')).toBe('2027-01-31'); expect(dateOf('01/31/27', 'mdy')).toBe('2027-01-31');
    expect(dateOf('5 de janeiro de 2027', 'text')).toBe('2027-01-05'); expect(dateOf('05 fev 2027', 'text')).toBe('2027-02-05'); expect(dateOf('30/02/2027', 'dmy')).toBeUndefined(); expect(dateOf('31/01/2027 10:20', 'dmy')).toBe('2027-01-31');
    expect(leadingDate('05/01/2027 PIX ENVIADO', 'dmy')).toEqual({ date: '2027-01-05', rest: 'PIX ENVIADO' });
    expect(formOf(['05/01/2027', '13/01/2027'])).toEqual(['dmy', 1]); expect(formOf(['01/05/2027', '01/13/2027'])).toEqual(['mdy', 1]); expect(formOf(['01/05/2027', '02/06/2027'])).toEqual(['dmy', 0.4]); expect(formOf(['13/01/2027', '01/13/2027'])[1]).toBe(0);
  });
  it('knows a file by its first bytes, and old letters', () => {
    expect(kindOf(bytes('%PDF-1.7'))).toBe('pdf'); expect(kindOf(bytes('a;b'))).toBe('text'); expect(kindOf(new Uint8Array([0x50, 0x4b, 3, 4]))).toBe('zip');
    expect(textOf(new Uint8Array([0x43, 0x61, 0x66, 0xe9])).text).toBe('Café'); expect(textOf(bytes('\uFEFFCafé')).text).toBe('Café');
  });
});

describe('tables', () => {
  it('reads a Brazilian bank file with lines on top and a balance', async () => {
    const t = await readTable(bytes('Extrato Conta Corrente\nConta;123\n\nData Lançamento;Histórico;Valor;Saldo\n01/01/2027;Saldo anterior;;100,00\n02/01/2027;PIX ENVIADO "Loja";-10,00;90,00\n13/01/2027;SALARIO;1.000,00;1.090,00\n14/01/2027;UBER TRIP;-20,00;1.070,00\n'));
    expect(t.shape).toMatchObject({ form: 'dmy', mark: ',', way: 'minus', roles: ['date', 'title', 'amount', 'balance'] }); expect(t.sure).toMatchObject({ date: 1, way: 1 });
    expect(entries(t).filter((e) => !e.balance).map((e) => [e.date, e.cents, e.text])).toEqual([['2027-01-02', -1000, 'PIX ENVIADO "Loja"'], ['2027-01-13', 100000, 'SALARIO'], ['2027-01-14', -2000, 'UBER TRIP']]);
  });
  it('reads a card file, where nothing says which way the money goes', async () => {
    const t = await readTable(bytes('date,title,amount\n2027-01-05,Mercado Azul,35.90\n2027-01-06,"Loja, Centro",1200.00\n'));
    expect(t.shape).toMatchObject({ form: 'ymd', mark: '.', way: 'minus' }); expect(t.sure.way).toBe(0.4);
    expect(entries({ ...t, shape: { ...t.shape, way: 'plus' } }).map((e) => e.cents)).toEqual([-3590, -120000]);
  });
  it('reads a column for each way, and a D or C beside the amount', () => {
    const two = understand(tableOf('Data;Descrição;Crédito;Débito\n01/01/2027;A;10,00;\n02/01/2027;B;;20,00\n03/01/2027;C;;5,00\n14/01/2027;D;1,00;\n'));
    expect(two.shape.way).toBe('columns'); expect(entries(two).map((e) => e.cents)).toEqual([1000, -2000, -500, 100]);
    const flag = understand(tableOf('Data;Descrição;Valor;D/C\n13/01/2027;A;10,00;C\n14/01/2027;B;20,00;D\n'));
    expect(flag.shape.way).toBe('flag'); expect(entries(flag).map((e) => e.cents)).toEqual([1000, -2000]);
  });
  it('keeps the rows it can not read, and says why', () => {
    const t = understand(tableOf('Data;Descrição;Valor\n13/01/2027;A;10,00\n14/01/2027;B;dez\nontem;C;5,00\n15/01/2027;D;1,00;x\n16/01/2027;E;0,00\n17/01/2027;F;3,00\n18/01/2027;G;3,00\n19/01/2027;H;3,00\n20/01/2027;I;3,00\n21/01/2027;J;3,00\n22/01/2027;K;3,00\n23/01/2027;L;3,00\n'));
    expect(t.shape.roles.slice(0, 3)).toEqual(['date', 'title', 'amount']);
    expect(entries(t).filter((e) => e.bad).map((e) => e.bad![0])).toEqual(['amount', 'date', 'short', 'zero']);
  });
  it('changes what a column is', () => {
    const s: Shape = { roles: ['date', 'title', 'amount', ''], header: true, skip: 0, form: 'dmy', mark: ',', way: 'minus', fused: false }, two = assign(s, 'debit', 3);
    expect(two.roles).toEqual(['date', 'title', '', 'debit']); expect(two.way).toBe('columns'); expect(assign(two, 'amount', 2)).toMatchObject({ roles: ['date', 'title', 'amount', ''], way: 'minus' });
  });
  it('says what is wrong with a file', async () => {
    const why = (t: string) => readTable(bytes(t)).catch((e: BankFileError) => e.why);
    expect(await why('')).toBe('empty'); expect(await why('only words\nand more')).toBe('table'); expect(await why('a;"b\nc;d')).toBe('quote'); expect(await why('%PDF-1.4')).toBe('pdf');
  });
});

describe('titles and categories', () => {
  it('cleans what banks write', () => {
    expect(clean('PIX ENVIADO MARIA DA SILVA 123456789')).toEqual({ title: 'Maria da Silva', rail: 'PIX' });
    expect(clean('Compra no débito - Padaria Azul')).toMatchObject({ title: 'Padaria Azul', rail: 'Débito' });
    expect(clean('LOJA TAL - PARCELA 3/10')).toMatchObject({ title: 'Loja Tal', part: [3, 10] }); expect(clean('NETFLIX.COM').title).toBe('Netflix.com'); expect(clean('Pagamento').title).toBe('Pagamento'); expect(clean('DOCERIA BOA').title).toBe('Doceria Boa');
  });
  it('compares titles', () => { expect(alike('Uber Trip', 'UBER *TRIP SP')).toBeGreaterThan(0.6); expect(alike('Padaria', 'Farmácia')).toBeLessThan(0.6); expect(samePurchase('Loja Tal', 'LOJA TAL 3/10')).toBe(true); });
  it('guesses from the past first, then from the shop', () => {
    const past = [tx('2026-12-01', -100, 'Uber Trip', { cat: 'Market' }), tx('2026-12-02', -100, 'Uber Trip', { cat: 'Market' })], cat = (t: string, cents: number, l: Tx[] = []) => planRows([entry(1, '2027-01-05', cents, t)], known([], { past: l }))[0].cat;
    expect(cat('UBER TRIP', -900)).toBe('Transport'); expect(cat('UBER TRIP', -900, past)).toBe('Market'); expect(cat('SALARIO', 900)).toBe('Salary'); expect(cat('Xyz', -1)).toBe('Other');
  });
});

describe('what goes in', () => {
  it('finds what is already there, one by one', () => {
    const here = [tx('2027-01-05', -500, 'Coffee'), tx('2027-01-07', -9000, 'Rent Blue House')];
    const r = planRows([entry(1, '2027-01-05', -500, 'Coffee'), entry(2, '2027-01-05', -500, 'Coffee'), entry(3, '2027-01-08', -9000, 'RENT BLUE HOUSE'), entry(4, '2027-01-09', -1, 'Tea'), entry(5, '2027-01-09', -1, 'Tea')], known(here));
    expect(r.map((x) => x.state)).toEqual(['same', 'new', 'like', 'new', 'twice']); expect(r.map((x) => goesIn(x))).toEqual([false, true, true, true, true]); expect(goesIn(r[0], { on: true })).toBe(true);
  });
  it('leaves the payment of a card bill out, and asks when nothing says the way', () => {
    expect(planRows([entry(1, '2027-01-05', -500, 'Pagamento de fatura')], known())[0]).toMatchObject({ state: 'payment', title: 'Card bill payment' });
    expect(planRows([entry(1, '2027-01-05', 500, 'Pagamento recebido')], known([], { bill: true }))[0].state).toBe('payment');
    // The bill prints the day of the purchase, Nituva has the day of the bill.
    const part = [tx('2027-01-13', -12000, 'Loja do Lar', { installment: [2, 4] })], bill = (due: string) => planRows([entry(1, '2026-11-20', -12000, 'LOJA DO LAR PARCELA 2/4')], known(part, { bill: true, due }))[0].state;
    expect([bill('2027-01-10'), bill('2027-02-10')]).toEqual(['same', 'new']);
    const ask = planRows([entry(1, '2027-01-05', 500, 'Shop')], known([], { unsure: true }))[0]; expect(ask.state).toBe('ask'); expect(goesIn(ask)).toBe(false); expect(goesIn(ask, { income: false })).toBe(true);
  });
  it('knows an installment by its number', () => {
    const r = planRows([entry(1, '2027-01-05', -500, 'Shop 2/3'), entry(2, '2027-01-05', -500, 'Shop 3/3')], known([tx('2027-01-05', -500, 'Shop', { installment: [2, 3] })]));
    expect(r.map((x) => x.state)).toEqual(['same', 'like']);
  });
});

/** A line from words laid left to right, as in the tests of the phones. */
const line = (t: string, y: number, x = 40, page = 0): TextLine => { let at = x; const words = t.split(' ').map((w): Word => { const o = { t: w, x: at, y, w: w.length * 5, h: 8 }; at += w.length * 5 + 4; return o; }); return { page, y, h: 8, words, text: t }; };
const lines = (...t: string[]) => t.map((x, i) => line(x, 60 + i * 14)), ACCOUNT: Info = { bill: false, end: '2026-07-31' };
describe('a PDF statement', () => {
  it('reads dated rows with signs and a balance', () => {
    const r = rowsOf(lines('Banco Fake extrato', 'Saldo anterior 100,00', '15/07 MERCADO FAKE -12,50 87,50', '16/07/2026 SALARIO FAKE +3.000,00', '17/07 TARIFA FAKE 5,00 D', '18/07 DEVOLUCAO FAKE R$ 7,25'), ACCOUNT, '2026-08-03');
    expect(r.rows.map((x) => x.cents)).toEqual([-1250, 300000, -500, 725]); expect(r.rows[0]).toMatchObject({ date: '2026-07-15', text: 'MERCADO FAKE', balance: 8750 }); expect(r.unread).toEqual([]);
  });
  it('reads a day above its rows, with money in and out in parts', () => {
    const r = rowsOf(lines('Saldo inicial 500,00', '15 JUL 2026 Total de entradas + 1.000,00', 'Transferência recebida Pessoa Fake 1.000,00', 'Total de saídas - 60,00', 'Compra no débito Padaria Fake 50,00', 'Rendimento líquido Fake 10,00', 'Saldo do dia 1.440,00', '16 JUL 2026 Total de saídas - 20,00', 'Pix enviado Loja Fake 20,00'), ACCOUNT, '2026-08-03');
    expect(r.rows.map((x) => [x.date, x.cents])).toEqual([['2026-07-15', 100000], ['2026-07-15', -5000], ['2026-07-15', -1000], ['2026-07-16', -2000]]);
  });
  it('joins a line to the row above only when it is under its text', () => {
    const r = rowsOf([line('18/07 PIX ENVIADO 20,00', 60), line('PESSOA FAKE LTDA', 70, 69), line('19/07 TED FAKE 30,00', 90), line('OUTRA COLUNA', 104, 300), line('NOTA DE RODAPE', 200, 69)], ACCOUNT, '2026-08-03');
    expect(r.rows.map((x) => x.text)).toEqual(['PIX ENVIADO PESSOA FAKE LTDA', 'TED FAKE']);
  });
  it('reads a card bill over the turn of the year, and a hyphen at the end of a name', () => {
    const r = rowsOf(lines('Fatura fake vencimento 10/01/2027', 'Total a pagar 89,90', '28 DEZ •••• 1234 Loja Fake 99,90', 'Lançamentos no cartão final 1234 89,90', '05 JAN Estorno Loja Fake 10,00', '06 JAN Pagamento recebido 500,00'), { bill: true, due: '2027-01-10' }, '2026-08-03');
    expect(r.rows.map((x) => [x.date, x.cents])).toEqual([['2026-12-28', -9990], ['2027-01-05', 1000], ['2027-01-06', 50000]]); expect(r.rows[0]).toMatchObject({ text: 'Loja Fake', last4: '1234' }); expect(r.unread).toEqual(['Lançamentos no cartão final 1234 89,90']);
    const w = [['15/07', 40, 25], ['EMPRESA', 69, 35], ['-', 161, 4], ['1.000,00', 400, 40]].map(([t, x, n]) => ({ t, x, y: 60, w: n, h: 8 }) as Word);
    expect(rowsOf([{ page: 0, y: 60, h: 8, words: w, text: '' }], ACCOUNT, '2026-08-03').rows[0]).toMatchObject({ cents: 100000, text: 'EMPRESA -' });
  });
  it('reads what the document says about itself', () => {
    expect(infoOf(lines('Nubank', 'Extrato Conta: 9876-5', '01 DE JULHO DE 2026 a 31 DE JULHO DE 2026', 'Saldo inicial R$ 500,00', 'Total de entradas + 1.000,00', 'Total de saídas - 60,00', 'Saldo final do período R$ 1.440,00', '15 JUL 2026 Total de entradas + 1.000,00'))).toMatchObject({ bill: false, last4: '8765', start: '2026-07-01', end: '2026-07-31', opening: 50000, closing: 144000, totalIn: 100000, totalOut: 6000 });
    expect(infoOf(lines('Banco Inter', 'Fatura do cartão •••• 4321', 'Data de vencimento: 10 JAN 2027', 'Total a pagar R$ 1.234,56', '28 DEZ Loja Fake 99,90'))).toMatchObject({ bill: true, last4: '4321', due: '2027-01-10', total: 123456 });
  });
  it('checks the rows against what the bank printed', () => {
    const page = (...t: string[]) => [{ height: 800, words: lines(...t).flatMap((l) => l.words) }], top = ['Extrato', 'Saldo anterior 100,00', 'Saldo final 77,50', '15/07/2026 MERCADO FAKE -12,50 87,50'];
    expect(readStatement(page(...top, '16/07/2026 PADARIA FAKE -10,00 77,50'), '2026-08-03').check).toEqual({ what: 'balance', rows: 7750, printed: 7750 });
    expect(readStatement(page(...top, '16/07/2026 PADARIA FAKE -9,00 77,50'), '2026-08-03')).toMatchObject({ check: { rows: 7850, printed: 7750 }, entries: [{ cents: -1250 }, { cents: -900, off: true }] });
    expect(breaks([{ cents: 10, balance: 110 }, { cents: 10, balance: 100 }], undefined)).toEqual([]);
  });
  it('makes words of the pieces of a page, and drops what every page repeats', () => {
    const at = (t: string, x: number, y: number, w: number) => ({ t, x, y, w, size: 10 });
    expect(wordsOf([at('15/07 LOJA', 0, 20, 50), at('F', 54, 20, 5), at('AKE', 59, 20, 15), at('1,00', 200, 20, 20)]).map((w) => w.t)).toEqual(['15/07', 'LOJA', 'FAKE', '1,00']);
    const pages = [1, 2].map((n) => ({ height: 800, words: [...line(`Banco Fake ${n}`, 10).words, ...line(`1${n}/07 LOJA 1,00`, 300).words, ...line(`Página ${n} de 2`, 780).words] }));
    expect(linesOf(pages).map((l) => l.text)).toEqual(['11/07 LOJA 1,00', '12/07 LOJA 1,00']);
  });
});

describe('spreadsheets', () => {
  const file = (k: keyof typeof SHEETS) => Uint8Array.from(atob(SHEETS[k]), (c) => c.charCodeAt(0));
  it('reads .xlsx and the older .xls the same', async () => {
    for (const k of ['xlsx', 'xls'] as const) {
      const t = await readTable(file(k));
      expect(t.sure).toMatchObject({ date: 1, mark: 1, way: 1 });
      expect(entries(t).map((e) => [e.date, e.cents, e.text])).toEqual([['2027-01-02', -1029, 'PIX ENVIADO Loja & Cia'], ['2027-01-13', 100000, 'SALÁRIO'], ['2027-01-14', -1999, 'UBER TRIP']]);
    }
  });
  it('reads amounts typed as text', async () => { const t = await readTable(file('text')); expect(t.shape.mark).toBe(','); expect(entries(t).map((e) => e.cents)).toEqual([-123456, -990]); });
});

describe('saving the rows', () => {
  const CARD = { closing_day: 3, due_day: 10 }, ground = (tx: [string, Row][] = [], st: [string, Row][] = []): Ground => ({ tables: { credit_cards: new Map([['c', CARD]]), transactions: new Map(tx), credit_card_statements: new Map(st) }, space: 'ana', today: '2027-01-20', keyOf: (c) => c.toLowerCase() });
  const row = { title: 'Shop', cat: 'Market', cents: -1000, date: '2027-01-05' }, txs = (d: { changes: Change[] }) => d.changes.filter((c) => c.t === 'transactions').map((c) => c.v), bills = (d: { changes: Change[] }) => d.changes.filter((c) => c.t === 'credit_card_statements');
  const apply = (g: Ground, d: { changes: Change[] }): Ground => { const t = { ...g.tables }; for (const c of d.changes) { t[c.t] = new Map(t[c.t]); t[c.t].set(c.id, { ...t[c.t].get(c.id), ...c.v }); } return { ...g, tables: t }; };
  it('puts rows in the account, in another wallet, or on the bill of a card', () => {
    expect(txs(importRows(ground(), [{ ...row, part: [2, 3] }], { wallet: 'main' }))).toMatchObject([{ title: 'Shop 2/3', amount: 1000, type: 'expense', category: 'market' }]);
    expect(importRows(ground(), [row], { wallet: 'w' }).changes).toMatchObject([{ t: 'wallet_entries', v: { wallet_uuid: 'w', kind: 'expense' } }]);
    const two = importRows(ground(), [row, { ...row, cents: 500 }], { wallet: 'main', card: 'c' }); expect(bills(two)).toHaveLength(1); expect(dayFrom(bills(two)[0].v.closing_date)).toBe('2027-02-03'); expect(txs(two)[1].type).toBe('income');
    const bill = importRows(ground(), [row], { wallet: 'main', card: 'c', bill: '2027-01' }); expect(dayFrom(bills(bill)[0].v.closing_date)).toBe('2027-01-03'); expect(txs(bill)[0]).toMatchObject({ statement_uuid: bills(bill)[0].id, is_statement_overridden: true }); expect(dayFrom(txs(bill)[0].date)).toBe('2027-01-05');
    expect(billOf({ closes: 3, due: 10 }, '2027-01-10')).toBe('2027-01'); expect(billOf({ closes: 28, due: 5 }, '2027-01-05')).toBe('2026-12');
  });
  it('makes the other parts of a purchase, and finds them with the next bill', () => {
    const g = ground(), a = importRows(g, [{ ...row, part: [2, 3] }], { wallet: 'main', card: 'c', bill: '2027-01' }), l = txs(a);
    expect(l).toHaveLength(4); expect(a.others).toBe(2); expect(l.slice(1).map((r) => [r.installment_number, dayFrom(r.date)])).toEqual([[1, '2026-12-10'], [2, '2027-01-10'], [3, '2027-02-10']]); expect(l[0]).toMatchObject({ has_installments: true, original_amount: 3000 });
    const b = importRows(apply(g, a), [{ ...row, title: 'SHOP', cents: -1010, part: [3, 3] }], { wallet: 'main', card: 'c', bill: '2027-02' });
    expect(b.matched).toBe(1); expect(b.changes).toMatchObject([{ t: 'transactions', v: { amount: 1010 } }]); expect(Object.keys(b.changes[0].v)).toEqual(['amount']);
  });
  it('keeps one purchase when a file has two of its parts', () => {
    const d = importRows(ground(), [{ ...row, part: [1, 3] }, { ...row, date: '2027-02-05', part: [2, 3] }], { wallet: 'main', card: 'c' });
    expect(txs(d).filter((r) => r.has_installments)).toHaveLength(1); expect(txs(d)).toHaveLength(4); expect(d).toMatchObject({ others: 1, matched: 0 });
  });
  it('marks the nearest bill paid, once', () => {
    const st = (due: string, paid = false): Row => ({ credit_card_uuid: 'c', closing_date: dayValue(due) - 7 * 86400, due_date: dayValue(due), is_paid: paid }), g = ground([], [['a', st('2026-12-10', true)], ['b', st('2027-01-10')]]);
    const d = importRows(g, [], { wallet: 'main' }, [{ card: 'c', date: '2027-01-09', cents: -5000 }, { card: 'c', date: '2027-01-11', cents: -100 }, { card: 'c', date: '2026-12-10', cents: -5 }]);
    expect(d.paid).toBe(1); expect(d.changes).toMatchObject([{ id: 'b', v: { is_paid: true, paid_amount: 5000 } }]);
  });
});
