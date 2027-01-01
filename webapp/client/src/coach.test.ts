import { describe, expect, it, vi } from 'vitest';
import { GUIDES, words } from './coach';
import type { Store } from './store';

// The guides only need to know where they are, and there is no browser here.
vi.mock('./router', () => ({ go: () => {}, usePath: () => '/' }));

const W = [{ id: 'main', name: 'Main', currency: 'BRL', main: true }, { id: 'n', name: 'Nubank', currency: 'BRL' }];
const store = (txs: object[], plan: object, more: object = {}, wallets = W) => ({ data: { txs, cards: [], wallets, budgets: {} }, month: '2027-01', plan, places: [], me: { id: 'me' }, real: null, manages: true, ...more }) as unknown as Store;
const group = { real: { place: { kind: 'group' }, people: [{ id: 'me', owner: true }] }, places: [{ kind: 'personal' }, { kind: 'group' }] }, personal = { real: { place: { kind: 'personal' }, people: [] }, join: () => {}, own: true };
describe('guides', () => {
  it('says click with a mouse and tap on a touch screen', () => {
    expect(words('Tap + to continue. A tap does it.', true)).toBe('Click + to continue. A click does it.');
    expect(words('Tap + to continue.', false)).toBe('Tap + to continue.');
  });
  it('a guide with a window can always go back to its button, and only then', () => {
    for (const s of [store([], { allocations: [], budget: 0 }), store([{ repeats: true, cents: 5, date: '2027-01-02' }], { allocations: [{}], budget: 5 }), store([], { allocations: [] }, group), store([], { allocations: [] }, personal, W.slice(0, 1))]) for (const g of GUIDES) {
      const steps = g.steps(s);
      expect(new Set(steps.map((x) => x.id)).size).toBe(steps.length);
      if (steps.some((x) => x.layer)) { expect(g.saved).toBeDefined(); expect(steps.findIndex((x) => x.id === 'add')).toBeGreaterThanOrEqual(0); expect(steps.at(-1)!.layer).toBeUndefined(); }
    }
  });
  it('offers a guide only where it has something to show', () => {
    const list = (s: Store) => GUIDES.filter((g) => !g.show || g.show(s)).map((g) => g.id), hidden = (s: Store) => GUIDES.map((g) => g.id).filter((id) => !list(s).includes(id));
    expect([hidden(store([], {})), hidden(store([], {}, group)), hidden(store([], {}, personal))]).toEqual([['familyGroup', 'yourData'], [], []]);
  });
  it('all wallets needs a second wallet, and a card asks for its account only then', () => {
    const ids = (id: string, s: Store) => GUIDES.find((g) => g.id === id)!.steps(s).map((x) => x.id), one = store([], {}, {}, W.slice(0, 1)), two = store([], {});
    expect([ids('allWallets', one), ids('allWallets', two).length]).toEqual([['open', 'new'], 7]);
    expect([ids('creditCard', one).includes('account'), ids('creditCard', two).includes('account'), ids('dashboardTour', one).includes('switcher')]).toEqual([false, true, false]);
  });
});
