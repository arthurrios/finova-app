// What the app knows while it is open: made-up data, kept only in this tab, or the person's real data,
// kept only in memory and never changed.
import { createContext, useCallback, useContext, useEffect, useMemo, useRef, useState, type ReactNode } from 'react';
import { addMonths, dayIn, dayOf, ledger, listed, monthOf, plan, split, statements, type Card, type Data, type Month, type Tx } from './model';
import type { Opened, Place } from './door';
import { sample, todayIso } from './sample';

export interface Me { id?: string; name: string; email: string; features: string[] }
export type Layer =
  | { kind: 'tx'; edit?: Tx; cat?: string } | { kind: 'details'; id: string } | { kind: 'allocation'; cat?: string }
  | { kind: 'allocationDetails'; cat: string } | { kind: 'card' } | { kind: 'pay'; id: string } | { kind: 'transfer' } | { kind: 'new' };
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

export interface Source { real: Opened | null; /** Back to the first page. Missing when the person only has made-up data. */ leave?: () => void; /** Personal and the family groups, when there is more than one to see. */ places?: Place[]; goTo?: (p: Place) => void }
const EDITS = ['tx', 'allocation', 'card', 'pay', 'transfer', 'new'];

function useStoreValue(me: Me, source: Source) {
  const real = source.real;
  const [today] = useState(todayIso);
  const [data, setData] = useState(() => real?.data ?? load(today));
  const latest = useRef(data);
  const [month, setMonth] = useState<Month>(monthOf(today));
  const [layer, show] = useState<Layer | null>(null);
  const setLayer = useCallback((l: Layer | null) => { if (!(real && l && EDITS.includes(l.kind))) show(l); }, [real]);
  const [toast, setToast] = useState<{ text: string; undo?: () => void } | null>(null);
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

  /** Every change goes through here, so every change can be undone. */
  const change = useCallback((text: string, edit: (d: Data) => Data) => {
    if (real) return;
    const before = latest.current;
    const put = (d: Data) => { latest.current = d; setData(d); };
    put(edit(before));
    setToast({ text, undo: () => { put(before); setToast(null); } });
  }, [real]);

  const derived = useMemo(() => {
    const main = data.wallets.find((w) => w.main)!;
    return { main, /** What moves the balance. */ rows: ledger(data, main.id, today), /** What the lists show. */ list: listed(data, main.id, today), statements: statements(data, today) };
  }, [data, today]);
  const monthPlan = useMemo(() => plan(data, month, derived.main.id), [data, month, derived.main.id]);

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
      change(`“${n.title}” was added`, (d) => ({ ...d, txs: [...d.txs, ...rows] }));
    },
    editTx(id: string, to: Partial<Tx>) { change('Saved', (d) => ({ ...d, txs: d.txs.map((t) => (t.id === id ? { ...t, ...to } : t)) })); },
    deleteTxs(ids: string[], text: string) { const gone = new Set(ids); change(text, (d) => ({ ...d, txs: d.txs.filter((t) => !gone.has(t.id)) })); },
    setCategory(ids: string[], cat: string) { const some = new Set(ids); change(`Moved to ${cat}`, (d) => ({ ...d, txs: d.txs.map((t) => (some.has(t.id) ? { ...t, cat } : t)) })); },
    setAllocation(m: Month, cat: string, cents: number | null, later: boolean) {
      change(cents == null ? `${cat} was removed from the plan` : 'Saved', (d) => {
        const allocations = { ...d.allocations };
        for (const k of Object.keys(allocations)) {
          if (k !== m && !(later && k > m)) continue;
          const { [cat]: _old, ...rest } = allocations[k];
          allocations[k] = cents == null ? rest : { ...rest, [cat]: cents };
        }
        return { ...d, allocations };
      });
    },
    setBudget(m: Month, cents: number) { change('Saved', (d) => ({ ...d, budgets: { ...d.budgets, [m]: cents } })); },
    setTag(id: string, cats: string[]) { change('Saved', (d) => ({ ...d, tags: d.tags.map((t) => ({ ...t, cats: t.id === id ? cats : t.cats.filter((c) => !cats.includes(c)) })) })); },
    addCard(card: Card) { change(`${card.name} was added`, (d) => ({ ...d, cards: [...(card.main ? d.cards.map((c) => ({ ...c, main: false })) : d.cards), card] })); },
    pay(id: string, date: string) { change('Saved', (d) => ({ ...d, paid: { ...d.paid, [id]: date } })); },
    unpay(id: string) { change('Saved', (d) => { const { [id]: _gone, ...paid } = d.paid; return { ...d, paid }; }); },
    transfer(from: string, to: string, sent: number, received: number, date: string) {
      change('Transfer saved', (d) => {
        const name = (w: string) => d.wallets.find((x) => x.id === w)!.name;
        const base = { date, cat: 'Travel', transfer: true };
        return { ...d, txs: [...d.txs, { ...base, id: crypto.randomUUID(), title: `${name(from)} to ${name(to)}`, cents: -sent, wallet: from }, { ...base, id: crypto.randomUUID(), title: `From ${name(from)}`, cents: received, wallet: to }] };
      });
    },
    reset() { change('Made-up data is back to the start', () => sample(today)); },
  }), [change, first, today]);

  return { me, real, leave: source.leave, places: source.places ?? [], goTo: source.goTo, today, data, month, setMonth, layer, open: setLayer, close: () => setLayer(null), toast, hide, setHide, theme, setTheme, ...derived, plan: monthPlan, ...actions };
}

export type Store = ReturnType<typeof useStoreValue>;
const Context = createContext<Store | null>(null);
export const StoreProvider = ({ me, source, children }: { me: Me; source: Source; children: ReactNode }) => <Context.Provider value={useStoreValue(me, source)}>{children}</Context.Provider>;
export const useStore = () => useContext(Context)!;
