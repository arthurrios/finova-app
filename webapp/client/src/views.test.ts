import { describe, expect, it } from 'vitest';
import type { Row, Tables } from './drive';
import { allWallets, planned } from './all';
import { ledger, listed, plan, type Data, type View } from './model';
import { realData } from './real';
import { putPlan, slotsOf } from './split';
import { accountsAfter, readView, shownViews, viewText, walletsOf } from './views';
import { addWallet, deleteView, leaveOut, planKey, putView, reverse, setPlanAllocation, setPlanBudget, type Change, type Ground } from './write';

const today = '2027-01-15', M = '2027-01';
const T = (id: string, wallet: string, cat: string, cents: number, more = {}) => ({ id, wallet, date: '2027-01-10', title: id, cat, cents, ...more });
const sample = (more: Partial<Data> = {}): Data => ({
  cards: [], tags: [], paid: {}, rates: { USD: 5 }, budgets: { [M]: 400000 }, allocations: { [M]: { Groceries: 80000 } },
  wallets: [{ id: 'm', name: 'Itaú', currency: 'BRL', opening: 100000, main: true }, { id: 'n', name: 'Nubank', currency: 'BRL', opening: 50000 }, { id: 'b', name: 'Bradesco', currency: 'BRL', opening: 7000 }, { id: 'w', name: 'Wise', currency: 'USD', opening: 10000 }],
  purses: [{ currency: 'BRL', budgets: { [M]: 100000 }, plans: [{ month: M, cat: 'Groceries', cents: 50000, on: true }] }, { currency: 'USD', budgets: { [M]: 10000 }, plans: [] }],
  txs: [T('a', 'm', 'Groceries', -1000), T('b', 'n', 'Groceries', -2000), T('c', 'b', 'Groceries', -4000), T('d', 'w', 'Groceries', -800), T('out', 'n', 'Transfer', -500, { transfer: true, move: 'x' }), T('in', 'b', 'Transfer', 500, { transfer: true, move: 'x' })], ...more,
});
const view = (accounts: string[], order = 0, id = 'V'): View => ({ id, name: 'Daily banks', accounts, order });
const open = (d: Data, v: View) => { const list = walletsOf(d, v), r = allWallets(d, today, new Set(d.wallets.filter((w) => !list.includes(w)).map((w) => w.id)), v), p = plan(r.data, M, 'm'); return { ...r, p, end: ledger(r.data, 'm', today).at(-1)?.after, rows: listed(r.data, 'm', today) }; };

describe('a view of chosen wallets', () => {
  it('is one text, the same on every device', () => {
    const text = viewText({ accounts: ['main', 'B'], name: ' Daily banks ', order: 2 });
    expect(text).toBe('view:{"accounts":["main","B"],"name":"Daily banks","order":2}');
    expect(readView('V', text)).toEqual({ id: 'V', name: 'Daily banks', accounts: ['main', 'B'], order: 2 });
    expect(viewText({ accounts: ['main'], name: 'A', order: 0 }, 'G')).toBe('view:{"accounts":["main"],"group":"G","name":"A","order":0}');
    expect(readView('V', viewText({ accounts: ['main'], name: 'A', order: 0 }, 'G'))).toBeNull();
    for (const x of ['equal', 'view:', 'view:null', 'view:{}', 'view:{"accounts":[],"name":"A"}', 5]) expect(readView('V', x)).toBeNull();
  });
  it('adds up only its wallets', () => {
    const x = open(sample(), view(['main', 'n']));
    expect([x.end, x.p.used, x.p.budget, x.p.allocations[0].planned, x.about]).toEqual([146500, 3000, 500000, 130000, false]);
    expect(x.rows.find((t) => t.joined)).toMatchObject({ title: 'Nubank → Bradesco' });
    // Main is not in this one, and the money is converted.
    const y = open(sample(), view(['b', 'w']));
    expect([y.end, y.p.used, y.p.budget, y.about]).toEqual([7000 + 50000 - 4000 - 4000 + 500, 8000, 150000, true]);
  });
  it('says a missing rate only about its own wallets, and an archived wallet is in none without its plan', () => {
    const d = sample({ rates: {}, closed: [T('z', 'old', 'Groceries', -300, { was: { cents: -300, cur: 'BRL' } })] });
    expect(open(d, view(['main', 'n'])).leftOut).toEqual([]);
    expect(open(d, view(['w'])).leftOut).toEqual(['USD']);
    expect([open(d, view(['main'])).p.used, open(d, view(['n'])).p.used, open(d, view(['n', 'old'])).p.used, open(d, view(['main', 'old'])).p.used]).toEqual([1000, 2000, 2300, 1300]);
  });
  it('has a total of its own, never under its parts, and away from the others', () => {
    const key = planKey({ currency: 'BRL', view: 'V' }), v = view(['main', 'n']), d = putPlan(putPlan(sample(), M, '', { key, cents: 600000 }, true), M, 'Housing', { key, cents: 9000 }, true);
    const x = open(d, v);
    expect([x.p.budget, x.loose[M].get(''), x.p.allocations.find((a) => a.cat === 'Housing')!.planned]).toEqual([600000, 100000, 9000]);
    expect([open(d, view(['main', 'n'], 0, 'O')).p.budget, plan(allWallets(d, today).data, M, 'm').budget]).toEqual([500000, 550000]);
    expect(open(putPlan(sample(), M, '', { key, cents: 10 }, true), v).p.budget).toBe(500000);
    const s = slotsOf(d, M, '', () => 'R$', v);
    expect([s.typed, s.fixed, s.slots.map((y) => y.key)]).toEqual([600000, 0, ['main', 'BRL']]);
    expect(slotsOf(d, M, '', () => 'R$').typed).toBe(0);
  });
  it('is shown while it has an open wallet, and keeps what the form can not show', () => {
    const d = sample();
    expect(shownViews(d, [view(['gone'], 0, 'A'), view(['n'], 2, 'B'), view(['main', 'gone'], 1, 'C')]).map((v) => v.id)).toEqual(['C', 'B']);
    expect(accountsAfter(d, new Set(['n', 'main']), ['gone', 'b'])).toEqual(['main', 'n', 'gone']);
  });
  it('is saved with its total, and both go away together', () => {
    const t: Tables = {}, g = (): Ground => ({ tables: t, space: 's', today, keyOf: (c) => c.toLowerCase() });
    const bin = new Map<string, Row>(); // As Saver: a deleted row can come back whole.
    const put = (list: Change[]) => { for (const { t: n, id, v } of list) { const rows = (t[n] ??= new Map<string, Row>()), { _deleted, ...f } = v; const row = { ...(rows.get(id) ?? bin.get(id)), ...f }; if (_deleted === true) { rows.delete(id); bin.set(id, row); } else rows.set(id, row); } };
    const read = () => realData(t, 'BRL').data;
    put(addWallet(g(), { name: 'Nubank', currency: 'BRL', opening: 500, date: today })); put(leaveOut(['main']));
    const id = [...t.wallets.keys()][0], v = view(['main', id]), key = planKey({ currency: 'BRL', view: 'V' });
    put(putView(v)); put(setPlanBudget(g(), key, M, 900)); put(setPlanAllocation(g(), key, M, 'Meals', 100, true));
    expect(read()).toMatchObject({ out: ['main'], views: [v] });
    expect(planned(read().purses!.find((p) => p.view === 'V'), M).budget).toBe(900);
    expect(allWallets(read(), today).leftOut).toEqual([]);
    const off = deleteView(g(), 'V'), back = reverse(t, off);
    put(off); expect([read().views, read().purses, t.currency_budgets.size, t.currency_budget_allocations.size]).toEqual([undefined, undefined, 0, 0]);
    put(back); expect([read().views, read().purses!.length]).toEqual([[v], 1]);
  });
});
