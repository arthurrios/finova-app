// A made-up family, written the way the phones write it. No real person or amount.
process.env.TZ = 'America/Sao_Paulo';
import { describe, expect, it } from 'vitest';
import { merge, type Value } from './drive';
import { accessFrom, divided, limitsOf, repeatText, seesAll } from './family';
import { missing, plan } from './model';
import { realData } from './real';

const clock = (ms: number, device = 'aaaaaaaa') => `${String(ms).padStart(16, '0')}-0000-${device}`;
const line = (t: string, id: string, v: Record<string, Value>, ms = 1000, device?: string) => JSON.stringify({ t, id, v, c: Object.fromEntries(Object.keys(v).map((k) => [k, clock(ms, device)])), s: 1 });
const at = (date: string) => new Date(`${date}T12:00:00-03:00`).getTime() / 1000, month = (m: string) => new Date(`${m}-01T00:00:00-03:00`).getTime() / 1000;
const tx = (id: string, by: string, amount: number, more: Record<string, Value> = {}) => line('transactions', id, { title: id, amount, type: 'expense', category: 'market', date: at('2026-12-05'), budget_month_date: month('2026-12'), created_by_uid: by, ...more });
const member = (uid: string, name: string, more: Record<string, Value> = {}) => line('group_members', `M${uid}`, { uid, name, role: 'member', device_ids: `["${uid.repeat(8).slice(0, 8)}"]`, permissions: '{"transactions.create":true,"transactions.editOwn":true,"transactions.deleteOwn":true,"budgets.create":true,"budgets.editOwn":true,"budgets.deleteOwn":true}', ...more });
const teen = { preset: 'teen', canAdd: true, edits: 'own', shares: { market: { ownLimit: { _0: 30000 } }, 'not.known': { hidden: {} } }, simpleLimit: 5000, cards: [] };
const base = [line('groups', 'G', { name: 'Family', currency: 'BRL', owner_uid: 'a' }), member('a', 'Ana Lima'), member('b', 'Bia', { access: JSON.stringify(teen) }), member('c', 'groups.member.former', { is_removed: true })];
const read = (more: string[]) => realData(merge([[...base, ...more].join('\n')]), 'USD', 'G');
const allocation = line('budget_allocations', 'A1', { category_key: 'market', allocated_amount: 100000, month_date: month('2026-12'), is_recurring: true, repeat_rule: '1|g|m2|15,W|20261201||l' });

describe('people', () => {
  it('reads names, roles and photos, and keeps those who left', () => {
    const p = realData(merge([[...base, line('group_members', 'Mb', { photo: '/9j/AAAA' }, 2000)].join('\n')]), 'USD', 'G').people;
    expect(p.map((x) => [x.name, x.initials, x.role, x.gone, x.decides])).toEqual([['Ana Lima', 'AL', 'Owner', false, true], ['Bia', 'B', 'Teen', false, false], ['Former member', 'FM', 'Account deleted', true, false]]);
    expect(p[1].photo).toBe('data:image/jpeg;base64,/9j/AAAA');
  });
  it('a photo that is not a small JPEG never reaches the page', () => expect(realData(merge([member('b', 'Bia', { photo: '/9j/"><script>' })]), 'USD', 'G').people[0].photo).toBeUndefined());
  it('reads what was chosen for someone', () => {
    const a = (x: object) => accessFrom(JSON.stringify(x), (k) => k, (c) => (c === 'card' ? 'My card' : undefined))!;
    expect(a({ ...teen, cards: ['card', 'gone'] })).toMatchObject({ preset: 'teen', custom: false, shares: [['market', { kind: 'ownLimit', cents: 30000 }]], simple: 5000, cards: ['My card'], alerts: ['limit', 'changes'] });
    expect(a({ ...teen, hasOwnMoney: true, seesIncome: true, alertNames: [] })).toMatchObject({ preset: 'independent', custom: true, alerts: [] });
    expect(a({ preset: 'partner', seesBalance: true, seesIncome: true, seesOthersExpenses: true, canAdd: true, edits: 'all', canInvite: true })).toMatchObject({ custom: false });
    expect(accessFrom('{"preset":"later"}', String, () => '')).toBeUndefined();
    const people = read([]).people;
    expect(people.map(seesAll)).toEqual([true, false, true]);
  });
});

describe('limits', () => {
  const r = read([allocation, tx('One', 'a', 20000), tx('Two', 'b', 12000), tx('Three', 'b', 1500, { category: 'transportation' })]);
  const cat = Object.keys(r.data.allocations['2026-12'])[0];
  it('divides an allocation: each limit and everyone else', () => {
    expect(divided(r.data, r.people, '2026-12', cat).map((p) => [p.person?.name, p.limit, p.used])).toEqual([['Bia', 30000, 12000], [undefined, 70000, 20000]]);
    expect(divided(r.data, r.people, '2026-12', 'Other')).toEqual([]);
  });
  it('the simple limit covers what has no limit of its own', () => expect(limitsOf(r.data, r.people[1], '2026-12')).toEqual([{ limit: 5000, used: 1500 }, { cat, limit: 30000, used: 12000 }]));
  it('the parts agree with the allocation', () => expect(plan(r.data, '2026-12', r.data.wallets[0].id).allocations[0].used).toBe(32000));
});

describe('who added and changed', () => {
  const get = (more: string[]) => read([tx('X', 'a', 100), ...more]).data.txs.find((t) => t.id === 'X')!.log!;
  it('the oldest clock made the row, and each later clock is one change by the owner of that phone', () => {
    const log = get([line('transactions', 'X', { amount: 200, title: 'New' }, 3000, 'bbbbbbbb'), line('transactions', 'X', { category: 'transportation', repeat_rule: '' }, 2000, 'ffffffff')]);
    expect(log).toEqual({ by: 'a', at: 1000, changes: [{ by: 'b', at: 3000, text: 'the name, the amount' }, { by: undefined, at: 2000, text: 'the category' }] });
  });
  it('fields the phone keeps by itself are no change', () => expect(get([line('transactions', 'X', { repeat_rule: '', is_recurring: false, statement_uuid: 'S' }, 2000)]).changes).toEqual([]));
  it('Personal has no log', () => expect(realData(merge([tx('X', 'a', 100)]), 'USD').data.txs[0].log).toBeUndefined());
});

describe('repeats', () => {
  it('in words', () => {
    expect(repeatText('1|g|m2|15,W|20270115|20271231|l', '2027-01-15')).toBe('Every 2 months · day 15 and last workday · until Dec 31, 2027');
    expect(repeatText('1|g|m1|1,15,W|20270115||l', '2027-01-15')).toBe('Every month · days 1 and 15 and last workday');
    expect(repeatText('1|g|w2||20270101||l', '2027-01-01')).toBe('Every 2 weeks · Friday');
    expect(repeatText('1|g|m1|15|20270115||l', '2027-01-15', false)).toBe('Every month');
    expect(repeatText('', '2027-01-09')).toBe('Every month · day 9');
    expect(repeatText('2|x', '2027-01-09')).toBe('Repeats');
  });
  it('an allocation says how it repeats, without days', () => expect(Object.values(read([allocation]).data.about!['2026-12'])[0].every).toBe('Every 2 months'));
  it('lists repeating expenses without an allocation, once for each repeat', () => {
    const d = read([allocation, tx('Gym', 'a', 900, { category: 'transportation', is_recurring: true }), tx('Once', 'a', 100, { category: 'transportation' }), tx('Food', 'a', 50, { is_recurring: true })]).data, w = d.wallets[0].id;
    expect(missing(d, '2026-12', '2026-12-09', w)).toMatchObject([{ id: 'Gym', cents: 900, every: 'Every month · day 5' }]);
    expect(missing(d, '2026-12', '2027-01-01', w)).toEqual([]);
  });
});

describe('money between Personal and the group', () => {
  const link = (x: object) => ({ family_transfer: JSON.stringify({ id: 'L', groupId: 'G', ...x }) });
  const notes = (uid: string, x: object) => line('group_members', `M${uid}`, { family_notes: JSON.stringify(x) }, 2000);
  const waiting = (more: string[], x: object = { to: 'b' }) => read([tx('X', 'a', 100, link(x)), ...more]).data.txs[0].link?.waiting;
  it('waits until the other person answers', () => {
    expect(waiting([])).toBe(true);
    expect(waiting([notes('b', { answers: { L: 'added' } })])).toBe(false);
    expect(waiting([], { to: 'a' })).toBe(false);
    expect(waiting([], { from: 'a' })).toBe(false);
  });
  it('a request goes away when it is answered by someone who may decide', () => {
    const ask = notes('b', { requests: [{ id: 'R', amount: 5000, date: at('2026-12-08') }] }), asks = (more: string[]) => read([ask, ...more]).asks.map((a) => [a.by, a.cents, a.date]);
    expect(asks([])).toEqual([['b', 5000, '2026-12-08']]);
    expect(asks([notes('a', { refused: ['R'] })])).toEqual([]);
    expect(asks([notes('c', { refused: ['R'] })])).toHaveLength(1);
    expect(asks([tx('X', 'a', 5000, link({ to: 'b', request: 'R' }))])).toEqual([]);
  });
  it('keeps what was received in another currency, and a typed final value', () => expect(read([tx('X', 'a', 50000, { type: 'income', fx_currency: 'usd', fx_amount: 10000, fx_rate_micros: 5000000, fx_is_received: true })]).data.txs[0].fx).toEqual({ cur: 'USD', cents: 10000, rate: 5, typed: true }));
});
