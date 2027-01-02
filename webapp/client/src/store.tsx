// What the app knows while it is open: made-up data, kept only in this tab, or the person's real data,
// kept only in memory. Real data that began on the web can be changed: each change also goes to Google Drive.
import { chooseLang, LANG, type Lang, tr } from './i18n';
import { createContext, useCallback, useContext, useEffect, useMemo, useRef, useState, useSyncExternalStore, type ReactNode } from 'react';
import type { Like } from './allocate';
import { moved, readTags, renamed, tagText } from './categories';
import { type Category, type Tag, addMonths, dayIn, dayOf, ledger, listed, monthOf, plan, split, statements, type Card, type Data, type Missing, type Month, type Tx, type View } from './model';
import type { Opened, Place } from './door';
import { DriveError } from './drive';
import type { Link } from './family';
import { cancel, collect, entriesOf, fillParts, inviteLimited, limitedLink, memberId, type Pending } from './private';
import { leftAfter, monthOfPerson, rightsText, switchesOf, type Rights } from './rights';
import { digits, realData, type Real } from './real';
import { MADE_UP_LIST, showCategories, sample, todayIso } from './sample';
import { Refused, type Saving } from './save';
import type { Invite } from './invite';
import { imported, takeOut, type Done, type Imported } from './bank-write';
import * as write from './write';
import { dropCopies, link, type CopiesPlan, type LinkPlan } from './loose';
import { choicesFor, isQuiet, openBeside, setQuiet, put as putRows, putBeside, type Beside } from './beside';
import { closeOut, deleteGroup, fromICloud, leaveGroup, makeGroup, outRow, ownLink } from './group-life';
import { incoming, questions, refusals, settle, touches, type Sides } from './family-money';
import { browserDevice } from './groupsave';
import { remember } from './invite';
import { backupName, backupText, download } from './backup';
import { keepPhoto, photoOf, square, toSend } from './photo';
import { askKey, keepPlace, quietKey } from './key';
import { landing, turns, type Pattern, type Scope, type Weekend } from './repeat';
import { firstOpen, moveTo, withOwners, without, ownerOf } from './accounts';
import { allWallets } from './all';
import { MAIN, putPlan, type PlanSet } from './split';
import { accountsAfter, shownViews, walletsOf } from './views';

export interface Me { id?: string; name: string; email: string; features: string[]; /** The server can keep this person connected to Google Drive for weeks. */ connect?: boolean }
export type Layer =
  | { kind: 'tx'; edit?: Tx; cat?: string } | { kind: 'details'; id: string } | { kind: 'allocation'; cat?: string; /** A repeating expense without one. */ from?: Missing } | { kind: 'adjust' } | { kind: 'notices' } | { kind: 'final'; id: string }
  | { kind: 'allocationDetails'; cat: string } | { kind: 'split'; month?: Month; cat?: string } | { kind: 'part'; wallet: string; cat?: string } | { kind: 'wallet'; id?: string } | { kind: 'invite' } | { kind: 'group'; /** What to do with the group. Missing: a new one. */ act?: 'rename' | 'leave' | 'delete' } | { kind: 'out'; id: string } | { kind: 'money'; /** To this person's Personal. */ person?: string; ask?: boolean; /** One that is there already. */ link?: Link } | { kind: 'answer'; id: string; asked?: boolean } | { kind: 'rights'; id: string } | { kind: 'choose' } | { kind: 'view'; id?: string; /** Ticked at the start. */ accounts?: string[] } | { kind: 'card'; id?: string } | { kind: 'category'; id?: string } | { kind: 'tag'; id?: string } | { kind: 'early'; id: string } | { kind: 'pay'; id: string } | { kind: 'transfer' } | { kind: 'new' };
export interface NewTx { title: string; cat: string; cents: number; date: string; card?: string; mode: 'once' | 'monthly' | 'installments'; parts: number; wallet: string; repeat?: Pattern; weekend?: Weekend }

/** One for each language: the made-up names are written in it. */
const KEY = `nituva-test-data-1${LANG === 'en' ? '' : `-${LANG}`}`;
const HORIZON = 6;
/** Made-up data: the rows of a repeat. */
const repeated = (t: Tx, pattern: Pattern, weekend: Weekend, from: string, now: Month): Tx[] => turns(pattern, from, from, dayIn(addMonths(monthOf(from) > now ? monthOf(from) : now, HORIZON), 31)).map((x) => ({ ...t, id: crypto.randomUUID(), date: landing(x, weekend), repeats: true, pattern, ...(weekend === 'exact' ? { weekend: undefined } : { weekend }) }));

/** Made-up data: an allocation that follows a repeat, in the months that have none. */
const planned = (d: Data, cat: string, x: Like): Data => { const allocations = { ...d.allocations }; for (const { m, times } of x.months) if (!(cat in (allocations[m] ?? {}))) allocations[m] = { ...allocations[m], [cat]: x.perTime * times }; return { ...d, allocations }; };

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
const EDITS = ['tx', 'allocation', 'split', 'part', 'card', 'category', 'adjust', 'final', 'early', 'pay', 'transfer', 'wallet', 'invite', 'rights', 'new', 'out', 'money', 'answer'];

function useStoreValue(me: Me, source: Source) {
  const opened = source.real, saver = opened?.saver, owner = opened?.owner;
  /** What a change or a limited person's work made of the rows since they were read. */
  const [fresh, setFresh] = useState<Real | null>(null);
  const real = useMemo(() => { if (!opened) return opened; const r = { ...opened, ...fresh }; return r.groupName && r.place.kind === 'group' ? { ...r, place: { ...r.place, name: r.groupName } } : r; }, [opened, fresh]);
  const group = opened?.place.kind === 'group' ? opened.place.record.group : undefined;
  /** Made-up data, and real data that began on the web. */
  const can = !real || !!saver;
  const [today, setToday] = useState(todayIso);
  // A tab that stays open over midnight goes on to the new day.
  useEffect(() => { const t = setInterval(() => setToday(todayIso()), 60_000); return () => clearInterval(t); }, []);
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
  // Personal next to an open group: the person's own choices for the group are kept there, and so is their side of money that moved.
  const mine1 = source.places?.find((p) => p.kind === 'personal' && p.space.id === me.id), ownPlace = me.features.includes('save') ? mine1 : undefined;
  const besides = useRef(new Map<string, Promise<Beside>>()), [personal, setPersonal] = useState<Beside | null>(null), [choices, setChoices] = useState<ReturnType<typeof choicesFor> | null>(null);
  const beside = useCallback((p: Place) => {
    const id = p.kind === 'group' ? p.record.group : 'personal', old = besides.current.get(id);
    if (old) return old;
    const now = (async () => openBeside(p, me, (await quietKey(me)) || await askKey(me)))();
    besides.current.set(id, now);
    now.catch(() => besides.current.delete(id));
    return now;
  }, [me]);
  useEffect(() => {
    if (!group || !ownPlace) return;
    let on = true;
    // Quietly: Google's window only opens from a click.
    void (async () => {
      if (!(await quietKey(me))) return;
      const b = await beside(ownPlace), held = choicesFor(b.tables, group);
      // What was chosen in this browser before is the person's, so it moves along once.
      const rows = [...(localViews.filter((v) => !held.views.some((x) => x.id === v.id)).flatMap((v) => write.putView(v, group))), ...(local.length && held.out == null ? write.leaveOut(local, group) : []), ...(localPreset && held.split == null ? write.keepPreset(localPreset, group) : [])];
      if (rows.length) await putBeside(b, rows);
      for (const k of ['views', 'skip', 'split']) localStorage.removeItem(`${viewKey}-${k}`);
      if (on) { setPersonal(b); setChoices(choicesFor(b.tables, group)); }
    })().catch(() => { /* the choices of this browser go on */ });
    return () => { on = false; };
  }, [group, ownPlace, beside]);
  const categories = real?.categories ?? data.cats ?? MADE_UP_LIST;
  showCategories(categories);
  const [imports, chooseImports] = useState<Imported[]>(() => { try { const v = JSON.parse(localStorage.getItem(`${viewKey}-files`) ?? '[]') as unknown; return Array.isArray(v) ? (v as Imported[]).filter((x) => typeof x?.name === 'string' && Array.isArray(x.rows)) : []; } catch { return []; } });
  const keepImports = useCallback((v: Imported[]) => { try { localStorage.setItem(`${viewKey}-files`, JSON.stringify(v)); } catch { /* no room: only the list of files is lost */ } chooseImports(v); }, [viewKey]);
  const [localTags, chooseTags] = useState(() => localStorage.getItem(`${viewKey}-tags`) ?? '');
  const keepTags = useCallback((v: string) => { localStorage.setItem(`${viewKey}-tags`, v); chooseTags(v); }, [viewKey]);
  const groupTags = useMemo(() => (shared ? undefined : readTags(localTags || '{}', (k) => categories.find((c) => c.key === k)?.name)), [shared, localTags, categories]);
  const saved = shared ? data.views : choices?.views ?? localViews;
  const skip = useMemo(() => (shared ? data.out ?? [] : choices?.out != null ? choices.out.split(',').filter(Boolean) : local), [shared, data.out, local, choices]);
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
  const ground = useCallback((): write.Ground | undefined => {
    if (!real || !saver) return undefined;
    const keys = new Map(real.categories.map((c) => [c.name, c.key])), member = saver.member;
    return { tables: saver.tables, space: saver.space, group: member?.group, today, keyOf: (c) => keys.get(c) ?? 'miscellaneous', ...(member ? { may: (what: 'edit' | 'delete', by: string) => member.may('transactions', what, by) } : {}) };
  }, [real, saver, today]);
  /** Every change goes through here, so every change can be undone. `rows`: the same change for real data. */
  const change = useCallback((text: string, edit: (d: Data) => Data, rows: (g: write.Ground) => write.Change[]) => {
    const put = (d: Data) => { latest.current = d; setData(d); };
    if (real) {
      if (!saver) return;
      const redo = () => { const r = realData(saver.tables, real.currency, saver.member?.group); setFresh(r); put(r.data); };
      let back: write.Change[];
      try { back = saver.apply(rows(ground()!)); } catch (e) {
        if (!(e instanceof Refused)) throw e;
        return setToast({ text: tr('The owner of this group has not turned this on for you.') });
      }
      redo();
      setToast(back.length ? { text, undo: () => { saver.apply(back); redo(); setToast(null); } } : null);
      return;
    }
    const before = latest.current;
    put(withOwners(edit(before)));
    setToast({ text, undo: () => { put(before); setToast(null); } });
  }, [real, saver, ground]);

  /** The screens again, after rows changed outside `change`. */
  const reread = useCallback(() => {
    if (!saver || !opened) return;
    const r = realData(saver.tables, opened.currency, saver.member?.group);
    latest.current = r.data; setFresh(r); setData(r.data);
  }, [saver, opened]);
  /** In a group: a choice of this person only. False: there is no Personal to keep it in, so it stays in this browser. */
  const keepChoice = useCallback((text: string, rows: write.Change[]) => {
    if (!personal || !group) return false;
    const back = write.reverse(personal.tables, rows), to = (x: write.Change[]) => { const done = putBeside(personal, x); setChoices(choicesFor(personal.tables, group)); done.catch(() => setToast({ text: tr('Google Drive did not answer. This choice is saved with your next one.') })); };
    to(rows);
    setToast({ text, undo: () => { to(back); setToast(null); } });
    return true;
  }, [personal, group]);
  const self = real?.people.find((p) => p.id === me.id), mayAdd = !!group && !!saver?.member?.may('transactions', 'create', me.id ?? ''), mayTake = mayAdd && !!self?.decides;
  // Both sides of money that moved stay the same, and money that someone sent back leaves the group.
  useEffect(() => {
    if (!group || !saver?.member || !me.id || !touches(saver.tables, group, me.id) && !mayTake) return;
    const x = settle(saver.tables, group, me.id, personal?.tables, mayTake, (by) => saver.member!.may('transactions', 'delete', by));
    if (x.group.length) { putRows(saver, x.group); reread(); }
    if (x.personal.length && personal) putBeside(personal, x.personal).catch(() => { /* the next opening does it */ });
  }, [real, personal, group, saver, mayTake, reread, me.id]);

  // The places of people who see only a part. One run at a time, and a change in between makes one more.
  const sharing = useRef({ on: false, again: false, read: Date.now() });
  const [unshared, setUnshared] = useState('');
  const refresh = useCallback(() => {
    if (!owner || !opened) return;
    const r = realData(owner.saver.tables, opened.currency, owner.record.group);
    latest.current = r.data; setFresh(r); setData(r.data);
  }, [owner, opened]);
  const share = useCallback(async () => {
    const at = sharing.current;
    if (!owner) return;
    if (at.on) { at.again = true; return; }
    at.on = true;
    const before = owner.saver.lines.length, pending = owner.pending.length;
    try {
      do {
        at.again = false;
        if (Date.now() - at.read > 60_000) { await collect(owner); at.read = Date.now(); }
        await closeOut(owner);
        await fillParts(owner);
      } while (at.again);
      setUnshared('');
    } catch (e) { setUnshared(e instanceof DriveError ? e.why : 'other'); at.read = 0; } finally { at.on = false; }
    if (owner.saver.lines.length !== before || owner.pending.length !== pending) refresh();
  }, [owner, refresh]);
  // At the start, and a moment after each change, so a few quick ones go together.
  const starting = useRef(true);
  useEffect(() => { if (!owner) return; const t = setTimeout(() => void share(), starting.current ? 0 : 3000); starting.current = false; return () => clearTimeout(t); }, [owner, data, share]);
  useEffect(() => {
    if (!owner) return;
    const back = () => { if (document.visibilityState === 'visible' && Date.now() - sharing.current.read > 60_000) void share(); };
    document.addEventListener('visibilitychange', back);
    return () => document.removeEventListener('visibilitychange', back);
  }, [owner, share]);

  /** This login sees only a part: what it may see of the open month, and the rows it holds. */
  const limited = opened?.limited, mine = useMemo(() => {
    if (!limited || !me.id) return undefined;
    const names = new Map(opened!.categories.map((c) => [c.key, c.name])), keys = new Map(opened!.categories.map((c) => [c.name, c.key ?? ''])), all = entriesOf(limited.tables, data), at = (m: Month) => monthOfPerson(limited.rights, limited.months[m], all.filter((x) => x.m === m).map((x) => x.e), me.id!, (k) => names.get(k) ?? k);
    return { rights: limited.rights, from: limited.from, view: at(month), entries: all.filter((x) => x.m === month).map((x) => x.e), /** What is left after an expense, below zero when it goes over. */ left: (cat: string, m: Month, cents: number, was = 0) => leftAfter(cents, keys.get(cat) ?? 'miscellaneous', at(m), was) };
  }, [limited, opened, data, month, me.id]);

  const derived = useMemo(() => {
    // A view that is gone opens as "All wallets".
    const main = data.wallets.find((w) => w.main)!, all = view !== 'main' && data.wallets.length > 1, views = shownViews(data, saved ?? []), mine = (all && views.find((v) => v.id === view)) || null, out = new Set(data.wallets.filter((w) => skip.includes(w.id)).map((w) => w.id)), skipped = out.size < data.wallets.length ? out : new Set<string>(), inside = mine && walletsOf(data, mine), outside = inside ? new Set(data.wallets.filter((w) => !inside.includes(w)).map((w) => w.id)) : skipped, sum = all ? allWallets(data, today, outside, mine ?? undefined) : null, seen = sum?.data ?? data;
    return { main, /** The person's own views. */ views, /** The one that is open. */ view: mine, /** Wallets that the open view does not add up. */ outside, /** Every wallet together is open. Its plan is a sum, so it is changed in the wallet it came from. */ all, /** What the screens read: the main wallet, or all of them as one. */ seen, /** Wallets that the person took out of "All wallets". */ skipped, leftOut: sum?.leftOut ?? [], /** What the total has beyond the parts. */ loose: sum?.loose ?? {}, about: !!sum?.about, start: seen.wallets.find((w) => w.main)!.opening,
      /** What moves the balance. */ rows: ledger(seen, main.id, today), /** What the lists show. */ list: listed(seen, main.id, today), statements: statements(data, today) };
  }, [data, today, view, skip, saved]);
  const monthPlan = useMemo(() => plan(derived.seen, month, derived.main.id), [derived.seen, month, derived.main.id]);

  const first = monthOf(today);
  const actions = useMemo(() => ({
    /** `also`: the allocation that follows it. */
    addTx(n: NewTx, also?: Like) {
      const series = n.mode === 'once' ? undefined : crypto.randomUUID();
      const base = { title: n.title, cat: n.cat, wallet: n.wallet, card: n.card, series };
      const at = (k: number) => dayIn(addMonths(monthOf(n.date), k), dayOf(n.date));
      const rows: Tx[] = [];
      if (n.mode === 'installments') {
        split(Math.abs(n.cents), n.parts).forEach((c, k) => rows.push({ ...base, id: crypto.randomUUID(), date: at(k), cents: n.cents < 0 ? -c : c, installment: [k + 1, n.parts] }));
      } else {
        if (n.mode === 'monthly') rows.push(...repeated({ ...base, id: '', date: n.date, cents: n.cents }, n.repeat ?? { unit: 'm', every: 1, days: [dayOf(n.date)] }, n.card ? 'exact' : n.weekend ?? 'exact', n.date, first));
        else rows.push({ ...base, id: crypto.randomUUID(), date: n.date, cents: n.cents });
      }
      localStorage.setItem(`${viewKey}-last`, n.wallet);
      const wallets = latest.current.wallets, to = wallets.length > 1 && wallets.find((w) => w.id === n.wallet);
      change(tr('“{0}” was added{1}', n.title, to ? tr(' to {0}', to.name) : ''), (d) => { const next = { ...d, txs: [...d.txs, ...rows] }; return also ? planned(next, n.cat, also) : next; }, (g) => [...write.addTx(g, n), ...(also ? write.allocateLike(g, n.cat, also) : [])]);
    },
    allocateLike(cat: string, x: Like) { change(tr('Saved'), (d) => planned(d, cat, x), (g) => write.allocateLike(g, cat, x)); },
    /** The real balance of the main wallet, `by` more than what Nituva had. */
    adjustBalance(by: number) { change(tr('Your balance was adjusted'), (d) => ({ ...d, wallets: d.wallets.map((w) => (w.main ? { ...w, opening: w.opening + by } : w)) }), (g) => write.adjustBalance(g, by)); },
    /** `cents` undefined: follow the exchange rate again. */
    setFinal(t: Tx, cents?: number) {
      const main = latest.current.wallets.find((w) => w.main)!.currency, fx = t.fx!, apart = (from: string) => digits(from) - digits(main), rate = latest.current.rates[fx.cur];
      change(tr('Saved'), (d) => ({ ...d, txs: d.txs.map((x) => (x.id !== t.id ? x : cents ? { ...x, cents, fx: { ...fx, typed: true, rate: (cents / fx.cents) * 10 ** apart(fx.cur) } } : { ...x, cents: rate ? Math.round(fx.cents * rate * 10 ** -apart(fx.cur)) : x.cents, fx: { cur: fx.cur, cents: fx.cents, typed: false } })) }), (g) => (cents ? write.finalValue(g, t.id, cents, apart, main) : write.followRate(g, t.id, rate, apart, main)));
    },
    /** More than this row of a repeat, and maybe a new repeat from it on. */
    editSeries(id: string, to: write.TxEdit, scope: Scope, repeat?: Pattern) {
      change(tr('Saved'), (d) => {
        const t = d.txs.find((x) => x.id === id)!, { date, weekend, ...value } = to, inside = (x: Tx) => x.series === t.series && (scope === 'all' || x.date >= t.date), moved = date && date !== t.date ? date : '', from = moved || t.date;
        if (!moved && !repeat && weekend === t.weekend) return { ...d, txs: d.txs.map((x) => (inside(x) ? { ...x, ...value } : x)) };
        const p = repeat ?? (moved && t.pattern!.unit === 'm' ? { ...t.pattern!, days: [dayOf(moved)] } : t.pattern!), cut = t.date < today ? today : t.date;
        return { ...d, txs: [...d.txs.filter((x) => x.series !== t.series || x.date < cut).map((x) => (inside(x) ? { ...x, ...value } : x)), ...repeated({ ...t, ...value }, p, weekend ?? 'exact', from, first).filter((x) => x.date >= cut)] };
      }, (g) => write.editSeries(g, id, to, scope, repeat));
    },
    editTx(id: string, to: Partial<Tx>) { change(tr('Saved'), (d) => ({ ...d, txs: d.txs.map((t) => (t.id === id ? { ...t, ...to } : t)) }), (g) => write.editTx(g, id, to)); },
    /** `stop`: this and all later months of a repeat. */
    deleteTxs(ids: string[], text: string, stop = false) { const gone = new Set(ids); change(text, (d) => ({ ...d, txs: d.txs.filter((t) => !gone.has(t.id)) }), (g) => write.deleteTxs(g, ids, stop)); },
    setCategory(ids: string[], cat: string) { const some = new Set(ids); change(tr('Moved to {0}', cat), (d) => ({ ...d, txs: d.txs.map((t) => (some.has(t.id) ? { ...t, cat } : t)) }), (g) => write.setCategory(g, ids, cat)); },
    setAllocation(m: Month, cat: string, cents: number | null, later: boolean) {
      change(cents == null ? tr('{0} was removed from the plan', cat) : tr('Saved'), (d) => {
        const allocations = { ...d.allocations };
        for (const k of Object.keys(allocations)) {
          if (k !== m && !(later && k > m)) continue;
          const { [cat]: _old, ...rest } = allocations[k];
          allocations[k] = cents == null ? rest : { ...rest, [cat]: cents };
        }
        return { ...d, allocations };
      }, (g) => write.setAllocation(g, m, cat, cents, later));
    },
    setBudget(m: Month, cents: number) { change(tr('Saved'), (d) => ({ ...d, budgets: { ...d.budgets, [m]: cents } }), (g) => write.setBudget(g, m, cents)); },
    /** Totals and parts in one step, so one Undo takes all of it back. `cat` "": the limit of the month. `preset`: also the split for every new total. */
    setPlans(sets: PlanSet[], preset?: string) {
      if (preset != null && !shared && !(group && personal && keepChoice(tr('Saved'), write.keepPreset(preset, group)))) keepPreset(preset);
      const own = preset != null && shared;
      if (own || sets.some((x) => x.edits.length)) change(tr('Saved'), (d) => sets.reduce((x, { m, cat, edits, later }) => edits.reduce((y, e) => putPlan(y, m, cat, e, !!later), x), own ? { ...d, preset } : d), (g) => [...(own ? write.keepPreset(preset) : []), ...sets.flatMap(({ m, cat, edits, later }) => edits.flatMap(({ key, cents }) => (key === MAIN ? (cat ? write.setAllocation(g, m, cat, cents || null, !!later) : write.setBudget(g, m, cents, !!later)) : cat ? write.setPlanAllocation(g, key, m, cat, cents || null, later) : write.setPlanBudget(g, key, m, cents, !!later))))]);
    },
    /** Tags are the person's own: with their data in Personal, and in a family group only in this browser. */
    setTags(text: string, tags: Tag[]) {
      const key = (c: string) => categories.find((x) => x.name === c)?.key;
      if (shared) return change(text, (d) => ({ ...d, tags }), () => write.keepTags(tagText(tags, key)));
      const before = localTags;
      keepTags(tagText(tags, key));
      setToast({ text, undo: () => { keepTags(before); setToast(null); } });
    },
    /** Without `old`: a new one, at the end. */
    saveCategory(to: { name: string; icon: string; tint?: number }, old?: Category) {
      const order = Math.max(-1, ...categories.filter((c) => c.order < 999).map((c) => c.order)) + 1, name = to.name.trim() || old?.base || '';
      change(old ? tr('Saved') : tr('{0} was added', name), (d) => { const key = crypto.randomUUID(); return { ...(old ? renamed(d, old.name, name) : d), cats: old ? categories.map((c) => (c.key === old.key ? { ...c, name, icon: to.icon, tint: to.tint } : c)) : [...categories, { ...to, name, key, order }] }; }, (g) => write.saveCategory(g, old, to, order));
    },
    hideCategory(c: Category, hidden: boolean) { change(hidden ? tr('{0} is hidden', c.name) : tr('{0} is back', c.name), (d) => ({ ...d, cats: categories.map((x) => (x.key === c.key ? { ...x, hidden } : x)) }), (g) => write.hideCategory(g, c.key!, hidden)); },
    moveCategory(c: Category, shown: Category[], by: -1 | 1) { const next = moved(categories, shown, c.key!, by); change(tr('Saved'), (d) => ({ ...d, cats: next }), (g) => write.orderCategories(g, categories, next)); },
    deleteCategory(c: Category) { change(tr('{0} was deleted', c.name), (d) => ({ ...d, cats: categories.filter((x) => x.key !== c.key), tags: d.tags.map((t) => ({ ...t, cats: t.cats.filter((x) => x !== c.name) })) }), (g) => write.deleteCategory(g, c.key!)); },
    addCard(card: Card) { change(tr('{0} was added', card.name), (d) => ({ ...d, cards: [...(card.main ? d.cards.map((c) => ({ ...c, main: false })) : d.cards), card] }), (g) => write.addCard(g, card)); },
    pay(id: string, date: string, cents: number) { change(tr('Saved'), (d) => ({ ...d, paid: { ...d.paid, [id]: date } }), () => write.pay(id, cents, date)); },
    payEarly(ids: string[], date: string, card: string | undefined, name: string) {
      const title = tr('Early payment — {0}', name), by = crypto.randomUUID(), on = (t: Tx) => ids.includes(t.id);
      change(tr('Saved'), (d) => { const paid = d.txs.filter(on); return { ...d, early: [...(d.early ?? []), ...paid.map((t) => ({ ...t, early: true, paidBy: by }))], txs: [...d.txs.filter((t) => !on(t)), { id: by, date, title, cat: tr('Credit Card'), cents: paid.reduce((a, t) => a + t.cents, 0), wallet: paid[0].wallet, card, advance: true }] }; }, (g) => write.payEarly(g, ids, date, card, title));
    },
    /** The money of every installment that is still to come goes back, in one credit. */
    cancelPurchase(ids: string[], card: string | undefined, name: string) {
      const title = tr('Cancellation refund — {0}', name), by = crypto.randomUUID(), on = (t: Tx) => ids.includes(t.id);
      change(tr('The purchase was cancelled'), (d) => { const left = d.txs.filter(on); return { ...d, txs: [...d.txs.map((t) => (on(t) ? { ...t, refunded: by } : t)), { id: by, date: today, title, cat: tr('Credit Card'), cents: -left.reduce((a, t) => a + t.cents, 0), wallet: left[0].wallet, card, refund: true }] }; }, (g) => write.cancelPurchase(g, ids, card, title));
    },
    /** Real data only: what its rows say about one of them. */
    ask<T>(about: (g: write.Ground) => T): T | undefined { const g = ground(); return g && about(g); },
    link(plan: LinkPlan, repeats: boolean) { change(tr('The months are linked'), (d) => d, (g) => link(g, plan, repeats)); },
    dropCopies(plan: CopiesPlan, old: boolean) { change(tr('The old copies were deleted'), (d) => d, (g) => dropCopies(g, plan, old)); },
    undoCancel(id: string) { change(tr('Saved'), (d) => ({ ...d, txs: d.txs.filter((t) => t.id !== id).map((t) => { if (t.refunded !== id) return t; const { refunded: _r, ...rest } = t; return rest; }) }), (g) => write.undoCancel(g, id)); },
    undoEarly(id: string) { change(tr('Saved'), (d) => ({ ...d, early: (d.early ?? []).filter((t) => t.paidBy !== id), txs: [...d.txs.filter((t) => t.id !== id), ...(d.early ?? []).filter((t) => t.paidBy === id).map(({ early: _e, paidBy: _p, ...t }) => t)] }), (g) => write.undoEarly(g, id)); },
    unpay(id: string) { change(tr('Saved'), (d) => { const { [id]: _gone, ...paid } = d.paid; return { ...d, paid }; }, () => write.unpay(id)); },
    transfer(from: string, to: string, sent: number, received: number, date: string) {
      change(tr('Transfer saved'), (d) => {
        const name = (w: string) => d.wallets.find((x) => x.id === w)!.name;
        const base = { date, cat: tr('Travel'), transfer: true, move: crypto.randomUUID() };
        return { ...d, txs: [...d.txs, { ...base, id: crypto.randomUUID(), title: tr('{0} to {1}#move', name(from), name(to)), cents: -sent, wallet: from }, { ...base, id: crypto.randomUUID(), title: tr('From {0}', name(from)), cents: received, wallet: to }] };
      }, () => {
        const at = (id: string) => latest.current.wallets.find((x) => x.id === id)!, main = latest.current.wallets.find((w) => w.main)!, out = from === main.id, w = at(out ? to : from);
        if (!out && to !== main.id) return write.transferBetween(main.currency, at(from), at(to), sent, received, date, digits);
        return write.transfer(main.currency, w, out, out ? sent : received, out ? received : sent, date, digits);
      });
    },
    setSkip(ids: string[]) { if (shared) change(tr('Saved'), (d) => ({ ...d, out: ids }), () => write.leaveOut(ids)); else if (!group || !keepChoice(tr('Saved'), write.leaveOut(ids, group))) keepSkip(ids); },
    /** Makes a view and opens it, or changes one. */
    saveView(old: View | null, name: string, ticked: ReadonlySet<string>) {
      const d = latest.current, all = (shared ? d.views : saved) ?? [], v: View = { id: old?.id ?? crypto.randomUUID().toUpperCase(), name: name.trim(), accounts: accountsAfter(d, ticked, old?.accounts), order: old?.order ?? Math.max(-1, ...all.map((x) => x.order)) + 1 }, next = [...all.filter((x) => x.id !== v.id), v], text = old ? tr('Saved') : tr('“{0}” was created', v.name);
      if (shared) change(text, (x) => ({ ...x, views: next }), () => write.putView(v)); else if (!group || !keepChoice(text, write.putView(v, group))) { keepViews(next); setToast({ text, undo: () => { keepViews(all); setToast(null); } }); }
      setView(v.id);
    },
    deleteView(v: View) {
      const all = localViews, text = tr('“{0}” was deleted', v.name);
      if (shared) change(text, (x) => ({ ...x, views: x.views?.filter((y) => y.id !== v.id), purses: x.purses?.filter((p) => p.view !== v.id) }), (g) => write.deleteView(g, v.id)); else if (!group || !keepChoice(text, [write.gone('settings', v.id)])) { keepViews(all.filter((x) => x.id !== v.id)); setToast({ text, undo: () => { keepViews(all); setToast(null); } }); }
    },
    addWallet(w: write.WalletForm) { change(tr('{0} was added', w.name), (d) => ({ ...d, wallets: [...d.wallets, { id: crypto.randomUUID(), name: w.name, currency: w.currency, opening: w.opening }] }), (g) => write.addWallet(g, w)); },
    editWallet(id: string, to: { name: string; opening: number }) { change(tr('Saved'), (d) => ({ ...d, wallets: d.wallets.map((w) => (w.id === id ? { ...w, ...to } : w)) }), (g) => write.editWallet(g, id, to)); },
    nameMain(name: string) { change(tr('Saved'), (d) => ({ ...d, wallets: d.wallets.map((w) => (w.main ? { ...w, name: name || tr('Main') } : w)) }), () => write.nameMain(name)); },
    deleteWallet(id: string, name: string) {
      const d = latest.current, cards = d.cards.filter((c) => c.accounts?.includes(id)).map((c) => ({ id: c.id, accounts: without(c.accounts, id, firstOpen(d, c, today).closing) })), moves = new Set(d.txs.filter((t) => t.wallet === id && t.move).map((t) => t.move));
      change(tr('{0} was deleted', name), (x) => ({ ...x, cards: x.cards.map((c) => { const to = cards.find((y) => y.id === c.id); return to ? { ...c, accounts: to.accounts ?? undefined } : c; }), wallets: x.wallets.filter((w) => w.id !== id), txs: x.txs.filter((t) => t.card || (t.wallet !== id && !(t.move && moves.has(t.move)))) }), (g) => write.deleteWallet(g, id, cards));
    },
    /** `wallet`: from its first open statement the card belongs to it. */
    editCard(card: Card, wallet: string) {
      const d = latest.current, to = d.wallets.find((w) => w.id === wallet)!, accounts = ownerOf(d, card.accounts) === wallet ? card.accounts : moveTo(card.accounts, to.main ? 'main' : to.id, firstOpen(d, card, today).closing) ?? undefined, next = { ...card, accounts };
      change(tr('Saved'), (x) => ({ ...x, cards: x.cards.map((c) => (c.id === card.id ? next : card.main ? { ...c, main: false } : c)) }), (g) => write.editCard(g, card.id, next));
    },
    deleteCard(id: string, name: string) { change(tr('{0} was deleted', name), (d) => ({ ...d, cards: d.cards.map((c) => (c.id === id ? { ...c, gone: true, main: false } : c)) }), () => write.deleteCard(id)); },
    /** What the owner lets someone see and do. It goes to the group at once, and then to that person's own place. */
    setRights(uid: string, r: Rights) {
      const id = memberId(real!.place.kind === 'group' ? real!.place.record.group : '', uid), row = saver!.tables.group_members?.get(id), was = (() => { try { return (JSON.parse(String(row?.permissions ?? '')) as Record<string, boolean>).publishesPersonalLedger === true; } catch { return false; } })();
      change(tr('Saved'), (d) => d, () => [{ t: 'group_members', id, v: { access: rightsText(r), permissions: switchesOf(r, was || row?.publishes === true || row?.publishes === 1) } }]);
      // Not with Undo: someone who was let in, or kept out, is not a slip of the finger.
      setToast({ text: tr('Saved') });
    },
    /** A link for someone who sees only a part from the start. */
    async inviteLimited(email: string, r: Rights) { const p = await inviteLimited(owner!, email, r); refresh(); return limitedLink(p, me.name); },
    linkFor: (p: Pending) => limitedLink(p, me.name),
    async cancelInvite(p: Pending) { try { await cancel(owner!, p); setToast({ text: tr('The invite does not work any more') }); } catch { setToast({ text: tr('Google Drive did not answer, so the invite is still there. Try again.') }); } refresh(); },
    /** A new family group in this person's Google Drive, which then opens. */
    async makeGroup(name: string, currency: string) {
      const r = await makeGroup(name, currency, { id: me.id!, name: me.name }, await browserDevice(me.id!), (await quietKey(me)) || await askKey(me));
      keepPlace(me.id!, r.group);
      source.leave?.(false);
    },
    renameGroup(name: string) {
      const rec = opened!.place.kind === 'group' ? opened!.place.record : undefined, to = name.trim();
      change(tr('Saved'), (d) => d, () => [write.change('groups', rec!.group, { name: to })]);
      // The list of places takes the name from this person's own record.
      void (async () => { const k = await quietKey(me); if (k) await remember({ ...rec!, name: to }, me.id!, k, (u, i) => fetch(u, i)); })().catch(() => {});
    },
    /** Out of the group, or the whole group gone. Then the first page, with what is left. */
    async endGroup(all: boolean) {
      const k = (await quietKey(me)) || await askKey(me);
      if (saver?.unsent) await saver.send(k);
      if (all) await deleteGroup(owner!); else await leaveGroup((opened!.place as Extract<Place, { kind: 'group' }>).record, me.id!, saver, k);
      for (const x of ['', '-last', '-tags', '-views', '-skip', '-split']) localStorage.removeItem(`${viewKey}${x}`);
      source.leave?.(false);
    },
    removePerson(uid: string, name: string) { putRows(saver!, outRow(group!, uid)); reread(); setToast({ text: tr('{0} is out of the group', name) }); },
    ownLink: () => ownLink((opened!.place as Extract<Place, { kind: 'group' }>).record, owner!.copy, me.name),
    /** Both sides of one step with money. The side that is not on the screen goes first, and only then this one. */
    async moveMoney(to: Sides, where: Place, text: string) {
      const here = where.kind === 'group' && where.record.group === group, there = here ? to.personal : to.group, mine = here ? to.group : to.personal;
      if (there.length) { if (here && !ownPlace) throw new DriveError('waiting'); await putBeside(await beside(here ? ownPlace! : where), there, (await quietKey(me)) || await askKey(me)); }
      if (mine.length) { putRows(saver!, mine); reread(); }
      setToast({ text });
    },
    /** Saves every row of Personal in a file on this computer. */
    saveBackup(before = false) { download(backupName(today, before), backupText(saver!.tables, saver!.space, latest.current.wallets[0]?.currency ?? '')); if (!before) setToast({ text: tr('The backup is in your downloads') }); },
    /** The rows are as in the backup again. What is there now is saved in a file first. */
    restore(changes: write.Change[]) { this.saveBackup(true); change(tr('The backup is back'), (d) => d, () => changes); },
    /** The rows of a bank's file, all in one step. This browser remembers them, so the file can be taken out later. */
    importFile(name: string, mark: string, count: number, make: (g: write.Ground) => Done) {
      let done: Done | undefined;
      change(!count ? tr('The bill is marked paid') : count === 1 ? tr('1 transaction was added') : tr('{0} transactions were added', count), (d) => d, (g) => (done = make(g)).changes);
      if (done && count) keepImports([imported(name, mark, count, done.changes), ...imports].slice(0, 20));
    },
    /** How many rows stay because someone changed them. */
    undoImport(x: Imported) {
      const { changes, kept } = takeOut(saver!.tables, x);
      if (changes.length) change(kept ? tr('The file was taken out. What you changed after stays.') : tr('The file was taken out'), (d) => d, () => changes);
      keepImports(imports.filter((y) => y !== x));
    },
    async takeBack() {
      if (!saver || !real) return;
      try { const n = await saver.takeBack(); const r = realData(saver.tables, real.currency, saver.member?.group); latest.current = r.data; setFresh(r); setData(r.data); setToast({ text: n ? tr('{0} rows are back as your phone had them', n) : tr('The web changed nothing here') }); } catch { setToast({ text: tr('Google Drive did not answer, so nothing was taken back. Try again.') }); }
    },
    reset() { change(tr('Made-up data is back to the start'), () => sample(today), () => []); },
  }), [change, ground, first, today, saver, owner, refresh, me.name, real, shared, keepSkip, keepPreset, keepViews, localViews, setView, viewKey, categories, localTags, keepTags, imports, keepImports, group, personal, keepChoice, saved, me, opened, source, reread, beside, ownPlace]);

  /** Waits for the last changes to be in Google Drive first. */
  const sent = async () => {
    if (saver?.unsent) await saver.send();
    if (saver?.unsent && !(saver.status.state === 'stopped' && saver.status.why === 'restarted')) { setToast({ text: tr('The last changes are not saved yet. Save them first.') }); return false; }
    return true;
  };
  const leave = source.leave && (async (close: boolean) => { if (await sent()) source.leave!(close); });
  const setLang = async (to: Lang) => { if (to !== LANG && await sent()) chooseLang(to); };
  /** Wallets belong to the owner of a group. */
  const manages = can && (!saver?.member || saver.member.may('wallets', 'create', ''));
  const waiting = owner?.pending ?? [];
  /** What waits for this login in the open group, and what it asked for. */
  const money = useMemo(() => {
    if (!group || !saver?.member || !me.id) return undefined;
    const no = refusals(saver.tables, group, (real?.people ?? []).filter((p) => p.decides).map((p) => p.id));
    return { incoming: incoming(saver.tables, group, me.id), asked: mayTake ? (real?.asks ?? []).filter((a) => a.by !== me.id) : [], mine: questions(saver.tables, group, me.id, no), refused: no };
  }, [real, saver, group, me.id, mayTake]);
  const [ownPhoto, setOwnPhoto] = useState(() => (me.id ? photoOf(me.id) : undefined));
  const publish = useCallback((chosen = false) => {
    if (!group || !saver?.member || !me.id) return;
    const [id, row] = [...(saver.tables.group_members ?? [])].find(([, r]) => r.uid === me.id) ?? [], photo = toSend(me.id, group, row, write.seconds(), chosen);
    if (id && photo !== undefined) { putRows(saver, [write.change('group_members', id, { photo })]); reread(); }
  }, [group, saver, me.id, reread]);
  useEffect(() => { publish(); }, [publish]);
  /** A picture from this computer, or null for none. */
  const setPhoto = async (file: Blob | null) => {
    const text = file ? await square(file) : '';
    keepPhoto(me.id!, text); setOwnPhoto(text); publish(true); setToast({ text: tr('Saved') });
  };
  const photo = ownPhoto === undefined ? self?.photo : ownPhoto && `data:image/jpeg;base64,${ownPhoto}`;
  const mayRemove = (uid: string) => { const p = real?.people.find((x) => x.id === uid); if (!group || !saver?.member || !p || p.gone || p.owner || uid === me.id) return false; if (self?.owner) return true; try { return !mine && (JSON.parse(String([...(saver.tables.group_members?.values() ?? [])].find((r) => r.uid === me.id)?.permissions ?? '')) as Record<string, boolean>)['members.remove'] === true; } catch { return false; } };
  const places = useMemo(() => (source.places ?? []).map((p) => (p.kind === 'group' && p.record.group === group && real ? { ...p, name: real.place.name } : p)), [source.places, group, real]);
  /** Personal's own switch, or the one this person has for the group. */
  const remindersOff = group ? !!choices?.quiet : !!saver && isQuiet(saver.tables), setReminders = !saver || mine || (group && !personal) ? undefined : (off: boolean) => { const text = off ? tr('Reminders are off') : tr('Reminders are on'); if (group) keepChoice(text, setQuiet(off, group)); else change(text, (d) => d, () => setQuiet(off)); };
  return { me, real, can, viewKey, remindersOff, setReminders, /** Files of a bank added from this browser, while something of them is still here. */ imports: imports.filter((x) => x.rows.some(([t, id]) => saver?.tables[t]?.has(id))), /** Only for someone who sees a part of the group. */ mine, /** Invites for a part that nobody used yet. */ waiting, /** Why people with limits may still have an older copy. */ unshared, share, manages, /** May add to the plan of the month. */ plans: can && !mine && (!saver?.member || saver.member.may('budget_allocations', 'create', '')), saver, saving, /** Real data that this page may change. */ own: !!saver, leave, setLang, places, /** This person may have groups of their own here. */ makes: !!me.id && !!source.join && !!source.leave, group, self, /** This person's own, as an address for a picture. */ photo, setPhoto, money, mayAdd, mayTake, mayRemove, /** Money can go between Personal and a group. */ moves: !!saver && !mine && !!ownPlace && (group ? mayAdd : places.some((p) => p.kind === 'group')), /** Only an iPhone can delete this group. */ inICloud: !!group && !!saver && fromICloud(saver.tables, group), personal: personal?.tables, ownPlace, beside, goTo: source.goTo, join: source.join, today, data: groupTags ? { ...data, tags: groupTags } : data, categories, month, setMonth, layer, open: setLayer, close: () => setLayer(null), toast, /** The view that a guide asked for. */ held, hold, hide, setHide, theme, setTheme, setView, lastWallet, skipShared: shared, preset: shared ? data.preset ?? '' : choices?.split ?? localPreset, ...derived, plan: monthPlan, ...actions };
}

export type Store = ReturnType<typeof useStoreValue>;
const Context = createContext<Store | null>(null);
export const StoreProvider = ({ me, source, children }: { me: Me; source: Source; children: ReactNode }) => <Context.Provider value={useStoreValue(me, source)}>{children}</Context.Provider>;
export const useStore = () => useContext(Context)!;
