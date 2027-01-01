import { expect, it } from 'vitest';
import { sliceAt } from './pick';

const ring = [{ key: 'big', from: 0, to: 3 }, { key: 'thin', from: 3, to: 3.05 }, { key: 'rest', from: 3.05, to: 6 }];
it('the mouse takes the exact slice, a finger also reaches a thin one next to it', () => {
  expect([sliceAt(ring, 2.95, false), sliceAt(ring, 2.95, true), sliceAt(ring, 2, true), sliceAt(ring, 3.02, false)]).toEqual(['big', 'thin', 'big', 'thin']);
  expect(sliceAt(ring, 6.2, true)).toBeNull();
});
