// The same cases as RepeatRuleTest and RepeatSeriesTest on Android.
process.env.TZ = 'America/Sao_Paulo';
import { describe, expect, it } from 'vitest';
import type { Tables } from './drive';
import { realData } from './real';
import { LAST, nextDays, ruleOf, secondsOf, textOf, turns, type Pattern } from './repeat';
import { addCard, addTx, deleteTxs, derived, editSeries, type Change, type Ground, type NewTx, type TxEdit } from './write';

const TODAY = '2027-01-20', twoDays: Pattern = { unit: 'm', every: 1, days: [15, LAST] };
const month = (days: number[], every = 1, until?: string): Pattern => ({ unit: 'm', every, days, ...(until ? { until } : {}) });
function start() {
  const tables: Tables = { transactions: new Map() };
  const g: Ground = { tables, space: 'me', today: TODAY, keyOf: (c) => c.toLowerCase() };
  const put = (list: Change[]) => { for (const { t, id, v } of list) { const { _deleted, ...f } = v, rows = (tables[t] ??= new Map()); if (_deleted === true) rows.delete(id); else rows.set(id, { ...rows.get(id), ...f }); } };
  const day = (v: unknown) => new Date((v as number) * 1000).toLocaleDateString('sv');
  const all = () => [...tables.transactions].map(([id, r]) => ({ id, r, planned: day(r.unadjusted_date), date: day(r.date) })).sort((a, b) => a.planned.localeCompare(b.planned));
  const at = (d: string) => all().find((x) => x.planned === d)!;
  return { g, put, all, at,
    add: (date: string, repeat?: Pattern, more: Partial<NewTx> = {}) => put(addTx(g, { title: 'Pay', cat: 'Salary', cents: 1000, date, mode: 'monthly', parts: 2, repeat, ...more })),
    edit: (d: string, to: TxEdit, scope: 'later' | 'all', repeat?: Pattern) => put(editSeries(g, at(d).id, to, scope, repeat)),
    days: (until = '2999') => all().map((x) => x.planned).filter((d) => d <= until), amounts: (...d: string[]) => d.map((x) => at(x).r.amount) };
}

describe('the rule', () => {
  it('goes there and back, and one of a newer phone is not guessed', () => {
    for (const t of ['1|g|m1|15,W|20270115||W', '1|g|m2|5|20270205|20281231|5', '1|g|w2||20270108|20270630|0']) expect(textOf(ruleOf(t)!)).toBe(t);
    for (const t of ['2|g|m1|15|20270115||15', '1|g|y1|15|20270115||15', '1|g|m1|15,X|20270115||15', '1|g|m0|15|20270115||15', '1|g|m1||20270115||15', '', '1|g|m1|15|20270101|soon|15', null]) expect(ruleOf(t)).toBeUndefined();
  });
  it('gives the days of the phones', () => {
    const days = (p: Pattern, from: string, first: string, last: string) => turns(p, from, first, last).map((t) => t.day);
    expect(days(month([15, 31]), '2027-01-15', '2027-01-01', '2027-03-31')).toEqual(['2027-01-15', '2027-01-31', '2027-02-15', '2027-02-28', '2027-03-15', '2027-03-31']);
    expect(days(month([1], 5), '2026-11-01', '2026-11-01', '2027-12-31')).toEqual(['2026-11-01', '2027-04-01', '2027-09-01']);
    expect(days({ unit: 'w', every: 2, days: [] }, '2027-01-08', '2027-01-01', '2027-02-28')).toEqual(['2027-01-08', '2027-01-22', '2027-02-05', '2027-02-19']);
    expect(days(month([LAST], 1, '2027-01-29'), '2027-01-01', '2027-01-01', '2027-12-31')).toEqual(['2027-01-31']);
    expect(days(month([LAST]), '2027-01-30', '2027-01-01', '2027-02-28')).toEqual(['2027-02-28']);
    for (let every = 1; every <= 6; every++) { const l = turns({ unit: 'w', every, days: [] }, '2027-01-01', '2027-01-01', '2029-12-31'); expect(new Set(l.map((t) => t.day.slice(0, 7) + t.lane)).size).toBe(l.length); }
    expect([secondsOf('15'), secondsOf('W'), secondsOf('')]).toEqual([15, 32, 0]);
    expect(nextDays(twoDays, '2027-01-15', 'next')).toEqual(['2027-01-15', '2027-01-29', '2027-02-15']);
  });
});

describe('a repeat with its own days', () => {
  it('is made as the phones make it', () => {
    const t = start();
    t.add('2027-01-15', twoDays);
    expect(t.days('2027-03-31')).toEqual(['2027-01-15', '2027-01-31', '2027-02-15', '2027-02-28', '2027-03-15', '2027-03-31']);
    expect([t.at('2027-01-31').date, t.at('2027-01-31').r.business_day_rule, new Set(t.all().map((x) => x.r.parent_transaction_uuid)).size, t.all().some((x) => x.r.is_recurring)]).toEqual(['2027-01-29', 'previousBusinessDay', 2, false]);
    const group = ruleOf(t.all()[0].r.repeat_rule)!.group;
    expect(t.at('2027-01-31').id).toBe(derived(`txrepeat|${group}|W|20270131`));
    expect(t.days().at(-1)).toBe('2030-01-31');
    expect(realData(t.g.tables, 'BRL').data.txs[0].every).toBe('Every month · day 15 and last workday');
  });
  it('moves a day off a weekend, and keeps every month without a rule', () => {
    const t = start();
    t.add('2027-02-06', undefined, { weekend: 'next' });
    expect([t.at('2027-02-06').date, t.at('2027-02-06').r.repeat_rule, t.at('2027-03-06').date, t.at('2027-04-06').date]).toEqual(['2027-02-08', undefined, '2027-03-08', '2027-04-06']);
  });
  it('by weeks until a day, and on a card', () => {
    const t = start();
    t.put(addCard(t.g, { id: '', name: 'Blue', last4: '1234', brand: 'Visa', color: 'blue', closes: 4, due: 13, limit: 0 }));
    const card = [...t.g.tables.credit_cards][0][0];
    t.add('2027-01-29', { unit: 'w', every: 1, days: [], until: '2027-02-12' }, { card, cents: -1000 });
    expect(t.all().map((x) => [x.planned, t.g.tables.credit_card_statements.get(String(x.r.statement_uuid))!.closing_date === t.g.tables.credit_card_statements.get(String(t.all()[0].r.statement_uuid))!.closing_date])).toEqual([['2027-01-29', true], ['2027-02-05', false], ['2027-02-12', false]]);
  });
});

describe('editing a repeat', () => {
  it('from here on, all, and only what was changed', () => {
    const t = start();
    t.add('2027-01-15', twoDays);
    t.edit('2027-02-28', { cents: 2000 }, 'later');
    expect(t.amounts('2027-01-31', '2027-02-15', '2027-02-28', '2027-03-15', '2027-03-31')).toEqual([1000, 1000, 2000, 2000, 2000]);
    t.edit('2027-02-28', { title: 'Salary', cents: 2000 }, 'all');
    expect([new Set(t.all().map((x) => x.r.title)).size, ...t.amounts('2027-01-15', '2027-03-15')]).toEqual([1, 1000, 2000]);
  });
  it('a new date moves only that day of the repeat', () => {
    const t = start();
    t.add('2027-01-15', twoDays);
    t.edit('2027-02-15', { date: '2027-02-20' }, 'later');
    expect(t.days('2027-03-31')).toEqual(['2027-01-15', '2027-01-31', '2027-02-20', '2027-02-28', '2027-03-20', '2027-03-31']);
  });
  it('a plain one gets two days, keeps its rows, and "all" still means all', () => {
    const t = start();
    t.add('2026-11-15');
    const kept = t.at('2027-02-15').id;
    t.edit('2027-02-15', {}, 'later', twoDays);
    expect(t.days('2027-03-31')).toEqual(['2026-11-15', '2026-12-15', '2027-01-15', '2027-02-15', '2027-02-28', '2027-03-15', '2027-03-31']);
    expect([t.at('2027-02-15').id, t.all().some((x) => x.r.is_recurring), t.at('2026-11-15').r.repeat_rule]).toEqual([kept, false, expect.stringMatching(/^1\|[^|]+\|m1\|15\|20261115\|20270214\|15$/)]);
    t.edit('2027-03-15', { cents: 5000 }, 'all');
    expect(new Set(t.all().map((x) => x.r.amount))).toEqual(new Set([5000]));
  });
  it('never moves a day that passed', () => {
    const t = start();
    t.add('2026-11-10');
    t.edit('2026-11-10', {}, 'later', month([25]));
    expect(t.days('2027-03-31')).toEqual(['2026-11-10', '2026-12-10', '2027-01-10', '2027-01-25', '2027-02-25', '2027-03-25']);
  });
  it('there and back again', () => {
    const t = start();
    t.add('2027-02-10', month([10], 1, '2028-01-01'));
    t.edit('2027-02-10', {}, 'later', month([10], 2));
    expect(t.days('2027-06-30')).toEqual(['2027-02-10', '2027-04-10', '2027-06-10']);
    t.edit('2027-02-10', {}, 'later', month([10]));
    expect(t.days('2027-06-30')).toEqual(['2027-02-10', '2027-03-10', '2027-04-10', '2027-05-10', '2027-06-10']);
  });
  it('a month that was deleted stays deleted, and an end takes the later ones away', () => {
    const t = start();
    t.add('2027-01-15');
    t.put(deleteTxs(t.g, [t.at('2027-03-15').id], false));
    t.edit('2027-02-15', {}, 'later', twoDays);
    expect(t.days('2027-04-30')).toEqual(['2027-01-15', '2027-02-15', '2027-02-28', '2027-03-31', '2027-04-15', '2027-04-30']);
    t.edit('2027-02-15', {}, 'later', { ...twoDays, until: '2027-04-20' });
    expect(t.days()).toEqual(['2027-01-15', '2027-02-15', '2027-02-28', '2027-03-31', '2027-04-15']);
  });
  it('another weekend rule moves the dates, not the days', () => {
    const t = start();
    t.add('2027-02-06');
    t.edit('2027-02-06', { weekend: 'previous' }, 'later');
    expect([t.at('2027-02-06').date, t.at('2027-03-06').date, t.at('2027-04-06').date]).toEqual(['2027-02-05', '2027-03-05', '2027-04-06']);
  });
});
