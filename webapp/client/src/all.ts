// "All wallets": every wallet together, seen as if it were one. It makes a second set of data in which each row belongs to
// the main wallet, so the same rules (ledger, listed, plan) give the numbers. Nothing here is stored.
// The rules, for iPhone, web and Android: all-wallets/rules.md of the project.
import { addMonths, monthOf, type Data, type Month, type Purse, type Tx } from './model';
import { digits } from './real';

export const ALL = 'all';

/** What one currency's budget plans for a month: the month's own row, or the last one that goes on. */
function planned(p: Purse, m: Month) {
  const own = new Map<string, number>(), on = new Map<string, { month: Month; cents: number }>();
  for (const x of p.plans) {
    if (x.month === m && !x.on) own.set(x.cat, x.cents);
    if (x.on && x.month <= m && x.month >= (on.get(x.cat)?.month ?? '')) on.set(x.cat, x);
  }
  const all = new Map([...[...on].map(([cat, x]) => [cat, x.cents] as const), ...own]), set = Object.keys(p.budgets).filter((k) => k <= m).sort().at(-1);
  return { budget: set ? p.budgets[set] : 0, cats: [...all].filter(([, c]) => c > 0) };
}

/** `skip`: wallets that the person left out. A list of what is out, so a new wallet counts from its first day. */
export function allWallets(data: Data, today: string, skip: ReadonlySet<string> = new Set()): { data: Data; /** Currencies without a rate: in no sum. */ leftOut: string[]; /** Some sums hold converted money. */ about: boolean } {
  const main = data.wallets.find((w) => w.main)!, rate = (cur: string) => (cur === main.currency ? 1 : data.rates[cur] ?? 0);
  // Parts of a cent stay until the sum is made, so the rows always add up to the total.
  const into = (cents: number, cur: string) => (cur === main.currency ? cents : (cents / 10 ** digits(cur)) * rate(cur) * 10 ** digits(main.currency));
  const open = new Map(data.wallets.map((w) => [w.id, w])), chosen = data.wallets.filter((w) => !skip.has(w.id)), used = chosen.filter((w) => rate(w.currency)), leftOut = new Set(chosen.filter((w) => !rate(w.currency)).map((w) => w.currency));
  const moves = new Map<string, Tx[]>();
  for (const t of data.txs) if (t.move) moves.set(t.move, [...(moves.get(t.move) ?? []), t]);

  const txs = data.txs.flatMap((t): Tx[] => {
    const w = open.get(t.wallet);
    if (!w || skip.has(w.id) || !rate(w.currency)) return [];
    const { sent: _sent, ...rest } = t, far = w.currency !== main.currency;
    const row: Tx = { ...rest, wallet: main.id, at: w.name, cents: into(t.cents, w.currency), ...(far ? { was: { cents: t.cents, cur: w.currency } } : {}), ...(far && t.purchase ? { purchase: { ...t.purchase, cents: into(t.purchase.cents, w.currency) } } : {}) };
    const pair = t.move ? moves.get(t.move)! : [], other = pair.find((x) => x !== t);
    if (!other) return [row];
    if (pair.some((x) => x.unlisted === 'leg')) return [{ ...row, unlisted: 'leg' }];
    const [from, to] = t.cents < 0 ? [t, other] : [other, t], seen = rate(open.get(from.wallet)!.currency) && !skip.has(from.wallet);
    if (t === to && seen) return [{ ...row, unlisted: 'leg' }];
    return [{ ...row, title: `${open.get(from.wallet)!.name} → ${open.get(to.wallet)!.name}`, at: undefined, joined: true }];
  });

  const none = skip.has(main.id), budgets = none ? {} : { ...data.budgets }, allocations = none ? {} : { ...data.allocations };
  // Wallets of one currency share a budget, so it counts while one of them does.
  const shares = (cur: string) => { const all = data.wallets.filter((w) => !w.main && w.currency === cur); return !all.length || all.some((w) => !skip.has(w.id)); }, purses = (data.purses ?? []).filter((p) => shares(p.currency));
  const closed = (data.closed ?? []).filter((t) => rate(t.was!.cur) && shares(t.was!.cur)).map((t) => ({ ...t, wallet: main.id, cents: into(t.was!.cents, t.was!.cur) }));
  for (const p of purses) {
    if (!rate(p.currency)) { leftOut.add(p.currency); continue; }
    const first = [...Object.keys(p.budgets), ...p.plans.map((x) => x.month)].sort()[0], now = monthOf(today);
    for (let m = first; m && m <= addMonths(now > first ? now : first, 36); m = addMonths(m, 1)) {
      const { budget, cats } = planned(p, m);
      if (budget) budgets[m] = (budgets[m] ?? 0) + into(budget, p.currency);
      if (cats.length) { allocations[m] = { ...allocations[m] }; for (const [cat, c] of cats) allocations[m][cat] = (allocations[m][cat] ?? 0) + into(c, p.currency); }
    }
  }
  return {
    data: { ...data, txs, closed, budgets, allocations, about: {}, purses: undefined, wallets: [{ ...main, opening: used.reduce((a, w) => a + into(w.opening, w.currency), 0) }] },
    leftOut: [...leftOut], about: used.some((w) => w.currency !== main.currency) || purses.some((p) => p.currency !== main.currency && rate(p.currency)),
  };
}
