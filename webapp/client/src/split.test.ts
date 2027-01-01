import { describe, expect, it } from 'vitest';
import { partsOf } from './all';
import type { Data } from './model';
import { MAIN, makeRoom, mostOf, open, putPlan, setTotal, slide, slotsOf, stepOf, typePart, type Slot } from './split';

const slot = (key: string, cents = 0, rate = 1): Slot => ({ key, name: key, currency: rate === 1 ? 'BRL' : 'USD', wallets: [key], cents, used: 0, rate, color: '' });
const S = [slot(MAIN), slot('n'), slot('b')], start = (parts: number[], total = 200000) => ({ total, parts });
describe('a total split between wallets', () => {
  it('a part never takes what the others have', () => {
    const s = start([120000, 50000, 0]);
    expect([0, 1, 2].map((i) => mostOf(s, S, 0, i))).toEqual([150000, 80000, 30000]);
    expect(slide(s, S, 0, 2, 199000, 100).parts[2]).toBe(30000);
    expect(slide(s, S, 0, 2, 12345, 100).parts[2]).toBe(12000);
    const t = typePart(s, S, 0, 2, 70000);
    expect([t.split.parts[2], t.over]).toEqual([30000, 70000]);
    expect(makeRoom(t.split, S, 0, 2, 70000)).toEqual({ total: 240000, parts: [120000, 50000, 70000] });
    expect(typePart(s, S, 0, 2, 12345)).toEqual({ split: start([120000, 50000, 12345]) });
  });
  it('a total is never under its parts, and can be missing', () => {
    expect(setTotal(start([120000, 50000, 0]), S, 0, 1000).total).toBe(170000);
    expect(setTotal(start([1, 0, 0]), S, 0, null).total).toBeNull();
    expect(typePart({ total: null, parts: [0, 0, 0] }, S, 0, 0, 999999)).toEqual({ split: { total: null, parts: [999999, 0, 0] } });
    expect(open(50000, [slot('a', 40000), slot('b', 30000)], 1000).total).toBe(71000);
  });
  it('another currency rounds to its own money and still fits', () => {
    const U = [slot(MAIN), slot('w', 0, 5.37)], s = slide({ total: 10000, parts: [0, 0] }, U, 0, 1, 10000, 100);
    expect(s.parts[1]).toBe(1862); expect(s.parts[1] * 5.37).toBeLessThanOrEqual(10000.5);
    expect(slide(start([0, 0]), [slot(MAIN), slot('x', 0, 0)], 0, 1, 500, 100).parts).toEqual([0, 0]);
  });
  it('steps are round', () => expect([200000, 600000, 5000, 1000000000].map((t) => stepOf(t, 100))).toEqual([1000, 5000, 100, 5000000]));
  it('slots are the plans, and an own part takes a wallet out of the shared one', () => {
    const d: Data = { txs: [], cards: [], tags: [], budgets: {}, allocations: {}, paid: {}, rates: {}, wallets: [{ id: 'm', name: 'Itaú', currency: 'BRL', opening: 0, main: true }, ...['n', 'b', 'c'].map((id) => ({ id, name: id, currency: 'BRL', opening: 0 }))] } as unknown as Data;
    const keys = (x: Data) => slotsOf(x, '2027-01', 'Groceries', () => 'R$').slots.map((y) => [y.key, y.name, y.cents]);
    expect(keys(d).map((k) => k[0])).toEqual([MAIN, 'wallet:n', 'wallet:b', 'wallet:c']);
    const e = putPlan(d, '2027-01', 'Groceries', { key: 'BRL', cents: 900 }, true);
    expect(keys(e)).toEqual([[MAIN, 'Itaú', 0], ['BRL', 'All R$ wallets', 900]]);
    const f = putPlan(putPlan(e, '2027-01', 'Groceries', { key: 'wallet:n', cents: 300 }, false), '2027-01', '', { key: 'all', cents: 5000 }, true);
    expect(keys(f)).toEqual([[MAIN, 'Itaú', 0], ['wallet:n', 'n', 300], ['BRL', 'All R$ wallets', 900]]);
    expect(partsOf(f, '2027-02').map((p) => p.kind)).toEqual(['main', 'shared']);
  });
});
