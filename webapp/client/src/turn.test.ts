import { expect, it } from 'vitest';
import { dayNumber, turnsAt } from './model';

it('parts a list once, after what is coming, in both orders', () => {
  const list = ['2027-01-20', '2027-01-11', '2027-01-10', '2027-01-02'].map((date) => ({ date })), at = (l: typeof list) => l.flatMap((_, i) => (turnsAt(l, i, '2027-01-10') ? [i] : []));
  expect([at(list), at([...list].reverse()), at(list.slice(2)), at([])]).toEqual([[2], [2], [], []]);
  expect(dayNumber('2027-01-04')).toBe('04');
});
