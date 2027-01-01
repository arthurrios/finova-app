import { describe, expect, it } from 'vitest';
import { fill, follows, percents, read, setPercent, text } from './presets';
import type { Slot } from './split';

// "presets" of sample.json, the numbers that the three apps share.
const CASES: { name: string; accounts: { id: string; currency: string; rate_micros?: number }[]; choice: string; total: number; parts: number[] }[] = [{"name": "don't split", "accounts": [{"id": "main", "currency": "BRL"}, {"id": "nubank", "currency": "BRL"}, {"id": "bradesco", "currency": "BRL"}], "choice": "", "total": 100000, "parts": [0, 0, 0]},
  {"name": "all in one wallet", "accounts": [{"id": "main", "currency": "BRL"}, {"id": "nubank", "currency": "BRL"}, {"id": "bradesco", "currency": "BRL"}], "choice": "one:nubank", "total": 100000, "parts": [0, 100000, 0]},
  {"name": "equal, one cent over", "accounts": [{"id": "main", "currency": "BRL"}, {"id": "nubank", "currency": "BRL"}, {"id": "bradesco", "currency": "BRL"}], "choice": "equal", "total": 100000, "parts": [33334, 33333, 33333]},
  {"name": "equal, two cents over", "accounts": [{"id": "main", "currency": "BRL"}, {"id": "nubank", "currency": "BRL"}, {"id": "bradesco", "currency": "BRL"}], "choice": "equal", "total": 100001, "parts": [33334, 33334, 33333]},
  {"name": "percent, one cent over", "accounts": [{"id": "main", "currency": "BRL"}, {"id": "nubank", "currency": "BRL"}, {"id": "bradesco", "currency": "BRL"}], "choice": "percent:bradesco=20,main=50,nubank=30", "total": 100001, "parts": [50001, 30000, 20000]},
  {"name": "percent under 100", "accounts": [{"id": "main", "currency": "BRL"}, {"id": "nubank", "currency": "BRL"}, {"id": "bradesco", "currency": "BRL"}], "choice": "percent:main=50,nubank=30", "total": 100000, "parts": [50000, 30000, 0]},
  {"name": "percent of a wallet that is gone", "accounts": [{"id": "main", "currency": "BRL"}, {"id": "nubank", "currency": "BRL"}, {"id": "bradesco", "currency": "BRL"}], "choice": "percent:gone=40,nubank=60", "total": 100000, "parts": [0, 60000, 0]},
  {"name": "equal with a US$ wallet, its part in US$ cents", "accounts": [{"id": "main", "currency": "BRL"}, {"id": "wise", "currency": "USD", "rate_micros": 5400000}], "choice": "equal", "total": 100000, "parts": [50001, 9259]},
  {"name": "equal with a US$ wallet and no rate", "accounts": [{"id": "main", "currency": "BRL"}, {"id": "wise", "currency": "USD"}], "choice": "equal", "total": 100000, "parts": [50000, 0]}];
const slot = (id: string, rate = 1, wallets = [id]): Slot => ({ key: id === 'main' ? 'main' : `wallet:${id}`, name: id, currency: '', wallets, cents: 0, used: 0, rate, color: '' });
describe('ready-made splits', () => {
  for (const c of CASES) it(c.name, () => expect(fill(read(c.choice, c.accounts.map((a) => a.id)), c.accounts.map((a) => slot(a.id, a.currency === 'BRL' ? 1 : (a.rate_micros ?? 0) / 1e6)), c.total)).toEqual(c.parts));
  const S = [slot('main'), slot('n'), slot('b')];
  it('knows a split that nobody moved, also when a wallet is newer', () => {
    expect([follows({ kind: 'equal' }, S, [33334, 33333, 33333], 100000), follows({ kind: 'equal' }, S, [50000, 50000, 0], 100000), follows({ kind: 'equal' }, S, [60000, 40000, 0], 100000)]).toEqual([true, true, false]);
    expect(follows({ kind: 'equal' }, S, [0, 100000, 0], 100000)).toBe(false);
  });
  it('reads only what it understands, and a shared plan gets every share of its wallets', () => {
    expect(['one:gone', 'percent:main=70,n=40', 'percent:main=x', 'later'].map((t) => read(t, ['main', 'n']).kind)).toEqual(['none', 'none', 'none', 'none']);
    expect(text(read('percent:n=40,main=60', []))).toBe('percent:main=60,n=40');
    expect(fill({ kind: 'equal' }, [slot('main'), slot('s', 1, ['n', 'b'])], 90000)).toEqual([30000, 60000]);
  });
  it('percentages start from the parts and stay within 100', () => {
    expect(percents(S, [60000, 30000, 0], 100000)).toEqual({ main: 60, n: 30, b: 0 });
    expect(percents(S, [33334, 33333, 33333], 100000)).toEqual({ main: 34, n: 33, b: 33 });
    expect(percents(S, [0, 0, 0], 0)).toEqual({ main: 34, n: 33, b: 33 });
    expect(setPercent({ main: 60, n: 30 }, S[2], 50)).toEqual({ main: 60, n: 30, b: 10 });
  });
});
