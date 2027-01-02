import { describe, expect, it } from 'vitest';
import { isQuiet, setQuiet } from './beside';
import type { Data, Tx } from './model';
import { noticesOf, ring, WANTED, type Ask } from './notices';

const TODAY = '2027-01-10';
const tx = (date: string, cents: number, title: string, more: Partial<Tx> = {}): Tx => ({ id: title, date, cents, title, cat: 'Market', wallet: 'w', ...more });
const data = (txs: Tx[], more: Partial<Data> = {}): Data => ({ txs, cards: [{ id: 'c', name: 'Blue', last4: '1', brand: 'visa', color: '', closes: 4, due: 10, limit: 0 }], wallets: [{ id: 'w', name: 'Main', currency: 'BRL', opening: 1000, main: true }, { id: 'x', name: 'Trip', currency: 'BRL', opening: 0 }], tags: [], budgets: {}, allocations: {}, paid: {}, ...more } as Data);
const ask = (d: Data, more: Partial<Ask> = {}) => noticesOf({ data: d, today: TODAY, want: WANTED, off: false, group: false, money: (c) => `$${c}`, who: (id) => id ?? '?', ...more });
const ids = (d: Data, more?: Partial<Ask>) => ask(d, more).map((n) => n.id);

describe('what there is to tell', () => {
  it('tells of each transaction on its day, for the last seven days', () => {
    const d = data([tx('2027-01-10', -500, 'Rent'), tx('2027-01-04', 900, 'Pay'), tx('2027-01-03', -1, 'Old'), tx('2027-01-11', -1, 'Next'), tx('2027-01-10', -1, 'Other', { wallet: 'x' }), tx('2027-01-10', -1, 'Head', { unlisted: 'head' })]);
    expect(ask(d).map((n) => [n.title, n.text])).toEqual([['Upcoming debit', 'Rent of $500'], ['Upcoming credit', 'Pay of $900']]);
    expect(ids(d, { off: true })).toEqual([]);
    expect(ids(d, { want: { ...WANTED, transactions: false } })).toEqual([]);
  });
  it('tells once a month of the repeats and of the installments, on the first day', () => {
    const d = data([tx('2027-01-05', -100, 'A', { repeats: true }), tx('2027-01-20', -200, 'B', { repeats: true }), tx('2027-01-09', -300, 'C', { installment: [1, 2] })]);
    const l = ask(d, { want: { ...WANTED, transactions: false } });
    expect(l.map((n) => [n.day, n.text])).toEqual([['2027-01-09', 'You have 1 installment due this month totaling $300'], ['2027-01-05', 'You have 2 recurring transactions due this month totaling $300']]);
  });
  it('tells of a card statement until it is paid', () => {
    const buy = tx('2027-01-02', -700, 'Shoes', { card: 'c' }), only = { want: { ...WANTED, transactions: false } };
    expect(ids(data([buy]), only)).toEqual(['due:c_2027-01-10', 'closed:c_2027-01-10']);
    expect(ids(data([buy]), { ...only, today: '2027-01-11' })).toEqual(['check:c_2027-01-10', 'closed:c_2027-01-10']);
    expect(ids(data([buy], { paid: { 'c_2027-01-10': '2027-01-09' } } as Partial<Data>), only)).toEqual([]);
    expect(ids(data([buy]), { ...only, group: true })).toEqual([]);
  });
  it('warns the day before the balance goes below zero, and only then', () => {
    const d = data([tx('2027-01-11', -1500, 'Big')]);
    expect(ask(d)[0]).toMatchObject({ id: 'negative:2027-01-11', kind: 'negative' });
    expect(ids(d, { today: '2027-01-09' })).toEqual([]);
    expect(ids(d, { today: '2027-01-11', want: { ...WANTED, transactions: false } })).toEqual([]);
  });
  it('says what the others did in a day, in one line for each person', () => {
    const at = new Date(2027, 0, 9, 15).getTime(), by = (who: string, more: Partial<Tx> = {}): Partial<Tx> => ({ log: { by: who, at, changes: [] }, ...more });
    const d = data([tx('2027-02-01', -5, 'Gym', by('Ana', { series: 's' })), tx('2027-03-01', -5, 'Gym 2', by('Ana', { series: 's' })), tx('2027-02-02', -6, 'Mine', by('me')), tx('2027-02-03', -7, 'Tea', { log: { by: 'me', at, changes: [{ by: 'Bo', at: at + 1, text: 'amount' }] } })]);
    expect(ask(d, { group: true, me: 'me' }).map((n) => [n.title, n.text, n.tx])).toEqual([['Bo changed a transaction', 'Tea, $7', 'Tea'], ['Ana added Gym', 'Gym, $5', 'Gym']]);
    expect(ids(d, { group: true, me: 'me', want: { ...WANTED, people: false } })).toEqual([]);
  });
  it('rings after eight, only for today, and once', () => {
    const l = ask(data([tx('2027-01-10', -500, 'Rent'), tx('2027-01-09', -500, 'Food')])), none = new Set<string>(), id = 'tx:Rent:2027-01-10';
    expect(ring(l, TODAY, 7, none, none)).toEqual([]);
    expect(ring(l, TODAY, 8, none, none).map((n) => n.id)).toEqual([id]);
    expect([ring(l, TODAY, 9, new Set([id]), none), ring(l, TODAY, 9, none, new Set([id]))]).toEqual([[], []]);
  });
  it('keeps the switch where the phones read it', () => {
    const t = new Map(setQuiet(true).map((c) => [c.id, c.v]));
    expect(isQuiet({ settings: t })).toBe(true);
    expect(isQuiet({ settings: t }, 'g')).toBe(false);
    expect(isQuiet({ settings: new Map(setQuiet(false).map((c) => [c.id, c.v])) })).toBe(false);
  });
});
