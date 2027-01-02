import { beforeEach, expect, it } from 'vitest';
import { keepPhoto, toSend, type Kept } from './photo';

let kept: Kept;
beforeEach(() => { const m = new Map<string, string>(); kept = { getItem: (k) => m.get(k) ?? null, setItem: (k, v) => void m.set(k, v) }; });
const send = (row: object | undefined, now = 0, chosen = false) => toSend('ana', 'G', row as never, now, chosen, kept);

it('sends a photo to a group once, and again only when it was erased', () => {
  expect(send({})).toBeUndefined();
  keepPhoto('ana', '/9j/one', kept);
  expect(send(undefined)).toBeUndefined();
  expect(send({})).toBe('/9j/one');
  expect([send({ photo: '/9j/one' }), send({}, 100), send({}, 90000)]).toEqual([undefined, undefined, '/9j/one']);
  // A phone sent another one later: it stays.
  expect(send({ photo: '/9j/phone' }, 200000)).toBeUndefined();
});
it('keeps the photo of a phone until the person chooses one here, and can take it away', () => {
  keepPhoto('ana', '/9j/old', kept);
  expect([send({ photo: '/9j/phone' }), send({ photo: '/9j/phone' }, 1)]).toEqual([undefined, undefined]);
  keepPhoto('ana', '/9j/new', kept);
  expect(send({ photo: '/9j/phone' }, 2, true)).toBe('/9j/new');
  keepPhoto('ana', '', kept);
  expect([send({ photo: '/9j/new' }, 3, true), send({ photo: null }, 4)]).toEqual([null, undefined]);
});
