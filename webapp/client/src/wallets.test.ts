import { describe, expect, it } from 'vitest';
import type { Row, Tables } from './drive';
import { allWallets, planned } from './all';
import { firstOpen, moveTo, startWallet, without } from './accounts';
import { ledger, listed, plan, statements } from './model';
import { digits, realData } from './real';
import { addCard, addTx, addWallet, AHEAD, deleteTxs, deleteWallet, editWallet, leaveOut, nameMain, planKey, pay, reverse, setAccounts, setBudget, setPlanAllocation, setPlanBudget, transfer, transferBetween, type Change, type Ground } from './write';

const today = '2027-01-10';
const ground = (tables: Tables): Ground => ({ tables, space: 'login1', today, keyOf: (c) => c.toLowerCase() });
/** As Saver and a phone do it: a deleted row is out of sight. */
function put(tables: Tables, changes: Change[]) {
  for (const { t, id, v } of changes) { const rows = (tables[t] ??= new Map<string, Row>()), { _deleted, ...fields } = v; if (_deleted === true) rows.delete(id); else rows.set(id, { ...rows.get(id), ...fields }); }
}
const now = (tables: Tables, id: string, day = today) => { const d = realData(tables, 'BRL').data; return ledger(d, id, today).filter((t) => t.date <= day).at(-1)?.after ?? d.wallets.find((w) => w.id === id)!.opening; };
function two() {
  const t: Tables = {};
  put(t, addWallet(ground(t), { name: ' Nubank ', currency: 'BRL', opening: 50000, date: today }));
  put(t, addWallet(ground(t), { name: 'Wise', currency: 'USD', opening: -1000, date: today }));
  return { t, ids: [...t.wallets.keys()] };
}

describe('wallets on the web', () => {
  it('makes and changes a wallet', () => {
    const { t, ids } = two();
    expect(realData(t, 'BRL').data.wallets.map((w) => [w.name, w.currency, w.opening])).toEqual([['Main', 'BRL', 0], ['Nubank', 'BRL', 50000], ['Wise', 'USD', -1000]]);
    expect([...t.wallets.values()].map((r) => r.sort_order)).toEqual([0, 1]);
    expect(editWallet(ground(t), ids[0], { name: 'Nubank', opening: 50000 })).toEqual([]);
    put(t, editWallet(ground(t), ids[0], { name: 'Nu', opening: 60000 }));
    expect(now(t, ids[0])).toBe(60000);
    put(t, nameMain('Itaú'));
    expect(realData(t, 'BRL').data.wallets[0].name).toBe('Itaú');
    put(t, nameMain(''));
    expect(realData(t, 'BRL').data.wallets[0].name).toBe('Main');
  });
  it('writes a total and a wallet’s own plan, month by month like the phone', () => {
    const { t, ids } = two(), own = `wallet:${ids[1]}`;
    const at = (key: string, m: string) => { const x = planned(realData(t, 'BRL').data.purses?.find((p) => planKey(p) === key), m); return [x.budget, x.cats.get('Meals') ?? 0]; };
    put(t, setPlanBudget(ground(t), 'all', '2027-01', 900)); put(t, setPlanBudget(ground(t), 'all', '2027-01', 950)); put(t, setPlanBudget(ground(t), 'all', '2027-03', 0));
    put(t, setPlanAllocation(ground(t), 'all', '2027-01', 'Meals', 100, true));
    put(t, setPlanAllocation(ground(t), 'all', '2027-02', 'Meals', 70, false));
    expect(['2027-01', '2027-02', '2027-03'].map((m) => at('all', m))).toEqual([[950, 100], [950, 70], [0, 100]]);
    expect([t.currency_budgets.size, t.currency_budget_allocations.size]).toEqual([2, 2]);
    // One month without it, then from a month on, and then a new amount that goes on.
    put(t, setPlanAllocation(ground(t), 'all', '2027-02', 'Meals', null, false)); expect(['2027-02', '2027-03'].map((m) => at('all', m)[1])).toEqual([0, 100]);
    const stop = setPlanAllocation(ground(t), 'all', '2027-02', 'Meals', null, true), back = reverse(t, stop);
    put(t, stop); expect(['2027-01', '2027-02', '2027-05'].map((m) => at('all', m)[1])).toEqual([100, 0, 0]);
    put(t, back); expect(at('all', '2027-05')[1]).toBe(100);
    put(t, setPlanBudget(ground(t), own, '2027-01', 50)); put(t, setPlanAllocation(ground(t), own, '2027-01', 'Meals', 20, true));
    expect(at(own, '2027-04')).toEqual([50, 20]);
    put(t, setPlanBudget(ground(t), own, '2027-02', 80, false)); expect(['2027-01', '2027-02', '2027-03', '2027-06'].map((m) => at(own, m)[0])).toEqual([50, 80, 50, 50]);
    put(t, setPlanBudget(ground(t), own, '2027-01', 90)); expect(['2027-01', '2027-02', '2027-06'].map((m) => at(own, m)[0])).toEqual([90, 90, 90]);
    put(t, setPlanBudget(ground(t), own, '2027-01', 50));
    // Main's limit: a row for each month, as far as other repeats go.
    const main = () => realData(t, 'BRL').data.budgets;
    put(t, setBudget(ground(t), '2026-12', 7)); put(t, setBudget(ground(t), '2027-04', 9)); put(t, setBudget(ground(t), '2027-01', 300, true));
    expect([Object.keys(main()).length, main()['2026-12'], main()['2027-01'], main()['2027-04'], main()['2030-01']]).toEqual([AHEAD + 2, 7, 300, 300, 300]);
    put(t, setBudget(ground(t), '2027-02', 400)); expect([main()['2027-02'], main()['2027-03']]).toEqual([400, 300]);
    // A deleted wallet takes its plan along. The total stays.
    put(t, deleteWallet(ground(t), ids[1]));
    expect([at(own, '2027-01'), at('all', '2027-01')]).toEqual([[0, 0], [950, 100]]);
  });
  it('reads the total, a wallet’s own plan and who is left out', () => {
    const { t, ids } = two(), m = 202701;
    put(t, leaveOut(['main', ids[1]]));
    put(t, [...[['all', 9000], [`wallet:${ids[1]}`, 50], ['brl', 700]].map(([currency, amount], k) => ({ t: 'currency_budgets', id: `B${k}`, v: { currency, amount, month_date: m } })), { t: 'currency_budget_allocations', id: 'A', v: { currency: `wallet:${ids[1]}`, category_key: 'meals', allocated_amount: 20, month_date: m, is_recurring: true } }]);
    const d = realData(t, 'BRL').data;
    expect(d.out).toEqual(['main', ids[1]]);
    expect(d.purses!.map((p) => [p.currency, p.wallet, p.total, p.budgets['2027-01'], p.plans.length])).toEqual([['BRL', undefined, true, 9000, 0], ['USD', ids[1], undefined, 50, 1], ['BRL', undefined, undefined, 700, 0]]);
    put(t, leaveOut([]));
    expect(realData(t, 'BRL').data.out).toBeUndefined();
  });
  it('moves money between two wallets without the main one', () => {
    const { t, ids } = two(), at = (k: number) => realData(t, 'BRL').data.wallets.find((w) => w.id === ids[k])!;
    const rows = transferBetween('BRL', at(0), at(1), 54000, 10000, today, digits);
    put(t, rows);
    expect(rows.map((c) => [c.t, c.v.kind, c.v.counter_currency, c.v.counter_amount_minor, c.v.rate_micros])).toEqual([['wallet_entries', 'transfer_out', 'USD', 10000, 5400000], ['wallet_entries', 'transfer_in', 'BRL', 54000, 5400000]]);
    expect([now(t, 'main'), now(t, ids[0]), now(t, ids[1])]).toEqual([0, -4000, 9000]);
    const d = realData(t, 'BRL').data;
    expect(d.txs.find((x) => x.cents > 0)!.title).toBe('From Nubank');
    const all = allWallets(d, today).data;
    expect(Math.round(ledger(all, 'main', today).at(-1)!.after)).toBe(-4000 + 9000 * 5.4);
    // Only the chosen wallets: a transfer with one that is out still moves the balance, and is no expense.
    for (const [out, end] of [[ids[0], 9000 * 5.4], [ids[1], -4000]] as const) {
      const part = allWallets(d, today, new Set([out])).data, rows = ledger(part, 'main', today);
      expect([rows.map((x) => [x.title, x.joined]), Math.round(rows.at(-1)!.after)]).toEqual([[['Nubank → Wise', true]], end]);
    }
    // Deleting one side takes the other along.
    put(t, deleteTxs(ground(t), [rows[1].id], false));
    expect(t.wallet_entries.size).toBe(0);
  });
  it('repeats and installments in a wallet, and ends them', () => {
    const { t, ids } = two(), tx = { title: 'Rent', cat: 'Housing', cents: -100, date: '2027-01-31', wallet: ids[0], parts: 0 };
    const monthly = addTx(ground(t), { ...tx, mode: 'monthly' });
    put(t, monthly);
    expect(monthly).toHaveLength(AHEAD + 1);
    const list = realData(t, 'BRL').data.txs;
    expect(list.slice(0, 2).map((x) => [x.date, x.repeats, x.locked])).toEqual([['2027-01-31', true, undefined], ['2027-02-28', true, undefined]]);
    put(t, deleteTxs(ground(t), list.filter((x) => x.date >= '2027-03').map((x) => x.id), true));
    expect(t.wallet_entries.size).toBe(2);
    expect(new Date(1000 * Number([...t.wallet_entries.values()][0].series_end_period)).getMonth()).toBe(1);
    const parts = addTx(ground(t), { ...tx, title: 'TV', cents: -1000, mode: 'installments', parts: 3 });
    expect(parts.map((c) => [c.v.amount_minor, c.v.installment_number, c.v.original_amount_minor])).toEqual([[334, 1, 1000], [333, 2, 1000], [333, 3, 1000]]);
    expect(parts.every((c) => c.v.series_uuid === parts[0].id)).toBe(true);
  });
  it('deletes a wallet with both sides of its transfers, and brings all of it back', () => {
    const { t, ids } = two();
    put(t, transfer('BRL', { id: ids[0], name: 'Nubank', currency: 'BRL' }, true, 7000, 7000, today, digits));
    put(t, addTx(ground(t), { title: 'Bread', cat: 'Groceries', cents: -500, date: today, mode: 'once', parts: 0, wallet: ids[0] }));
    expect([now(t, 'main'), now(t, ids[0])]).toEqual([-7000, 56500]);
    const del = deleteWallet(ground(t), ids[0]), back = reverse(t, del);
    const was = structuredClone(t);
    put(t, del);
    expect([now(t, 'main'), t.wallet_entries.size, t.transactions.size, t.wallets.size]).toEqual([0, 0, 0, 1]);
    for (const c of back) { const r = was[c.t].get(c.id)!; c.v = { ...r, ...c.v }; }
    put(t, back);
    expect([now(t, 'main'), now(t, ids[0])]).toEqual([-7000, 56500]);
  });
});

describe('a card that belongs to a wallet', () => {
  const CARD = { id: '', name: 'Nubank Visa', last4: '1234', brand: 'Visa', color: 'purple', closes: 3, due: 10, limit: 0 }, feb = '2027-02-10', read = (t: Tables) => realData(t, 'BRL').data;
  function withCard(accounts = true) {
    const { t, ids } = two();
    put(t, addCard(ground(t), { ...CARD, ...(accounts ? { accounts: `000000=${ids[0]}` } : {}) }));
    return { t, n: ids[0], card: [...t.credit_cards.keys()][0] };
  }
  const buy = (t: Tables, card: string, wallet: string, more = {}) => put(t, addTx(ground(t), { title: 'Market', cat: 'Groceries', cents: -25000, date: '2027-01-05', mode: 'once', parts: 1, card, wallet, ...more }));
  const used = (t: Tables, ...w: string[]) => w.map((x) => plan(read(t), '2027-01', x).used);
  it('a purchase on it is the wallet’s, chosen in that wallet or in the main one', () => {
    for (const from of ['main', 'its own']) {
      const { t, n, card } = withCard();
      buy(t, card, from === 'main' ? 'main' : n);
      expect([t.transactions.size, t.wallet_entries?.size ?? 0]).toEqual([1, 0]);
      expect([now(t, n), now(t, n, feb), now(t, 'main', feb), ...used(t, n, 'main')]).toEqual([50000, 25000, 0, 25000, 0]);
      expect(listed(read(t), n, today).map((x) => x.title)).toEqual(['Market', 'Nubank Visa Statement']);
      expect(ledger(allWallets(read(t), today).data, 'main', today).at(-1)!.cents).toBe(-25000);
    }
  });
  it('a payment before the due day, and parts paid early, follow the statement they are for', () => {
    const { t, n, card } = withCard();
    buy(t, card, n);
    const st = statements(read(t), today)[0], row = [...t.transactions.values()][0];
    t.transactions.set('p', { title: 'Payment', amount: 10000, type: 'expense', category: 'creditCard', date: row.date, budget_month_date: row.budget_month_date, is_statement_payment: true });
    t.transactions.set('q', { ...row, title: 'Payment', amount: 10000, type: 'income', statement_payment_uuid: 'p' });
    expect([now(t, n), now(t, n, feb), now(t, 'main', feb), ...used(t, n, 'main')]).toEqual([40000, 25000, 0, 25000, 0]);
    expect(firstOpen(read(t), read(t).cards[0], today).closing).toBe('2027-03');
    t.transactions.delete('p'); t.transactions.delete('q');
    t.transactions.set('e', { title: 'Paid early', amount: 24000, type: 'expense', category: 'groceries', date: row.date, budget_month_date: row.budget_month_date, is_early_payment: true });
    t.transactions.set([...t.transactions.keys()][0], { ...row, settled_by_transaction_uuid: 'e' });
    expect([now(t, n, feb), now(t, 'main', feb)]).toEqual([26000, 0]);
    put(t, pay(st.id, 25000, today));
  });
  it('moves with its open statement, and the move can be taken back', () => {
    const { t, n, card } = withCard(false);
    buy(t, card, 'main', { date: '2026-12-20' }); buy(t, card, 'main');
    const c = read(t).cards[0], move = setAccounts(card, moveTo(c.accounts, n, firstOpen(read(t), c, today).closing)), back = reverse(t, move);
    expect(move[0].v.accounts).toBe(`202702=${n}`);
    put(t, move); expect([now(t, 'main', feb), now(t, n, feb)]).toEqual([-25000, 25000]);
    put(t, back); expect([now(t, 'main', feb), now(t, n, feb)]).toEqual([-50000, 50000]);
  });
  it('when its wallet is deleted the past leaves the totals, and the open statement is the main one’s', () => {
    const { t, n, card } = withCard();
    buy(t, card, n, { date: '2026-12-20' }); buy(t, card, n);
    const d = read(t), c = d.cards[0];
    put(t, deleteWallet(ground(t), n, [{ id: card, accounts: without(c.accounts, n, firstOpen(d, c, today).closing) }]));
    expect(read(t).cards[0].accounts).toBe('000000=none,202702=main');
    expect([now(t, 'main'), now(t, 'main', feb), statements(read(t), today).length]).toEqual([0, -25000, 2]);
  });
  it('an archived wallet keeps what its card paid for, outside the balance', () => {
    const { t, n, card } = withCard();
    buy(t, card, n); put(t, [{ t: 'wallets', id: n, v: { is_archived: true } } as Change]);
    expect([now(t, 'main', feb), ...used(t, 'main'), read(t).closed?.length]).toEqual([0, 0, 1]);
  });
});

describe('the wallet a new transaction starts with', () => {
  const wallet = (id: string, main = false) => ({ id, name: id, currency: 'BRL', opening: 0, ...(main ? { main } : {}) }), data = { wallets: [wallet('main', true), wallet('a'), wallet('b')] };
  it('is the one that is open', () => {
    expect(startWallet(data, { open: 'a', last: 'b' })).toBe('a');
    expect(startWallet(data, { open: 'gone', last: 'b' })).toBe('main');
  });
  it('with all of them open is the last one used, else the main one', () => {
    expect(startWallet(data, { last: 'b' })).toBe('b');
    expect(startWallet(data, { last: 'gone' })).toBe('main');
    expect(startWallet(data, { last: null })).toBe('main');
  });
  it('in a view is the last one used if it is there, else the first one of the view', () => {
    expect(startWallet(data, { outside: new Set(['main']), last: 'b' })).toBe('b');
    expect(startWallet(data, { outside: new Set(['main', 'b']), last: 'b' })).toBe('a');
    expect(startWallet(data, { outside: new Set(['a']), last: 'a' })).toBe('main');
  });
});
