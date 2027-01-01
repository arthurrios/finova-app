// "All wallets": every wallet together, seen as if it were one. It makes a second set of data in which each row belongs to
// the main wallet, so the same rules (ledger, listed, plan) give the numbers. Nothing here is stored.
// The rules, for iPhone, web and Android: all-wallets/rules.md of the project.
import { addMonths, budgetMonth, monthOf, type Data, type Month, type Purse, type Tx, type View } from './model';
import { digits } from './real';

/** What one plan holds for a month: the month's own row, or the last one that goes on. */
export function planned(p: Purse | undefined, m: Month): { budget: number; cats: Map<string, number> } {
  const own = new Map<string, number>(), on = new Map<string, { month: Month; cents: number }>();
  for (const x of p?.plans ?? []) {
    if (x.month === m && !x.on) own.set(x.cat, x.cents);
    if (x.on && x.month <= m && x.month >= (on.get(x.cat)?.month ?? '')) on.set(x.cat, x);
  }
  const all = new Map([...[...on].map(([cat, x]) => [cat, x.cents] as const), ...own]), set = Object.keys(p?.budgets ?? {}).filter((k) => k <= m).sort().at(-1);
  return { budget: set ? p!.budgets[set] : 0, cats: new Map([...all].filter(([, c]) => c > 0)) };
}

/** One part of the whole: Main's, a wallet's own, or the plan that the wallets of a currency share. Money in `currency`. */
export interface Part { kind: 'main' | 'own' | 'shared'; currency: string; /** Who spends from it: wallet ids. Empty: only archived wallets did. */ wallets: string[]; budget: number; cats: Map<string, number> }

/**
 * Every plan that counts in a month. A wallet follows its own plan when it has any amount that month, and the one of its
 * currency when not. Archived wallets have no id here: what they spent is in the shared plan of their currency.
 */
export function partsOf(data: Data, m: Month): Part[] {
  const main = data.wallets.find((w) => w.main)!, others = data.wallets.filter((w) => !w.main), of = (p: Purse | undefined) => planned(p, m), some = (x: { budget: number; cats: Map<string, number> }) => x.budget > 0 || x.cats.size > 0;
  const out: Part[] = [{ kind: 'main', currency: main.currency, wallets: [main.id], budget: data.budgets[m] ?? 0, cats: new Map(Object.entries(data.allocations[m] ?? {})) }], alone = new Set<string>();
  for (const p of data.purses ?? []) {
    if (!p.wallet) continue;
    const x = of(p), here = others.some((w) => w.id === p.wallet);
    // An archived wallet keeps its plan only for a month in which it spent something.
    if (!some(x) || !(here || data.closed?.some((t) => t.wallet === p.wallet && budgetMonth(t) === m))) continue;
    alone.add(p.wallet);
    out.push({ kind: 'own', currency: p.currency, wallets: here ? [p.wallet] : [], ...x });
  }
  for (const p of data.purses ?? []) {
    if (p.wallet || p.total || p.view) continue;
    const all = others.filter((w) => w.currency === p.currency), follow = all.filter((w) => !alone.has(w.id)), x = of(p);
    if (some(x) && (follow.length || !all.length)) out.push({ kind: 'shared', currency: p.currency, wallets: follow.map((w) => w.id), ...x });
  }
  return out;
}

/**
 * `skip`: wallets that the person left out. A list of what is out, so a new wallet counts from its first day.
 * `view`: one of the person's own views, with everything outside it in `skip`. Its total is only about its own wallets, and an archived wallet's spending is in it only when the view names that wallet.
 */
export function allWallets(data: Data, today: string, skip: ReadonlySet<string> = new Set(), view?: View): { data: Data; /** Currencies without a rate: in no sum. */ leftOut: string[]; /** Some sums hold converted money. */ about: boolean; /** What the total has beyond the parts, by month: for the limit ("") and by category. */ loose: Record<Month, Map<string, number>> } {
  const main = data.wallets.find((w) => w.main)!, rate = (cur: string) => (cur === main.currency ? 1 : data.rates[cur] ?? 0);
  // Parts of a cent stay until the sum is made, so the rows always add up to the total.
  const into = (cents: number, cur: string) => (cur === main.currency ? cents : (cents / 10 ** digits(cur)) * rate(cur) * 10 ** digits(main.currency));
  const open = new Map(data.wallets.map((w) => [w.id, w])), chosen = data.wallets.filter((w) => !skip.has(w.id)), used = chosen.filter((w) => rate(w.currency)), leftOut = new Set(chosen.filter((w) => !rate(w.currency)).map((w) => w.currency));
  const moves = new Map<string, Tx[]>();
  for (const t of data.txs) if (t.move) moves.set(t.move, [...(moves.get(t.move) ?? []), t]);

  const shown = (id: string) => { const w = open.get(id); return !!w && !skip.has(id) && !!rate(w.currency); }, away = new Map<string, number>(), income = new Map(data.txs.filter((t) => t.sent).map((t) => [t.id, t]));
  for (const t of data.txs) if (t.partOf && t.move && !moves.get(t.move)!.some((x) => x !== t && shown(x.wallet))) away.set(t.partOf, (away.get(t.partOf) ?? 0) - t.cents);

  const txs = data.txs.flatMap((t): Tx[] => {
    const w = open.get(t.wallet);
    if (!w || skip.has(w.id) || !rate(w.currency)) return [];
    const { sent: _sent, ...rest } = t, far = w.currency !== main.currency;
    const row: Tx = { ...rest, ...(away.has(t.id) ? { sent: away.get(t.id) } : {}), wallet: main.id, at: w.name, cents: into(t.cents, w.currency), ...(far ? { was: { cents: t.cents, cur: w.currency } } : {}), ...(far && t.purchase ? { purchase: { ...t.purchase, cents: into(t.purchase.cents, w.currency) } } : {}) };
    const pair = t.move ? moves.get(t.move)! : [], other = pair.find((x) => x !== t);
    if (!other) return [row];
    const leg = pair.find((x) => x.unlisted === 'leg');
    if (leg) {
      // A part of a split income. Without the main wallet the income itself is not here, so the part stands for it.
      const whole = leg !== t && !shown(main.id) ? income.get(leg.partOf ?? '') : undefined;
      return [whole ? { ...row, title: whole.title, cat: whole.cat, transfer: undefined } : { ...row, unlisted: 'leg' }];
    }
    const [from, to] = t.cents < 0 ? [t, other] : [other, t], seen = rate(open.get(from.wallet)!.currency) && !skip.has(from.wallet);
    if (t === to && seen) return [{ ...row, unlisted: 'leg' }];
    return [{ ...row, title: `${open.get(from.wallet)!.name} → ${open.get(to.wallet)!.name}`, at: undefined, joined: true }];
  });

  const own = new Set((data.purses ?? []).flatMap((p) => p.wallet ?? [])), purses = data.purses ?? [], total = purses.find((p) => (view ? p.view === view.id : p.total));
  // A plan that only archived wallets used is part of everything, and of no view.
  const counts = (p: Part) => (!p.wallets.length && !view) || p.wallets.some((id) => !skip.has(id));
  const gone = (cur: string) => { const all = data.wallets.filter((w) => !w.main && w.currency === cur); return (view || all.length > 0) && all.every((w) => skip.has(w.id)); };
  for (const p of purses) if (!rate(p.currency) && !(p.wallet ? skip.has(p.wallet) : gone(p.currency))) leftOut.add(p.currency);
  const closed = (data.closed ?? []).filter((t) => rate(t.was!.cur) && (view ? view.accounts.includes(t.wallet) : own.has(t.wallet) || !gone(t.was!.cur))).map((t) => ({ ...t, wallet: main.id, cents: into(t.was!.cents, t.was!.cur) }));

  const budgets: Data['budgets'] = {}, allocations: Data['allocations'] = {}, loose: Record<Month, Map<string, number>> = {};
  const months = [...Object.keys(data.budgets), ...Object.keys(data.allocations), ...purses.flatMap((p) => [...Object.keys(p.budgets), ...p.plans.map((x) => x.month)])].sort(), first = months[0], now = monthOf(today), far = addMonths(now > first ? now : first ?? now, 36), end = (months.at(-1) ?? '') > far ? months.at(-1)! : far;
  for (let m = first; m && m <= end; m = addMonths(m, 1)) {
    // The limit is the line "". Parts first: everyone's, and those of the wallets that are shown.
    const every = new Map<string, number>(), seen = new Map<string, number>(), add = (to: Map<string, number>, k: string, c: number) => to.set(k, (to.get(k) ?? 0) + c);
    for (const p of partsOf(data, m)) {
      if (!rate(p.currency)) continue;
      for (const [k, c] of [['', p.budget] as const, ...p.cats]) { if (k === '' && !c) continue; add(every, k, into(c, p.currency)); if (counts(p)) add(seen, k, into(c, p.currency)); }
    }
    // A typed total is never under its parts. What it has more belongs to no wallet yet, so it stays when one is left out.
    const typed = planned(total, m);
    for (const [k, c] of [['', typed.budget] as const, ...typed.cats]) { const more = c - ((view ? seen : every).get(k) ?? 0); if (c > 0 && more > 0.5) { add(seen, k, more); (loose[m] ??= new Map()).set(k, more); } }
    for (const [k, c] of seen) if (k === '') budgets[m] = c; else (allocations[m] ??= {})[k] = c;
  }
  return {
    data: { ...data, txs, early: data.early?.filter((t) => shown(t.wallet)).map((t) => ({ ...t, wallet: main.id, at: open.get(t.wallet)!.name, cents: into(t.cents, open.get(t.wallet)!.currency) })), closed, budgets, allocations, about: {}, purses: undefined, wallets: [{ ...main, opening: used.reduce((a, w) => a + into(w.opening, w.currency), 0) }] },
    leftOut: [...leftOut], loose, about: used.some((w) => w.currency !== main.currency) || purses.some((p) => p.currency !== main.currency && !!rate(p.currency) && (p.wallet ? !skip.has(p.wallet) : !gone(p.currency))),
  };
}
