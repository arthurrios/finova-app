// What the app knows while it is open: made-up data, kept only in this tab, or the person's real data,
// kept only in memory. Real data that began on the web can be changed: each change also goes to Google Drive.
import { createContext, useCallback, useContext, useEffect, useMemo, useRef, useState, useSyncExternalStore, type ReactNode } from 'react';
import { addMonths, dayIn, dayOf, ledger, listed, monthOf, plan, split, statements, type Card, type Data, type Month, type Tx, type View } from './model';
import type { Opened, Place } from './door';
import { digits, realData } from './real';
import { sample, todayIso } from './sample';
import { Refused, type Saving } from './save';
import type { Invite } from './invite';
import * as write from './write';
import { firstOpen, moveTo, withOwners, without } from './accounts';
import { allWallets } from './all';
import { MAIN, putPlan, type PlanSet } from './split';
import { accountsAfter, shownViews, walletsOf } from './views';

export interface Me { id?: string; name: string; email: string; features: string[]; /** The server can keep this person connected to Google Drive for weeks. */ connect?: boolean }
export type Layer =
  | { kind: 'tx'; edit?: Tx; cat?: string } | { kind: 'details'; id: string } | { kind: 'allocation'; cat?: string }
  | { kind: 'allocationDetails'; cat: string } | { kind: 'split'; month?: Month; cat?: string } | { kind: 'part'; wallet: string; cat?: string } | { kind: 'wallet'; id?: string } | { kind: 'invite' } | { kind: 'choose' } | { kind: 'view'; id?: string; /** Ticked at the start. */ accounts?: string[] } | { kind: 'card' } | { kind: 'account'; card: string } | { kind: 'pay'; id: string } | { kind: 'transfer' } | { kind: 'new' };
export interface NewTx { title: string; cat: string; cents: number; date: string; card?: string; mode: 'once' | 'monthly' | 'installments'; parts: number; wallet: string }

const KEY = 'nituva-test-data-1';
const HORIZON = 6;

function load(today: string): Data {
  try {
    const saved = JSON.parse(sessionStorage.getItem(KEY) ?? 'null') as { today: string; data: Data } | null;
    if (saved?.today === today) return saved.data;
  } catch { /* a broken copy is thrown away */ }
  return sample(today);
}

export interface Source { real: Opened | null; /** Back to the first page: to read again, or to close and disconnect this browser. Missing when the person only has made-up data. */ leave?: (close: boolean) => void; /** Personal and the family groups, when there is more than one to see. */ places?: Place[]; goTo?: (p: Place) => void; /** Opens the page of an invite link. Missing when this person may not join on the web. */ join?: (i: Invite) => void }
const QUIET: Saving = { state: 'saved' };
const never = () => () => {};
const EDITS = ['tx', 'allocation', 'split', 'part', 'card', 'account', 'pay', 'transfer', 'wallet', 'invite', 'new'];

function useStoreValue(me: Me, source: Source) {
  const real = source.real, saver = real?.saver;
  /** Made-up data, and real data that began on the web. */
  const can = !real || !!saver;
  const [today] = useState(todayIso);
  const [data, setData] = useState(() => real?.data ?? load(today));
  const latest = useRef(data);
  const [month, setMonth] = useState<Month>(monthOf(today));
  const [layer, show] = useState<Layer | null>(null);
  const setLayer = useCallback((l: Layer | null) => { if (can || !l || !EDITS.includes(l.kind)) show(l); }, [can]);
  const [toast, setToast] = useState<{ text: string; undo?: () => void } | null>(null);
  // Which wallets are on the screen is remembered on this computer only, for Personal and each group.
  const viewKey = `view-${!real ? 'sample' : real.place.kind === 'group' ? real.place.record.group : real.place.space.id}`;
  const [chosen, chooseView] = useState(() => localStorage.getItem(viewKey) ?? 'main');
  const setView = useCallback((v: string) => { localStorage.setItem(viewKey, v); chooseView(v); hold(null); }, [viewKey]);
  /** Where the last new transaction went. Only on this computer, for this space. */
  const lastWallet = useCallback(() => localStorage.getItem(`${viewKey}-last`), [viewKey]);
  // While a guide runs: what it is about. Never saved, and the person's own choice is back at the end.
  const [held, hold] = useState<'main' | 'all' | null>(null), view = held ?? chosen;
  // The choice for Personal is saved with the data. In a group it stays on this computer: a group's data is for everyone in it.
  const shared = can && real?.place.kind !== 'group';
  const [local, chooseSkip] = useState<string[]>(() => { try { const v = JSON.parse(localStorage.getItem(`${viewKey}-skip`) ?? '[]') as unknown; return Array.isArray(v) ? v.filter((x): x is string => typeof x === 'string') : []; } catch { return []; } });
  const keepSkip = useCallback((v: string[]) => { localStorage.setItem(`${viewKey}-skip`, JSON.stringify(v)); chooseSkip(v); }, [viewKey]);
  const [localPreset, choosePreset] = useState(() => localStorage.getItem(`${viewKey}-split`) ?? '');
  const keepPreset = useCallback((v: string) => { localStorage.setItem(`${viewKey}-split`, v); choosePreset(v); }, [viewKey]);
  // Own views too: in a group they stay on this computer.
  const [localViews, chooseViews] = useState<View[]>(() => { try { const v = JSON.parse(localStorage.getItem(`${viewKey}-views`) ?? '[]') as unknown; return Array.isArray(v) ? (v as View[]).filter((x) => typeof x?.id === 'string' && typeof x.name === 'string' && Array.isArray(x.accounts)) : []; } catch { return []; } });
  const keepViews = useCallback((v: View[]) => { localStorage.setItem(`${viewKey}-views`, JSON.stringify(v)); chooseViews(v); }, [viewKey]);
  const saved = shared ? data.views : localViews;
  const skip = useMemo(() => (shared ? data.out ?? [] : local), [shared, data.out, local]);
  const [hide, setHide] = useState(() => localStorage.getItem('hide') === '1');
  const [theme, setTheme] = useState(() => localStorage.getItem('theme') ?? 'system');

  useEffect(() => { if (!real) sessionStorage.setItem(KEY, JSON.stringify({ today, data })); }, [today, data, real]);
  useEffect(() => { localStorage.setItem('hide', hide ? '1' : '0'); }, [hide]);
  useEffect(() => { localStorage.setItem('theme', theme); }, [theme]);
  useEffect(() => {
    if (!toast) return;
    const t = setTimeout(() => setToast(null), 6000);
    return () => clearTimeout(t);
  }, [toast]);

  const saving = useSyncExternalStore(saver?.listen ?? never, () => saver?.status ?? QUIET);
  /** Every change goes through here, so every change can be undone. `rows`: the same change for real data. */
  const change = useCallback((text: string, edit: (d: Data) => Data, rows: (g: write.Ground) => write.Change[]) => {
    const put = (d: Data) => { latest.current = d; setData(d); };
    if (real) {
      if (!saver) return;
      const keys = new Map(real.categories.map((c) => [c.name, c.key]));
      const redo = () => put(realData(saver.tables, real.currency, saver.member?.group).data);
      let back: write.Change[];
      try { back = saver.apply(rows({ tables: saver.tables, space: saver.space, group: saver.member?.group, today, keyOf: (c) => keys.get(c) ?? 'miscellaneous' })); } catch (e) {
        if (!(e instanceof Refused)) throw e;
        return setToast({ text: 'The owner of this group has not turned this on for you.' });
      }
      redo();
      setToast(back.length ? { text, undo: () => { saver.apply(back); redo(); setToast(null); } } : null);
      return;
    }
    const before = latest.current;
    put(withOwners(edit(before)));
    setToast({ text, undo: () => { put(before); setToast(null); } });
  }, [real, saver, today]);

  const derived = useMemo(() => {
    // A view that is gone opens as "All wallets".
    const main = data.wallets.find((w) => w.main)!, all = view !== 'main' && data.wallets.length > 1, views = shownViews(data, saved ?? []), mine = (all && views.find((v) => v.id === view)) || null, out = new Set(data.wallets.filter((w) => skip.includes(w.id)).map((w) => w.id)), skipped = out.size < data.wallets.length ? out : new Set<string>(), inside = mine && walletsOf(data, mine), outside = inside ? new Set(data.wallets.filter((w) => !inside.includes(w)).map((w) => w.id)) : skipped, sum = all ? allWallets(data, today, outside, mine ?? undefined) : null, seen = sum?.data ?? data;
    return { main, /** The person's own views. */ views, /** The one that is open. */ view: mine, /** Wallets that the open view does not add up. */ outside, /** Every wallet together is open. Its plan is a sum, so it is changed in the wallet it came from. */ all, /** What the screens read: the main wallet, or all of them as one. */ seen, /** Wallets that the person took out of "All wallets". */ skipped, leftOut: sum?.leftOut ?? [], /** What the total has beyond the parts. */ loose: sum?.loose ?? {}, about: !!sum?.about, start: seen.wallets.find((w) => w.main)!.opening,
      /** What moves the balance. */ rows: ledger(seen, main.id, today), /** What the lists show. */ list: listed(seen, main.id, today), statements: statements(data, today) };
  }, [data, today, view, skip, saved]);
  const monthPlan = useMemo(() => plan(derived.seen, month, derived.main.id), [derived.seen, month, derived.main.id]);

  const first = monthOf(today);
  const actions = useMemo(() => ({
    addTx(n: NewTx) {
      const series = n.mode === 'once' ? undefined : crypto.randomUUID();
      const base = { title: n.title, cat: n.cat, wallet: n.wallet, card: n.card, series };
      const at = (k: number) => dayIn(addMonths(monthOf(n.date), k), dayOf(n.date));
      const rows: Tx[] = [];
      if (n.mode === 'installments') {
        split(Math.abs(n.cents), n.parts).forEach((c, k) => rows.push({ ...base, id: crypto.randomUUID(), date: at(k), cents: n.cents < 0 ? -c : c, installment: [k + 1, n.parts] }));
      } else {
        const last = n.mode === 'monthly' ? addMonths(first, HORIZON) : monthOf(n.date);
        for (let k = 0; addMonths(monthOf(n.date), k) <= last || k === 0; k++) rows.push({ ...base, id: crypto.randomUUID(), date: at(k), cents: n.cents, ...(n.mode === 'monthly' ? { repeats: true } : {}) });
      }
      localStorage.setItem(`${viewKey}-last`, n.wallet);
      const wallets = latest.current.wallets, to = wallets.length > 1 && wallets.find((w) => w.id === n.wallet);
      change(`“${n.title}” was added${to ? ` to ${to.name}` : ''}`, (d) => ({ ...d, txs: [...d.txs, ...rows] }), (g) => write.addTx(g, n));
    },
    editTx(id: string, to: Partial<Tx>) { change('Saved', (d) => ({ ...d, txs: d.txs.map((t) => (t.id === id ? { ...t, ...to } : t)) }), (g) => write.editTx(g, id, to)); },
    /** `stop`: this and all later months of a repeat. */
    deleteTxs(ids: string[], text: string, stop = false) { const gone = new Set(ids); change(text, (d) => ({ ...d, txs: d.txs.filter((t) => !gone.has(t.id)) }), (g) => write.deleteTxs(g, ids, stop)); },
    setCategory(ids: string[], cat: string) { const some = new Set(ids); change(`Moved to ${cat}`, (d) => ({ ...d, txs: d.txs.map((t) => (some.has(t.id) ? { ...t, cat } : t)) }), (g) => write.setCategory(g, ids, cat)); },
    setAllocation(m: Month, cat: string, cents: number | null, later: boolean) {
      change(cents == null ? `${cat} was removed from the plan` : 'Saved', (d) => {
        const allocations = { ...d.allocations };
        for (const k of Object.keys(allocations)) {
          if (k !== m && !(later && k > m)) continue;
          const { [cat]: _old, ...rest } = allocations[k];
          allocations[k] = cents == null ? rest : { ...rest, [cat]: cents };
        }
        return { ...d, allocations };
      }, (g) => write.setAllocation(g, m, cat, cents, later));
    },
    setBudget(m: Month, cents: number) { change('Saved', (d) => ({ ...d, budgets: { ...d.budgets, [m]: cents } }), (g) => write.setBudget(g, m, cents)); },
    /** Totals and parts in one step, so one Undo takes all of it back. `cat` "": the limit of the month. `preset`: also the split for every new total. */
    setPlans(sets: PlanSet[], preset?: string) {
      if (preset != null && !shared) keepPreset(preset);
      const own = preset != null && shared;
      if (own || sets.some((x) => x.edits.length)) change('Saved', (d) => sets.reduce((x, { m, cat, edits, later }) => edits.reduce((y, e) => putPlan(y, m, cat, e, !!later), x), own ? { ...d, preset } : d), (g) => [...(own ? write.keepPreset(preset) : []), ...sets.flatMap(({ m, cat, edits, later }) => edits.flatMap(({ key, cents }) => (key === MAIN ? (cat ? write.setAllocation(g, m, cat, cents || null, !!later) : write.setBudget(g, m, cents, !!later)) : cat ? write.setPlanAllocation(g, key, m, cat, cents || null, later) : write.setPlanBudget(g, key, m, cents, !!later))))]);
    },
    setTag(id: string, cats: string[]) { change('Saved', (d) => ({ ...d, tags: d.tags.map((t) => ({ ...t, cats: t.id === id ? cats : t.cats.filter((c) => !cats.includes(c)) })) }), () => []); },
    addCard(card: Card) { change(`${card.name} was added`, (d) => ({ ...d, cards: [...(card.main ? d.cards.map((c) => ({ ...c, main: false })) : d.cards), card] }), (g) => write.addCard(g, card)); },
    pay(id: string, date: string, cents: number) { change('Saved', (d) => ({ ...d, paid: { ...d.paid, [id]: date } }), () => write.pay(id, cents, date)); },
    unpay(id: string) { change('Saved', (d) => { const { [id]: _gone, ...paid } = d.paid; return { ...d, paid }; }, () => write.unpay(id)); },
    transfer(from: string, to: string, sent: number, received: number, date: string) {
      change('Transfer saved', (d) => {
        const name = (w: string) => d.wallets.find((x) => x.id === w)!.name;
        const base = { date, cat: 'Travel', transfer: true, move: crypto.randomUUID() };
        return { ...d, txs: [...d.txs, { ...base, id: crypto.randomUUID(), title: `${name(from)} to ${name(to)}`, cents: -sent, wallet: from }, { ...base, id: crypto.randomUUID(), title: `From ${name(from)}`, cents: received, wallet: to }] };
      }, () => {
        const at = (id: string) => latest.current.wallets.find((x) => x.id === id)!, main = latest.current.wallets.find((w) => w.main)!, out = from === main.id, w = at(out ? to : from);
        if (!out && to !== main.id) return write.transferBetween(main.currency, at(from), at(to), sent, received, date, digits);
        return write.transfer(main.currency, w, out, out ? sent : received, out ? received : sent, date, digits);
      });
    },
    setSkip(ids: string[]) { if (shared) change('Saved', (d) => ({ ...d, out: ids }), () => write.leaveOut(ids)); else keepSkip(ids); },
    /** Makes a view and opens it, or changes one. */
    saveView(old: View | null, name: string, ticked: ReadonlySet<string>) {
      const d = latest.current, all = (shared ? d.views : localViews) ?? [], v: View = { id: old?.id ?? crypto.randomUUID().toUpperCase(), name: name.trim(), accounts: accountsAfter(d, ticked, old?.accounts), order: old?.order ?? Math.max(-1, ...all.map((x) => x.order)) + 1 }, next = [...all.filter((x) => x.id !== v.id), v], text = old ? 'Saved' : `“${v.name}” was created`;
      if (shared) change(text, (x) => ({ ...x, views: next }), () => write.putView(v)); else { keepViews(next); setToast({ text, undo: () => { keepViews(all); setToast(null); } }); }
      setView(v.id);
    },
    deleteView(v: View) {
      const all = localViews, text = `“${v.name}” was deleted`;
      if (shared) change(text, (x) => ({ ...x, views: x.views?.filter((y) => y.id !== v.id), purses: x.purses?.filter((p) => p.view !== v.id) }), (g) => write.deleteView(g, v.id)); else { keepViews(all.filter((x) => x.id !== v.id)); setToast({ text, undo: () => { keepViews(all); setToast(null); } }); }
    },
    addWallet(w: write.WalletForm) { change(`${w.name} was added`, (d) => ({ ...d, wallets: [...d.wallets, { id: crypto.randomUUID(), name: w.name, currency: w.currency, opening: w.opening }] }), (g) => write.addWallet(g, w)); },
    editWallet(id: string, to: { name: string; opening: number }) { change('Saved', (d) => ({ ...d, wallets: d.wallets.map((w) => (w.id === id ? { ...w, ...to } : w)) }), (g) => write.editWallet(g, id, to)); },
    nameMain(name: string) { change('Saved', (d) => ({ ...d, wallets: d.wallets.map((w) => (w.main ? { ...w, name: name || 'Main' } : w)) }), () => write.nameMain(name)); },
    deleteWallet(id: string, name: string) {
      const d = latest.current, cards = d.cards.filter((c) => c.accounts?.includes(id)).map((c) => ({ id: c.id, accounts: without(c.accounts, id, firstOpen(d, c, today).closing) })), moves = new Set(d.txs.filter((t) => t.wallet === id && t.move).map((t) => t.move));
      change(`${name} was deleted`, (x) => ({ ...x, cards: x.cards.map((c) => { const to = cards.find((y) => y.id === c.id); return to ? { ...c, accounts: to.accounts ?? undefined } : c; }), wallets: x.wallets.filter((w) => w.id !== id), txs: x.txs.filter((t) => t.card || (t.wallet !== id && !(t.move && moves.has(t.move)))) }), (g) => write.deleteWallet(g, id, cards));
    },
    /** The card goes to another wallet from its first open statement. */
    moveCard(id: string, wallet: string) {
      const d = latest.current, card = d.cards.find((c) => c.id === id)!, to = d.wallets.find((w) => w.id === wallet)!, accounts = moveTo(card.accounts, to.main ? 'main' : to.id, firstOpen(d, card, today).closing);
      change(`${card.name} now belongs to ${to.name}`, (x) => ({ ...x, cards: x.cards.map((c) => (c.id === id ? { ...c, accounts: accounts ?? undefined } : c)) }), () => write.setAccounts(id, accounts));
    },
    async takeBack() {
      if (!saver || !real) return;
      try { const n = await saver.takeBack(); const d = realData(saver.tables, real.currency, saver.member?.group).data; latest.current = d; setData(d); setToast({ text: n ? `${n} rows are back as your phone had them` : 'The web changed nothing here' }); } catch { setToast({ text: 'Google Drive did not answer, so nothing was taken back. Try again.' }); }
    },
    reset() { change('Made-up data is back to the start', () => sample(today), () => []); },
  }), [change, first, today, saver, real, shared, keepSkip, keepPreset, keepViews, localViews, setView, viewKey]);

  /** Waits for the last changes to be in Google Drive first. */
  const leave = source.leave && (async (close: boolean) => {
    if (saver?.unsent) await saver.send();
    if (saver?.unsent && !(saver.status.state === 'stopped' && saver.status.why === 'restarted')) { setToast({ text: 'The last changes are not saved yet. Save them first.' }); return; }
    source.leave!(close);
  });
  /** Wallets belong to the owner of a group. */
  const manages = can && (!saver?.member || saver.member.may('wallets', 'create', ''));
  return { me, real, can, manages, saver, saving, /** Real data that this page may change. */ own: !!saver, leave, places: source.places ?? [], goTo: source.goTo, join: source.join, today, data, month, setMonth, layer, open: setLayer, close: () => setLayer(null), toast, /** The view that a guide asked for. */ held, hold, hide, setHide, theme, setTheme, setView, lastWallet, skipShared: shared, preset: shared ? data.preset ?? '' : localPreset, ...derived, plan: monthPlan, ...actions };
}

export type Store = ReturnType<typeof useStoreValue>;
const Context = createContext<Store | null>(null);
export const StoreProvider = ({ me, source, children }: { me: Me; source: Source; children: ReactNode }) => <Context.Provider value={useStoreValue(me, source)}>{children}</Context.Provider>;
export const useStore = () => useContext(Context)!;
