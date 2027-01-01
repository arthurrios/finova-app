import { describe, expect, it, vi } from 'vitest';
import { GUIDES, words } from './coach';
import type { Store } from './store';

// The guides only need to know where they are, and there is no browser here.
vi.mock('./router', () => ({ go: () => {}, usePath: () => '/' }));

const store = (txs: object[], plan: object) => ({ data: { txs, cards: [] }, month: '2027-01', plan }) as unknown as Store;
describe('guides', () => {
  it('says click with a mouse and tap on a touch screen', () => {
    expect(words('Tap + to continue. A tap does it.', true)).toBe('Click + to continue. A click does it.');
    expect(words('Tap + to continue.', false)).toBe('Tap + to continue.');
  });
  it('a guide with a window can always go back to its button, and only then', () => {
    for (const s of [store([], { allocations: [], budget: 0 }), store([{ repeats: true, cents: 5, date: '2027-01-02' }], { allocations: [{}], budget: 5 })]) for (const g of GUIDES) {
      const steps = g.steps(s);
      expect(new Set(steps.map((x) => x.id)).size).toBe(steps.length);
      if (steps.some((x) => x.layer)) { expect(g.saved).toBeDefined(); expect(steps.findIndex((x) => x.id === 'add')).toBeGreaterThanOrEqual(0); expect(steps.at(-1)!.layer).toBeUndefined(); }
    }
  });
});
