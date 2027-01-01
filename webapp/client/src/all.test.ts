import { describe, expect, it } from 'vitest';
import { allWallets } from './all';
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
