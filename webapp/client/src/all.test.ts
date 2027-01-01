import { describe, expect, it } from 'vitest';
import { allWallets, partsOf } from './all';
import { ledger, listed, matches, NO_FILTER, plan, sumListed, type Data, type Tx } from './model';

// The made-up sample of all-wallets/sample.json: three banks in reais and one account in dollars.
const today = '2027-01-15', T = (id: string, wallet: string, date: string, title: string, cat: string, cents: number, more: Partial<Tx> = {}): Tx => ({ id, wallet, date, title, cat, cents, ...more });
const sample = (): Data => ({
  cards: [{ id: 'c', name: 'Card', last4: '1111', brand: 'Visa', color: 'black', closes: 31, due: 10, limit: 0 }], tags: [], paid: {}, rates: { USD: 5.4 },
  wallets: [{ id: 'main', name: 'Itaú', currency: 'BRL', opening: 100000, main: true }, { id: 'n', name: 'Nubank', currency: 'BRL', opening: 50000 }, { id: 'b', name: 'Bradesco', currency: 'BRL', opening: 0 }, { id: 'w', name: 'Wise', currency: 'USD', opening: 10000 }],
  budgets: { '2027-01': 400000 }, allocations: { '2027-01': { Groceries: 80000 } },
  purses: [{ currency: 'BRL', budgets: { '2026-11': 100000 }, plans: [{ month: '2026-12', cat: 'Groceries', cents: 50000, on: true }, { month: '2027-01', cat: 'Transportation', cents: 30000, on: false }] }, { currency: 'USD', budgets: { '2027-01': 10000 }, plans: [] }],
  txs: [
    T('1', 'main', '2027-01-05', 'Salary', 'Salary', 800000), T('2', 'main', '2027-01-06', 'To Nubank', 'Transfer', -200000, { transfer: true, move: 't1' }), T('3', 'main', '2027-01-08', 'Market', 'Groceries', -60000),
    T('4', 'main', '2027-01-09', 'Dinner', 'Restaurant', -30000, { card: 'c' }), T('5', 'main', '2027-01-20', 'Rent', 'Housing', -150000),
    T('6', 'n', '2027-01-06', 'From Itaú', 'Transfer', 200000, { transfer: true, move: 't1' }), T('7', 'n', '2027-01-10', 'Market', 'Groceries', -45000), T('8', 'n', '2027-01-12', 'Transfer', 'Transfer', -70000, { transfer: true, move: 't2' }),
    T('9', 'b', '2027-01-12', 'From Nubank', 'Transfer', 70000, { transfer: true, move: 't2' }), T('10', 'b', '2027-01-13', 'Fuel', 'Transportation', -20000), T('11', 'w', '2027-01-11', 'Market', 'Groceries', -2000),
  ],
});
const balance = (d: Data, day: string) => Math.round(ledger(d, 'main', today).filter((t) => t.date <= day).at(-1)?.after ?? d.wallets[0].opening);
const january = (d: Data) => listed(d, 'main', today).filter((t) => t.date.startsWith('2027-01'));

describe('all wallets', () => {
  const all = allWallets(sample(), today), d = all.data, p = plan(d, '2027-01', 'main');
  it('adds up the balances', () => {
    expect(['2026-12-31', '2027-01-15', '2027-01-31'].map((x) => balance(d, x))).toEqual([204000, 868200, 718200]);
    expect(all).toMatchObject({ leftOut: [], about: true });
  });
  it('adds up the budgets and their use', () => {
    expect([p.used, p.budget].map(Math.round)).toEqual([315800, 554000]);
    const lines = Object.fromEntries([...p.allocations.map((a) => [a.cat, [Math.round(a.planned), Math.round(a.used)]]), ...p.outside.map((a) => [a.cat, [0, a.used]])]);
    expect(lines).toEqual({ Groceries: [130000, 115800], Transportation: [30000, 20000], Housing: [0, 150000], Restaurant: [0, 30000] });
  });
  it('shows a transfer once, as neither money in nor out', () => {
    const rows = january(d), pick = (f: object) => Math.round(sumListed(rows.filter((t) => matches(t, { ...NO_FILTER, ...f }, {}))));
    expect(rows).toHaveLength(9);
    expect(rows.filter((t) => t.joined).map((t) => t.title)).toEqual(['Itaú → Nubank', 'Nubank → Bradesco']);
    expect([pick({ type: 'income' }), pick({ type: 'expense' }), pick({ text: 'market' }), pick({ text: '→' })]).toEqual([800000, -315800, -115800, 0]);
    expect(rows.find((t) => t.id === '11')).toMatchObject({ at: 'Wise', was: { cents: -2000, cur: 'USD' } });
  });
  it('leaves out a currency with no rate, and says so', () => {
    const x = allWallets({ ...sample(), rates: {} }, today), q = plan(x.data, '2027-01', 'main');
    expect([balance(x.data, today), q.used, q.budget, x.leftOut]).toEqual([825000, 305000, 500000, ['USD']]);
  });
  it('an income split between wallets is one row with the whole amount', () => {
    const s = sample();
    s.txs = [T('1', 'main', '2027-01-05', 'Salary', 'Salary', 800000, { sent: 300000 }), T('2', 'main', '2027-01-05', 'To Nubank', 'Transfer', -300000, { transfer: true, move: 'x', unlisted: 'leg' }), T('3', 'n', '2027-01-05', 'From Itaú', 'Transfer', 300000, { transfer: true, move: 'x' })];
    expect(january(allWallets(s, today).data).map((t) => [t.title, t.cents, Math.round(t.after)])).toEqual([['Salary', 800000, 1004000]]);
  });
  it('does not touch the main wallet, and counts an archived one only in the budget', () => {
    const s = sample(), before = JSON.stringify(s), more = allWallets({ ...s, closed: [T('z', 'old', '2027-01-03', 'Old', 'Groceries', -1000, { was: { cents: -1000, cur: 'BRL' } })] }, today).data;
    expect(JSON.stringify(s)).toBe(before);
    expect([balance(more, today), Math.round(plan(more, '2027-01', 'main').used), plan(s, '2027-01', 'main').budget]).toEqual([868200, 316800, 400000]);
  });
});

// The "cases" of sample.json: a total for everything, a plan of its own for a wallet, and wallets left out.
type Plan = { budget: number; cats?: Record<string, number> };
const M = '2027-01';
const purse = (p: Plan, more: object) => ({ currency: 'BRL', budgets: { [M]: p.budget }, plans: Object.entries(p.cats ?? {}).map(([cat, cents]) => ({ month: M, cat, cents, on: true })), ...more });
const run = ({ total, own = {}, out = [], noShared }: { total?: Plan; own?: Record<string, Plan>; out?: string[]; noShared?: boolean }) => {
  const s = sample();
  s.purses = [...s.purses!.filter((p) => !(noShared && p.currency === 'BRL')), ...Object.entries(own).map(([w, p]) => purse(p, { wallet: w })), ...(total ? [purse(total, { total: true })] : [])];
  const r = allWallets(s, today, new Set(out)), p = plan(r.data, M, 'main'), rows = january(r.data), c = (cat: string) => { const a = p.allocations.find((x) => x.cat === cat); return a && [Math.round(a.planned), Math.round(a.used), Math.round(r.loose[M]?.get(cat) ?? 0)]; };
  return { s, balance: balance(r.data, today), used: Math.round(p.used), limit: Math.round(p.budget), loose: Math.round(r.loose[M]?.get('') ?? 0), rows: [rows.length, rows.filter((t) => t.joined).length], c };
};
const OWN = { n: { budget: 60000, cats: { Groceries: 50000 } }, b: { budget: 40000, cats: { Transportation: 30000 } } };

describe('a total, and a part for each wallet', () => {
  it('the typed total counts when it is above the parts, and never below them', () => {
    const up = run({ total: { budget: 700000, cats: { Groceries: 200000 } } }), low = run({ total: { budget: 500000, cats: { Groceries: 100000 } } });
    expect([up.limit, up.loose, up.c('Groceries')]).toEqual([700000, 146000, [200000, 115800, 70000]]);
    expect([low.limit, low.loose, low.c('Groceries')]).toEqual([554000, 0, [130000, 115800, 0]]);
  });
  it('a wallet with its own plan leaves the shared one, which stays for the others', () => {
    const each = run({ own: OWN, noShared: true }), one = run({ own: { n: { budget: 60000, cats: { Groceries: 45000 } } } });
    expect([each.limit, each.used]).toEqual([554000, 315800]);
    expect([one.limit, one.used, one.c('Groceries')]).toEqual([614000, 315800, [175000, 115800, 0]]);
    expect(partsOf(one.s, M).map((p) => [p.kind, p.wallets, p.budget])).toEqual([['main', ['main'], 400000], ['own', ['n'], 60000], ['shared', ['b'], 100000], ['shared', ['w'], 10000]]);
    // Another month has no plan of its own, so the wallet is back in the shared one.
    expect(partsOf({ ...one.s, purses: one.s.purses!.map((p) => (p.wallet ? { ...p, budgets: { ...p.budgets, '2027-02': 0 }, plans: [] } : p)) }, '2027-02').find((p) => p.currency === 'BRL' && p.kind === 'shared')!.wallets).toEqual(['n', 'b']);
  });
  it('a wallet that is left out takes its own part along, and not what is in no wallet yet', () => {
    const b = run({ out: ['b'] }), n = run({ out: ['n'], own: OWN, noShared: true, total: { budget: 700000, cats: { Groceries: 200000 } } }), m = run({ out: ['main'] });
    expect([b.balance, b.used, b.limit, b.rows, b.c('Transportation')]).toEqual([818200, 295800, 554000, [8, 2], [30000, 0, 0]]);
    expect([n.balance, n.used, n.limit, n.rows, n.c('Groceries')]).toEqual([733200, 270800, 640000, [8, 2], [150000, 70800, 70000]]);
    expect([m.balance, m.used, m.limit, m.rows]).toEqual([228200, 75800, 154000, [5, 2]]);
  });
  it('a split income keeps only what the shown wallets got', () => {
    const s = sample();
    s.txs = [T('1', 'main', '2027-01-05', 'Salary', 'Salary', 800000, { sent: 300000 }), T('2', 'main', '2027-01-05', 'To Nubank', 'Transfer', -300000, { transfer: true, move: 'x', unlisted: 'leg', partOf: '1' }), T('3', 'n', '2027-01-05', 'From Itaú', 'Transfer', 300000, { transfer: true, move: 'x' })];
    const rows = (out: string) => january(allWallets(s, today, new Set([out])).data).map((t) => [t.title, t.cents, Math.round(t.after), !!t.transfer]);
    expect(rows('n')).toEqual([['Salary', 500000, 654000, false]]);
    expect(rows('main')).toEqual([['Salary', 300000, 404000, false]]);
  });
});
