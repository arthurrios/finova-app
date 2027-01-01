import { describe, expect, it } from 'vitest';
import { addMonths, dailyBalance, dayIn, ledger, matches, NO_FILTER, ordinal, parseMoney, plan, search, split, startDay, statementDates, statements, type Card, type Tx } from './model';
import { sample } from './sample';

const TODAY = '2026-12-09';
const data = sample(TODAY);
const card = (closes: number, due: number): Card => ({ id: 'c', name: 'C', last4: '0', brand: 'Visa', color: 'gold', closes, due, limit: 0 });

describe('months', () => {
  it('crosses years both ways', () => {
    expect(addMonths('2026-12', 1)).toBe('2027-01');
    expect(addMonths('2026-01', -1)).toBe('2025-12');
    expect(addMonths('2026-03', -15)).toBe('2024-12');
  });
  it('keeps a day that exists', () => expect([dayIn('2027-02', 31), dayIn('2028-02', 31)]).toEqual(['2027-02-28', '2028-02-29']));
  it('writes ordinals', () => expect([1, 2, 3, 4, 11, 12, 13, 21, 22, 30, 31].map(ordinal)).toEqual(['1st', '2nd', '3rd', '4th', '11th', '12th', '13th', '21st', '22nd', '30th', '31st']));
});

describe('card statements, same rule as the iPhone app', () => {
  it('a purchase on the closing day is on the next statement', () => {
    expect(statementDates(card(4, 13), '2026-12-03')).toEqual({ closing: '2026-12-04', due: '2026-12-13' });
    expect(statementDates(card(4, 13), '2026-12-04')).toEqual({ closing: '2027-01-04', due: '2027-01-13' });
  });
  it('is due in the next month when the due day is not after the closing day', () => expect(statementDates(card(25, 5), '2026-12-10')).toEqual({ closing: '2026-12-25', due: '2027-01-05' }));
  it('closes on the last day of a short month', () => {
    expect(statementDates(card(31, 10), '2027-02-27').closing).toBe('2027-02-28');
    expect(statementDates(card(31, 10), '2027-02-28').closing).toBe('2027-03-31');
  });
  it('totals equal the purchases, and every purchase is on one statement', () => {
    const all = statements(data, TODAY);
    expect(all.reduce((a, s) => a + s.total, 0)).toBe(-data.txs.filter((t) => t.card).reduce((a, t) => a + t.cents, 0));
    expect(all.reduce((a, s) => a + s.txs.length, 0)).toBe(data.txs.filter((t) => t.card).length);
  });
  it('has the right state around today', () => {
    const state = (id: string) => statements(data, TODAY).find((s) => s.id === id)?.status;
    expect(state('gold_2026-11-13')).toBe('Paid');
    expect(state('gold_2026-12-13')).toBe('Awaiting Payment');
    expect(state('blue_2026-12-22')).toBe('Open');
    expect(statements({ ...data, paid: {} }, TODAY).find((s) => s.id === 'gold_2026-11-13')?.status).toBe('Overdue');
  });
});

describe('balances', () => {
  const rows = ledger(data, 'main', TODAY);
  it('ends at the opening balance plus everything', () => {
    const everything = data.txs.filter((t) => t.wallet === 'main').reduce((a, t) => a + t.cents, 0);
    expect(rows.at(-1)!.after).toBe(data.wallets[0].opening + everything);
  });
  it('the last day of a month matches the last row of that month', () => {
    const days = dailyBalance(rows, data.wallets[0].opening, '2026-12');
    expect(days).toHaveLength(31);
    expect(days[30]).toBe(rows.filter((r) => r.date <= '2026-12-31').at(-1)!.after);
  });
  it('before the first row it is the opening balance', () => expect(dailyBalance(rows, 5, '2020-01')[0]).toBe(5));
  it('keeps the other wallet apart', () => expect(ledger(data, 'wise', TODAY).every((t) => t.wallet === 'wise' && !t.statement)).toBe(true));
});

describe('the month plan', () => {
  const p = plan(data, '2026-12', 'main');
  it('adds up', () => {
    expect(p.used).toBe([...p.allocations, ...p.outside].reduce((a, x) => a + x.used, 0));
    expect(p.unallocated).toBe(p.budget - p.allocated);
  });
  it('a transfer between own wallets is not spending', () => {
    const october = plan(data, '2026-10', 'main');
    expect(october.allocations.find((a) => a.cat === 'Travel')!.used).toBe(0);
  });
});

it('filters', () => {
  const rows = ledger(data, 'main', TODAY).filter((t) => t.date.startsWith('2026-12'));
  const count = (f: object) => rows.filter((t) => matches(t, { ...NO_FILTER, ...f }, data.allocations['2026-12'])).length;
  expect(count({})).toBe(rows.length);
  expect(count({ type: 'income' }) + count({ type: 'expense' })).toBe(rows.length);
  expect(count({ method: 'cash' }) + count({ method: 'card' })).toBe(rows.length);
  expect(count({ text: 'paycheck' })).toBe(2);
});

it('reads amounts as people type them', () => {
  expect(['54.20', '54,2', '1,234.56', '1.234,56', '1,234', '$ 12', '.5', '', 'abc', '0'].map((x) => parseMoney(x))).toEqual([5420, 5420, 123456, 123456, 123400, 1200, 50, null, null, null]);
});
it('splits without losing a cent', () => expect(split(10000, 3)).toEqual([3334, 3333, 3333]));
it('starts the month card on today, and other months on their last day', () => expect(['2026-12', '2026-11', '2027-02'].map((m) => startDay(m, TODAY))).toEqual([9, 30, 28]));

describe('search', () => {
  const row = (id: string, date: string, title: string, more: Partial<Tx> = {}): Tx => ({ id, date, title, cat: 'Housing', cents: -100, wallet: 'main', ...more }), rent = { series: 'r' }, bill = (n: string) => ({ statement: n });
  const rows = [row('a', '2025-03-02', 'Café São João'), row('b', '2026-12-05', 'Rent', rent), row('c', '2027-01-10', 'Rent', rent), row('1', '2027-01-20', 'Visa Statement', bill('x')), row('d', '2027-02-05', 'Rent', rent), row('g', '2027-02-09', 'Rent a car'), row('2', '2027-02-20', 'Visa Statement', bill('y')), row('e', '2027-03-05', 'Rent', rent), row('h', '2027-04-09', 'Rent a car')];
  const find = (text: string, more = {}, plans = {}) => { const r = search(rows, { ...NO_FILTER, text, ...more }, '2027-01-10', plans); return [r.next.map((t) => t.id).join(''), r.done.map((t) => t.id).join('')]; };
  it('looks in every month: what comes next, only once for a repeat, and everything until today', () => { expect(find(' rent')).toEqual(['dgh', 'cb']); expect(find('visa')).toEqual(['1', '']); });
  it('finds titles without their accents', () => { expect(find('cafe sao')).toEqual(['', 'a']); expect(find('housing')).toEqual(['', '']); });
  it('"no allocation" follows the plan of each row’s own month', () => expect(find('rent', { unplanned: true }, { '2026-12': { Housing: 1 }, '2027-02': { Housing: 1 } })).toEqual(['eh', 'c']));
});
