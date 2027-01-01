import { describe, expect, it } from 'vitest';
import { DriveError } from './drive';
import { connected, forget, hasKey, keep, keepPlace, kept, lastPlace, LASTS, quietKey, renewing, type Kept } from './key';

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

describe('staying connected for weeks', () => {
  const ana = { id: 'ana', email: 'a@e.com', connect: true };
  const setup = (...answers: [number, object?][]) => { const b = box(), sent: string[] = []; b.set('drive-lock', 'ana LOCKED'); return { b, sent, ask: (async (_u: string, i: RequestInit) => { sent.push(JSON.parse(i.body as string).locked); const [status, body] = answers.shift()!; return new Response(JSON.stringify(body ?? {}), { status }); }) as unknown as typeof fetch }; };
  it('asks the server for the next hour, once for everyone who waits, and keeps it', async () => {
    const { b, sent, ask } = setup([200, { key: 'k2', seconds: 3599 }]);
    expect([connected(ana, b), connected({ ...ana, id: 'bia' }, b), connected({ ...ana, connect: false }, b), hasKey(1, b)]).toEqual([true, false, false, true]);
    expect(await Promise.all([quietKey(ana, b, ask), quietKey(ana, b, ask)])).toEqual(['k2', 'k2']);
    expect(await quietKey(ana, b, ask)).toBe('k2');
    expect(sent).toEqual(['LOCKED']);
  });
  it('an ended connection asks for Google’s window. No answer only tries again later', async () => {
    const { b, ask } = setup([503], [410]);
    await expect(quietKey(ana, b, ask)).rejects.toMatchObject({ why: 'network' });
    expect(connected(ana, b)).toBe(true);
    expect(await quietKey(ana, b, ask)).toBe('');
    expect(connected(ana, b)).toBe(false);
    b.set('drive-lock', 'ana X'); forget(b); expect(b.all.size).toBe(0);
  });
  it('saving goes on when the hour is over, and when Google ends a key early', async () => {
    const { b, ask } = setup([200, { key: 'k2', seconds: 3599 }], [200, { key: 'k3', seconds: 3599 }], [410]), used: string[] = [], bad = new Set(['k2']);
    const r = renewing({ put: async (_d, _s, _b, k) => { used.push(k); if (bad.has(k)) throw new DriveError('sign_in'); }, texts: async () => [] }, ana, b, ask);
    await r.put('d', 1, '', 'old');
    expect(used).toEqual(['k2', 'k3']);
    bad.add('k3');
    await expect(r.put('d', 2, '', 'old')).rejects.toMatchObject({ why: 'sign_in' });
  });
});
