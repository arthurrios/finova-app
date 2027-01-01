import { describe, expect, it } from 'vitest';
import { forget, hasKey, keep, keepPlace, kept, lastPlace, LASTS, type Kept } from './key';

const box = (): Kept & { all: Map<string, string> } => { const all = new Map<string, string>(); return { all, get: (k) => all.get(k) ?? null, set: (k, v) => void all.set(k, v), drop: (k) => void all.delete(k) }; };
describe('staying connected', () => {
  it('keeps the key for its hour, only for the same login', () => {
    const b = box();
    keep('ana', 'k1', 1000, b);
    expect(kept('ana', 1000 + LASTS - 1, b)).toBe('k1');
    expect(hasKey(2000, b)).toBe(true);
    expect(kept('bia', 2000, b)).toBe('');
    expect(b.all.size).toBe(0);
    keep('ana', 'k2', 1000, b);
    expect(kept('ana', 1000 + LASTS, b)).toBe('');
    expect(b.all.size).toBe(0);
  });
  it('a broken note or a clock that went back asks again', () => {
    const b = box();
    b.set('drive-key', '{');
    expect(kept('ana', 1, b)).toBe('');
    keep('ana', 'k', 10 * LASTS, b);
    expect(kept('ana', 1, b)).toBe('');
  });
  it('logout leaves nothing', () => {
    const b = box();
    keep('ana', 'k', 1, b); keepPlace('ana', 'G1', b);
    expect(lastPlace('ana', b)).toBe('G1');
    expect(lastPlace('bia', b)).toBe('');
    forget(b);
    expect(b.all.size).toBe(0);
  });
});
