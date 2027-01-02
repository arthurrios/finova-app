// One function per screen.
import { LANG, LOCALE, tr, trx } from './i18n';
import { canHaveCards, cardWallet, firstOpen, ownerOf } from './accounts';
import { GuideList } from './coach';
import { Fragment, useEffect, useMemo, useRef, useState, type ReactNode } from 'react';
import { Amount, AllocationRow, useSlice, CardFace, look, openRow, monthRow, TxRow, By, MissingRow, useTagOf, MonthCard, BudgetCard } from './parts';
import { addMonths, dateLabel, dayNumber, turnsAt, ledger, listed, matches, missing, monthLabel, monthName, monthOf, monthShort, NO_FILTER, budgetMonth, parseMoney, search, plan as planOf, sumListed, type Filter, type Month } from './model';
import { BadBackup, planRestore, readBackup, spanOf, type Backup, type Plan } from './backup';
import { placeId } from './door';
import { LinkField } from './join';
import { PeopleCard, WaitingPanel } from './people';
import { NoticesPanel, type Bell } from './notices-ui';
import { usePick } from './pick';
import { go } from './router';
import { Tags } from './categories-page';
import { CATEGORIES, pickable } from './sample';
import { WalletPlan } from './split-windows';
import { useStore } from './store';
import { account, walletsOf } from './views';
import { Arrow, Bar, Box, Button, Check, Empty, Facts, Icon, Money, Panel, cash, convert, currencyIcon, currencyName, plain, Popover, rateText, round, Rows, Seg, Select, short, sign } from './ui';

const Link = ({ to, children, className = 'lk' }: { to: string; children: ReactNode; className?: string }) => <a className={className} href={to} onClick={(e) => { if (e.metaKey || e.ctrlKey) return; e.preventDefault(); go(to); }}>{children}</a>;

/** Spending and plan of a run of months that ends at `last`. */
function useHistory(last: Month, count: number) {
  const { seen: data, main } = useStore();
  return useMemo(() => Array.from({ length: count }, (_, k) => addMonths(last, k - count + 1)).map((m) => { const p = planOf(data, m, main.id); return { m, used: p.spent, budget: p.budget }; }), [data, main.id, last, count]);
}

/** Personal or a family group, like the title on the phone's Dashboard. */
export function PlaceButton() {
  const { real, places, goTo } = useStore();
  const [asking, setAsking] = useState(false);
  if (!real) return null;
  return <div style={{ position: 'relative' }}><button type="button" className="chip" data-coach="place" style={{ height: 36, borderRadius: 8 }} aria-haspopup="true" aria-expanded={asking} onClick={() => setAsking(true)}><Icon n={real.place.kind === 'group' ? 'users' : 'user'} s={16} /><b className="cut">{real.place.name}</b><Icon n="chevron-down" s={14} /></button>
    {asking && <Popover label={tr('What to show')} onClose={() => setAsking(false)} style={{ left: 0, top: 42, minWidth: 220 }}>{places.map((p) => { const on = placeId(p) === placeId(real.place); return <button key={placeId(p)} type="button" className="mi" aria-pressed={on} style={{ width: '100%' }} onClick={() => { setAsking(false); if (!on) goTo?.(p); }}><Icon n={p.kind === 'group' ? 'users' : 'user'} s={18} /><span className="sp" style={{ textAlign: 'left' }}>{p.name}</span>{on && <Icon n="check" s={16} />}</button>; })}</Popover>}</div>;
}
/** Switches between all wallets and one of them. All is the parent, each wallet is under it. `here`: the wallet whose own page is open. */
export function ViewButton({ here }: { here?: string }) {
  const s = useStore(), now = useNow(), inMain = useInMain(), [asking, setAsking] = useState(false);
  const wallets = s.data.wallets, count = wallets.length - s.skipped.size;
  if (wallets.length < 2) return null;
  const open = here ?? s.view?.id ?? (s.all ? 'all' : s.main.id), name = s.views.find((v) => v.id === open)?.name ?? wallets.find((w) => w.id === open)?.name ?? tr('All wallets');
  const to = (id: string) => { setAsking(false); if (id !== s.main.id && wallets.some((w) => w.id === id)) return go(`/wallets/${id}`); s.setView(id === s.main.id ? 'main' : id); if (here) go('/'); };
  const line = (id: string, icon: string, title: string, note: string, money: ReactNode, key = id) => <button key={key} type="button" className="mi vw" aria-pressed={open === id} onClick={() => to(id)}><Icon n={icon} s={18} /><span className="sp"><span className="cut">{title}</span>{note && <span className="xs mut">{note}</span>}</span>{money}<span className="ok">{open === id && <Icon n="check" s={16} />}</span></button>;
  const one = (w: (typeof wallets)[number], under = '') => line(w.id, currencyIcon(w.currency), w.name, '', <Money c={now(w.id)} cur={w.currency} sign />, under + w.id);
  const sum = (list: typeof wallets) => list.reduce((a, w) => a + (inMain(now(w.id), w.currency) ?? 0), 0);
  // A wallet of a view is under that view. The others are under All wallets, or outside it.
  const free = wallets.filter((w) => !s.views.some((v) => v.accounts.includes(account(w)))), under = free.filter((w) => !s.skipped.has(w.id)), out = free.filter((w) => s.skipped.has(w.id));
  return <div className="view"><button type="button" className="chip" data-view aria-label={tr('Wallet: {0}. Switch', name)} aria-haspopup="true" aria-expanded={asking} onClick={() => setAsking(true)}><Icon n={open === 'all' ? 'layers' : s.view && !here ? 'views' : 'wallet'} s={16} /><b className="cut">{name}</b>{open === 'all' && !!s.skipped.size && <span>{trx('{0} of {1}', count, wallets.length)}</span>}<span className="sp" /><Icon n="chevron-down" s={14} /></button>
    {asking && <Popover label={tr('Switch wallet')} onClose={() => setAsking(false)} style={{ left: 0, top: 46 }}>
      {line('all', 'layers', tr('All wallets'), s.skipped.size ? tr('Adds up {0} of {1}', count, wallets.length) : tr('Adds up every wallet'), <Money c={sum(wallets.filter((w) => !s.skipped.has(w.id)))} sign />)}
      <div className="subs">{s.views.map((v) => { const list = walletsOf(s.data, v); return <div key={v.id} role="group" aria-label={v.name}>{line(v.id, 'views', v.name, '', <Money c={sum(list)} sign />)}<div className="subs">{list.map((w) => one(w, v.id))}</div></div>; })}
        {under.length > 0 && <div role="group" aria-label={s.views.length ? tr('In no view') : tr('In All wallets')}>{under.map((w) => one(w))}</div>}</div>
      {out.length > 0 && <div role="group" aria-label={tr('Not in All wallets')}><p className="xs mut out">{tr('Not in All wallets')}</p>{out.map((w) => one(w))}</div>}
      <div className="end"><button type="button" className="mi vw" onClick={() => { setAsking(false); s.open({ kind: 'view' }); }}><Icon n="plus" s={18} /><span className="sp">{tr('New view')}</span></button>
        {s.view && !here && <button type="button" className="mi vw" onClick={() => { setAsking(false); s.open({ kind: 'view', id: s.view!.id }); }}><Icon n="pencil" s={18} /><span className="sp"><span className="cut">{trx('Edit “{0}”', s.view.name)}</span></span></button>}{open === 'all' && <button type="button" className="mi vw" onClick={() => { setAsking(false); s.open({ kind: 'choose' }); }}><Icon n="sliders-horizontal" s={18} /><span className="sp">{tr('Wallets in this view')}</span></button>}
        <button type="button" className="mi vw" onClick={() => { setAsking(false); go('/wallets'); }}><Icon n="wallet" s={18} /><span className="sp">{tr('Manage wallets')}</span></button></div>
    </Popover>}</div>;
}
/** What "All wallets" could not add up. */
const LeftOut = () => { const s = useStore(); return s.leftOut.length ? <div className="bn a"><span className="am"><Icon n="info" /></span><span className="sp">{trx('{0} {1} not in the totals: no rate yet. A transfer with {2} gives one.', s.leftOut.map((c) => sign(c)).join(', '), s.leftOut.length === 1 ? tr('is') : tr('are'), s.main.name)}</span></div> : null; };
/** Which data this is and how recent, where it can not be missed. */
function CopyNote() {
  const { real, places } = useStore();
  if (!real) return null;
  return <div className={`bn lines ${real.missing ? 'a' : ''}`}><span className={real.missing ? 'am' : 'acc'}><Icon n="cloud" /></span><span className="sp"><b>{real.place.kind === 'group' ? real.place.name : tr('Your Personal data')}{real.sentAt && tr(', last sent by a phone {0}', clock(new Date(real.sentAt)))}</b><span className="mut" style={{ display: 'block' }}>{real.missing ? tr('Some changes in Google Drive could not be read yet, so numbers may be old. ') : ''}{real.place.kind === 'group' ? tr('This is as recent as the last sync of the group owner’s iPhone.') : places.length > 1 ? tr('Your family group is separate. You can switch to it.') : tr('A family group shows here after its owner keeps it in Google Drive too. To compare, choose Personal on your phone.')}</span></span>{places.length > 1 && <span className="only-s"><PlaceButton /></span>}</div>;
}

export function Home() {
  const s = useStore();
  const [show, setShown] = useState<'next' | 'done' | 'all'>(() => { const was = localStorage.getItem('home-list'); return was === 'done' || was === 'all' ? was : 'next'; });
  const setShow = (to: 'next' | 'done' | 'all') => { localStorage.setItem('home-list', to); setShown(to); };
  const [tag, setTag] = useState<string | null>(null);
  const tagOf = useTagOf();
  const inMonth = s.list.filter((t) => monthOf(t.date) === s.month);
  const list = show === 'all' ? [...inMonth].reverse() : show === 'done' ? inMonth.filter((t) => t.date <= s.today).reverse() : inMonth.filter((t) => t.date > s.today);
  const sums = new Map<string, { name: string; color: string; sum: number }>();
  for (const a of s.plan.allocations) { const t = tagOf(a.cat); const e = sums.get(t.id) ?? { name: t.name, color: t.color, sum: 0 }; e.sum += a.planned; sums.set(t.id, e); }
  const allocations = s.plan.allocations.filter((a) => tag == null || tagOf(a.cat).id === tag);
  // A slice chosen in the ring puts its row on top, right below the ring.
  const { pinned } = usePick(), chosen = s.plan.allocations.find((a) => a.cat === pinned), shown = (chosen ? [chosen, ...allocations.filter((a) => a !== chosen)] : allocations);
  const without = tag == null && !s.all ? missing(s.seen, s.month, s.today, s.main.id) : [];
  const history = useHistory(addMonths(monthOf(s.today), -1), 6).filter((h) => h.budget);
  const good = history.filter((h) => h.used <= h.budget).length, used = history.map((h) => h.used), top = Math.max(...used, 1);
  return <>
    {s.real && !s.own && <CopyNote />}<LeftOut />
    <div className="cols hm"><MonthCard /><BudgetCard /></div>
    <div className="cols">
      <Panel title={tr('Transactions')} n={list.length} end={<Link to="/transactions">{tr('See all')}</Link>}>
        <div style={{ padding: '12px 20px', borderBottom: '1px solid var(--g300)' }}><Seg label={tr('Which transactions')} value={show} onChange={setShow} options={[['next', tr('Coming up')], ['done', tr('Done#past')], ['all', tr('All')]]} /></div>
        <Rows key={`${show} ${s.month}`} list={list} first={10}>{monthRow(list, s.today)}</Rows>{!list.length && <Empty>{show === 'next' ? tr('Nothing else is coming up this month.') : tr('No transactions here yet.')}</Empty>}
      </Panel>
      <div className="col g20">
        <WaitingPanel /><PeopleCard />
        <Panel title={tr('Allocations')} n={shown.length} end={<>{s.data.tags.length > 0 && <Link to="/budgets/tags">{tr('Tags')}</Link>}<Link to="/budgets">{tr('See all')}</Link></>}>
          <div className="row g8 wrap" style={{ padding: '12px 20px', borderBottom: '1px solid var(--g300)', display: s.data.tags.length ? undefined : 'none' }}>{[...sums].map(([id, t]) => <button key={id} type="button" className={`chip ${tag === id ? 'on' : ''}`} aria-pressed={tag === id} onClick={() => setTag(tag === id ? null : id)}><span className="dot" style={{ background: t.color }} />{t.name}<b className="v">{short(t.sum)}</b></button>)}</div>
          <Rows key={`${tag} ${s.month}`} list={shown} first={7}>{(a) => <AllocationRow key={a.cat} a={a} />}</Rows><Rows key={`without ${s.month}`} list={without} first={4} of={tr('without an allocation')}>{(m) => <MissingRow key={m.key} m={m} />}</Rows>{!shown.length && !without.length && <Empty>{trx('No allocations in {0}.', monthName(s.month))}</Empty>}
        </Panel>
        {history.length > 0 && <Link className="card pad row g16 hist" to="/budgets/history"><div><h2 className="cap">{tr('Budget history')}</h2><p className="t-md" style={{ marginTop: 6 }}>{trx('{0} of {1} months on plan', good, history.length)}</p><p className="mut">{trx('You usually spend between {0} and ', <span className="v n">{short(Math.min(...used))}</span>)}<span className="v n">{short(Math.max(...used))}</span>.</p></div>
          <div className="row" style={{ alignItems: 'flex-end', gap: 8 }}>{history.map((h) => <div key={h.m} className="col" style={{ alignItems: 'center', gap: 4 }}><div style={{ width: 22, height: (h.used / top) * 52, borderRadius: '4px 4px 0 0', background: h.used > h.budget ? 'var(--red)' : 'var(--mag)' }} /><span className="xs mut">{monthShort(h.m)[0]}</span></div>)}</div><span className="mut"><Icon n="chevron-right" s={18} /></span></Link>}
      </div>
    </div>
  </>;
}

export function Transactions({ text, setText }: { text: string; setText: (t: string) => void }) {
  const s = useStore();
  const [filter, setFilter] = useState<Filter>(NO_FILTER);
  const [asking, setAsking] = useState(false);
  const [oldest, setOldest] = useState(false);
  const [picked, setPicked] = useState<Set<string>>(new Set());
  const [most, setMost] = useState(MOST);
  useEffect(() => { setPicked(new Set()); setMost(MOST); }, [s.month, text]);
  const planned = s.seen.allocations[s.month] ?? {};
  const all = s.list.filter((t) => monthOf(t.date) === s.month);
  const full = { ...filter, text };
  const found = useMemo(() => (text.trim() ? search(s.list, { ...filter, text }, s.today, s.seen.allocations) : null), [text, filter, s.list, s.today, s.seen]);
  const done = found ? (oldest ? [...found.done].reverse() : found.done) : [], list = found ? [...found.next, ...done.slice(0, most)] : all.filter((t) => matches(t, full, planned));
  /** What is drawn: one list, or the two parts of a search. */
  const parts: [string, typeof list][] = found ? ([[tr('Coming up'), found.next], [tr('Until today'), done.slice(0, most)]] as [string, typeof list][]).filter(([, x]) => x.length) : [];
  if (!found) { if (!oldest) list.reverse(); parts.push(['', list]); }
  const off = (t: (typeof list)[number]) => t.cents < 0 && !t.statement && !t.transfer && !(t.cat in ((found ? s.seen.allocations[budgetMonth(t)] : planned) ?? {}));
  const real = s.rows.filter((t) => monthOf(t.date) === s.month && !t.transfer);
  const sum = sumListed;
  const end = [...s.rows].reverse().find((t) => monthOf(t.date) <= s.month)?.after ?? s.start;
  const active = [filter.type !== 'all', filter.cat, filter.method !== 'all', filter.repeats, filter.installments, filter.unplanned].filter(Boolean).length;
  const filtered = active > 0 || !!text;
  const free = (t: (typeof list)[number]) => s.can && !t.statement && !t.transfer && !t.whole && !(s.own && t.locked), can = list.filter(free);
  const chosen = list.filter((t) => picked.has(t.id));
  const toggle = (id: string, on: boolean) => setPicked((p) => { const n = new Set(p); if (on) n.add(id); else n.delete(id); return n; });
  const set = (f: Partial<Filter>) => setFilter((x) => ({ ...x, ...f }));
  const chip = (label: string, on: boolean, f: Partial<Filter>) => <button key={label} type="button" className={`chip ${on ? 'on' : ''}`} style={{ height: 36 }} aria-pressed={on} onClick={() => set(f)}>{label}</button>;
  return <>
    {!found && <div className="row g16 wrap">{([[tr('Income'), sum(real.filter((t) => t.cents > 0)), 'gr'], [tr('Expenses'), sum(real.filter((t) => t.cents < 0)), 'rd'], [tr('Left at the end of {0}', monthName(s.month)), end, '']] as const).map(([l, v, c]) => <div key={l} className="card" style={{ flex: '1 1 160px', padding: '14px 20px' }}><div className="xs mut">{l}</div><div className={c} style={{ fontSize: 16, lineHeight: '24px' }}><Money roll c={v} sign={!c} /></div></div>)}</div>}
    <label className="in only-s" style={{ height: 40, flex: 'none' }}><Icon n="search" s={18} /><span className="sr">{tr('Search transactions')}</span><input type="search" placeholder={tr('Search all months')} value={text} onChange={(e) => setText(e.target.value)} /></label>
    <div style={{ position: 'relative' }}>
      {chosen.length ? <div className="row g8 wrap" style={{ minHeight: 40 }}><b>{trx('{0} selected', chosen.length)}</b><Money c={sum(chosen)} /><span className="sp" />
        <label className="chip" style={{ height: 40, borderRadius: 8, fontSize: 14 }}><Icon n="tag" s={18} /><span className="sr">{tr('Change category')}</span><span className="in" style={{ border: 0, padding: 0, background: 'none', fontSize: 14 }}><select value="" onChange={(e) => { s.setCategory(chosen.map((t) => t.id), e.target.value); setPicked(new Set()); }}><option value="" disabled>{tr('Change category')}</option>{pickable(true).map((c) => <option key={c}>{c}</option>)}</select></span><Icon n="chevron-down" s={16} /></label>
        <Button look="sm r" icon="trash-2" onClick={() => { s.deleteTxs(chosen.map((t) => t.id), tr('{0} {1} deleted', chosen.length, chosen.length === 1 ? tr('transaction was') : tr('transactions were'))); setPicked(new Set()); }}>{tr('Delete')}</Button><Button look="sm q" onClick={() => setPicked(new Set())}>{tr('Cancel')}</Button></div>
        : <div className="row g8 wrap"><button type="button" className={`chip ${active ? 'on' : ''}`} style={{ height: 36, borderRadius: 8 }} aria-expanded={asking} onClick={() => setAsking(true)}><Icon n="sliders-horizontal" s={16} /><b>{trx('Filters{0}', active ? ` · ${active}` : '')}</b></button>
          {chip(tr('All'), !active, NO_FILTER)}{chip(tr('Income'), filter.type === 'income', { type: filter.type === 'income' ? 'all' : 'income' })}{chip(tr('Expense'), filter.type === 'expense', { type: filter.type === 'expense' ? 'all' : 'expense' })}{chip(tr('Recurring'), filter.repeats, { repeats: !filter.repeats })}{chip(tr('Installments'), filter.installments, { installments: !filter.installments })}{chip(tr('No allocation'), filter.unplanned, { unplanned: !filter.unplanned })}
          {text && <button type="button" className="chip on" style={{ height: 36 }} onClick={() => setText('')}>“{text}” <Icon n="x" s={14} /><span className="sr">{tr('clear search')}</span></button>}
          <span className="sp" /><button type="button" className="chip" style={{ height: 36, borderRadius: 8 }} onClick={() => setOldest(!oldest)}><Icon n="arrow-down-up" s={16} />{oldest ? tr('Oldest first') : tr('Newest first')}</button></div>}
      {asking && <Popover label={tr('Filters')} onClose={() => setAsking(false)} style={{ left: 0, top: 44, width: 360, maxWidth: '100%', padding: 20, display: 'flex', flexDirection: 'column', gap: 16 }}>
        <div className="row"><b className="t-md sp">{tr('Filters')}</b><button type="button" className="lk" onClick={() => setFilter(NO_FILTER)}>{tr('Clear')}</button></div>
        <div className="fld"><span>{tr('Type')}</span><Seg label={tr('Type')} value={filter.type} onChange={(type) => set({ type })} options={[['all', tr('All')], ['income', tr('Income')], ['expense', tr('Expense')]]} /></div>
        <Select label={tr('Category')} value={filter.cat} onChange={(cat) => set({ cat })} options={[['', tr('All categories')], ...Object.keys(CATEGORIES).map((c) => [c, c] as [string, string])]} />
        <Select label={tr('Payment Method')} value={filter.method} onChange={(m) => set({ method: m as Filter['method'] })} options={[['all', tr('All')], ['cash', tr('Cash / Debit')], ['card', tr('Credit Card')]]} />
        <div className="row"><div className="sp"><div className="xs mut">{tr('Filtered total')}</div><Money c={sum(list)} className={sum(list) < 0 ? 'rd' : 'gr'} /></div><Button look="sm" onClick={() => setAsking(false)}>{tr('Done')}</Button></div></Popover>}
    </div>
    {found && !!list.length && <p className="row g8 wrap" role="status"><b>{trx('{0} found in all months', found.next.length + done.length)}</b>{done.length > 0 && <span className="mut">{trx('Total until today {0}', s.about && tr('≈ '))}<Money c={sum(done)} /></span>}</p>}
    {!list.length ? <div className="card"><Empty>{found ? tr('Nothing found in any month{0}.', active ? tr(' with these filters') : '') : filtered ? tr('Nothing matches these filters.') : tr('No transactions in {0} yet.', monthName(s.month))}</Empty></div> : <>
      <div className="card scr hide-s" style={{ flex: 'none' }}><table className="tb" style={{ minWidth: 720 }}><thead><tr><th style={{ width: s.can ? 40 : 12 }}>{s.can && <Check label={tr('Select all')} on={can.length > 0 && can.every((t) => picked.has(t.id))} onChange={(on) => setPicked(new Set(on ? can.map((t) => t.id) : []))} />}</th><th scope="col" style={{ width: (s.real?.people.length ? 120 : 88) + (found ? 32 : 0) }}>{tr('Day')}</th><th scope="col">{tr('Transaction')}</th><th scope="col" className="hide-m">{tr('Category')}</th><th scope="col" className="r">{tr('Amount')}</th>{!filtered && <th scope="col" className="r">{tr('Balance after')}</th>}</tr></thead>
        {parts.map(([name, rows]) => <tbody key={name}>{name && <tr className="part"><th colSpan={5} scope="rowgroup">{name}</th></tr>}{rows.map((t, i) => <Fragment key={t.id}>{!found && turnsAt(rows, i, s.today) && <tr className="turn" aria-hidden><td colSpan={6} /></tr>}<tr className={`hit ${picked.has(t.id) ? 'sel' : ''}`} onClick={() => openRow(t, s.open)}><td>{free(t) && <Check label={tr('Select {0}', t.title)} on={picked.has(t.id)} onChange={(on) => toggle(t.id, on)} />}</td><td className="mut" style={{ whiteSpace: 'nowrap' }}><span className="row g8">{!!s.real?.people.length && <span style={{ width: 24, display: 'inline-flex' }}><By t={t} s={24} /></span>}<span>{found ? dateLabel(t.date) : dayNumber(t.date)}</span></span></td>
          <td><div className="row"><Box {...look(t.cat, t.transfer)} off={off(t)} /><button type="button" className="b" style={{ textAlign: 'left' }}>{t.title}{t.at && <span className="xs mut" style={{ display: 'block', fontWeight: 400 }}>{t.at}</span>}</button>{t.repeats && <span className="mut" title={tr('Repeats')}><Icon n="reload" s={16} /></span>}{t.installment && <span className="xs mut">({t.installment.join('/')})</span>}{t.whole && <span className="xs mut">{trx('{0}x', t.whole)}</span>}{t.early && <span className="xs mut">{tr('Paid early')}</span>}{t.refunded && <span className="xs mut">{tr('Cancelled')}</span>}</div></td>
          <td className="mut hide-m">{t.transfer ? tr('Transfer') : t.cat}{off(t) && <span className="xs">{tr(' (no allocation)')}</span>}</td><td className="r"><span className="row g8" style={{ justifyContent: 'flex-end' }}>{t.fx && <span className="xs mut v n" title={tr('Received in {0}', t.fx.cur)}>{cash(t.fx.cents, t.fx.cur)}</span>}<Amount t={t} /></span></td>{!filtered && <td className="r mut">{t.card ? <span className="xs">{tr('On the card')}</span> : <Money c={t.after} className="n" sign />}</td>}</tr></Fragment>)}</tbody>)}</table></div>
      {parts.map(([name, rows]) => <div key={name} className="card only-s" style={{ flexDirection: 'column', flex: 'none' }}>{name && <b className="xs mut part">{name}</b>}{rows.map(found ? (t) => <TxRow key={t.id} t={t} full /> : monthRow(rows, s.today))}</div>)}</>}
    {done.length > most && <Button look="sm o" onClick={() => setMost(most + MOST)}>{tr('Show more')}</Button>}
  </>;
}
/** Rows of a search that are drawn at once. */
const MOST = 200;

const TABS = [['/budgets', tr('Month plan')], ['/budgets/history', tr('History')], ['/budgets/monthly', tr('Monthly budgets')], ['/budgets/tags', tr('Tags')]];
export function Budgets({ path }: { path: string }) {
  const { can, mine, data } = useStore(), tags = data.tags.length > 0 || (can && !mine);
  return <><nav className="tabs scr" aria-label={tr('Budgets')}>{TABS.filter(([to]) => to !== '/budgets/tags' || tags).map(([to, t]) => <a key={to} href={to} ref={to === path ? (e) => { const n = e?.parentElement; if (n) n.scrollLeft = Math.max(0, e.offsetLeft + e.offsetWidth - n.clientWidth); } : undefined} aria-current={to === path ? 'page' : undefined} onClick={(e) => { e.preventDefault(); go(to); }}>{t}</a>)}</nav>
    {path === '/budgets/history' ? <History /> : path === '/budgets/monthly' ? <Monthly /> : path === '/budgets/tags' && tags ? <Tags /> : <Plan />}</>;
}
function PlanRow({ cat, children }: { cat: string; children: ReactNode }) {
  const s = useStore();
  return <button type="button" {...useSlice(cat)} onClick={() => s.open({ kind: 'allocationDetails', cat })}>{children}</button>;
}
function Plan() {
  const s = useStore();
  const tagOf = useTagOf();
  const groups = [...s.data.tags, { id: '', name: s.data.tags.length ? tr('Untagged') : tr('Allocations'), color: '#7E807E' }].map((g) => ({ ...g, list: s.plan.allocations.filter((a) => tagOf(a.cat).id === g.id) })).filter((g) => g.list.length);
  const sum = (x: number[]) => x.reduce((a, b) => a + b, 0);
  // Repeating expenses without an allocation have their own list. A category they cover in full is not said twice.
  const without = s.all ? [] : missing(s.seen, s.month, s.today, s.main.id), outside = s.plan.outside.filter((o) => sum(without.filter((m) => m.cat === o.cat).map((m) => m.cents)) < o.used);
  return <div className="cols mr"><div className="col g20">{groups.map((g) => <section className="card" key={g.name}><div className="ch"><span className="dot" style={{ background: g.color }} /><h2 className="cap">{g.name}</h2><span className="count">{g.list.length}</span><span className="sp" /><span className="xs mut v n">{cash(sum(g.list.map((a) => a.used)))} / {cash(sum(g.list.map((a) => a.planned)))}</span></div>
    {g.list.map((a) => <PlanRow key={a.cat} cat={a.cat}><Box {...look(a.cat)} /><span className="tx" style={{ flex: '1 0 130px' }}><b>{a.cat}</b>{s.seen.about?.[s.month]?.[a.cat]?.every && <span className="xs mut">{s.seen.about[s.month][a.cat].every}</span>}<span className="xs mut only-s v n">{cash(a.used)} / {cash(a.planned)}</span></span><span className="hide-s" style={{ flex: '0 1 200px', minWidth: 60 }}><Bar part={a.planned ? a.used / a.planned : 2} /></span><span className="xs mut v n hide-s" style={{ width: 140, textAlign: 'right' }}>{cash(a.used)} / {cash(a.planned)}</span><span style={{ minWidth: 96, textAlign: 'right' }}><Money c={a.planned - a.used} /></span><Arrow up={a.planned >= a.used} /></PlanRow>)}</section>)}
    {!groups.length && <div className="card"><Empty>{trx('No allocations in {0} yet.', monthName(s.month))}</Empty></div>}</div>
    <div className="col g20"><BudgetCard />{without.length > 0 && <Panel title={tr('Repeating, no allocation')} n={without.length} end={<Money c={sum(without.map((m) => m.cents))} />}>{without.map((m) => <MissingRow key={m.key} m={m} />)}</Panel>}{outside.length > 0 && <Panel title={tr('Spent outside the plan')} n={outside.length} end={<Money c={sum(outside.map((o) => o.used))} />}>{outside.map((o) => <div className="li" key={o.cat}><Box {...look(o.cat)} off /><span className="tx"><b>{o.cat}</b><span className="xs mut">{tr('No allocation')}</span></span><Money c={o.used} />{s.can && <button type="button" className="lk" onClick={() => s.open({ kind: 'allocation', cat: o.cat })}>{tr('Create')}</button>}</div>)}</Panel>}</div></div>;
}
function History() {
  const s = useStore();
  const [range, setRange] = useState<'6' | '12'>('6');
  const now = monthOf(s.today);
  const past = useHistory(now, Number(range)).filter((h) => h.budget);
  const done = past.filter((h) => h.m < now);
  const top = Math.max(...past.map((h) => Math.max(h.used, h.budget)), 1) * 1.08;
  const good = done.filter((h) => h.used <= h.budget).length;
  let streak = 0;
  for (const h of [...done].reverse()) { if (h.used > h.budget) break; streak++; }
  const current = planOf(s.seen, now, s.main.id);
  const inside = current.allocations.reduce((a, x) => a + x.used, 0);
  const H = 240;
  const tile = (i: string, t: string, v: ReactNode, d: string) => <div className="card pad"><div className="row mut g8"><Icon n={i} s={18} /><span className="cap">{t}</span></div><p className="t-md" style={{ marginTop: 10 }}>{v}</p><p className="mut">{d}</p></div>;
  return <>
    <Seg label={tr('How many months')} value={range} onChange={setRange} options={[['6', '6M'], ['12', '12M']]} />
    <div className="row wrap">{[['var(--mag)', tr('Spent'), 12], ['var(--red)', tr('Over'), 12], ['var(--g700)', tr('Plan'), 2]].map(([c, t, h]) => <span key={t} className="row xs mut" style={{ gap: 6 }}><span style={{ width: 14, height: h, borderRadius: h === 2 ? 0 : 3, background: c as string }} />{t}</span>)}</div>
    <div className="cols mr"><section className="card pad" aria-label={tr('Spent and planned for each month')}><div style={{ display: 'flex', height: H, position: 'relative', borderBottom: '1px solid var(--g400)' }}>{past.map((h) => <button key={h.m} type="button" onClick={() => { s.setMonth(h.m); go('/budgets'); }} aria-label={s.hide ? monthLabel(h.m) : tr('{0}: spent {1} of {2}', monthLabel(h.m), cash(h.used), cash(h.budget))} title={s.hide ? undefined : tr('{0} of {1}', cash(h.used), cash(h.budget))} style={{ flex: 1, position: 'relative', background: h.m === now ? 'var(--lowmag)' : undefined }}><span className="grow" style={{ position: 'absolute', bottom: 0, left: '22%', right: '22%', height: (h.used / top) * H, borderRadius: '6px 6px 0 0', background: h.used > h.budget ? `linear-gradient(var(--red) ${((h.used - h.budget) / h.used) * 100}%,var(--mag) 0)` : 'var(--mag)' }} /><span style={{ position: 'absolute', left: '10%', right: '10%', bottom: (h.budget / top) * H, height: 2, background: 'var(--g700)' }} /></button>)}</div><div style={{ display: 'flex', marginTop: 8 }}>{past.map((h) => <span key={h.m} style={{ flex: 1, textAlign: 'center' }} className={`xs ${h.m === now ? 'b acc' : 'mut'}`}>{monthShort(h.m)}</span>)}</div></section>
      <Panel title={`${monthName(now)} ${now.slice(0, 4)}`} end={<span className="pill a">{tr('In progress')}</span>}><div className="pad" style={{ paddingBottom: 8 }}><div className="mut">{tr('Spent so far or planned')}</div><div className="t-lg"><Money roll c={current.used} /></div><div className="mut">{tr('of ')}<span className="v n">{cash(current.budget)}</span></div></div><Facts rows={[[tr('Inside allocations'), <Money c={inside} />], [tr('Outside allocations'), <Money c={current.used - inside} />], [current.used > current.budget ? tr('Over the budget') : tr('Still in the budget'), <Money c={current.budget - current.used} />]]} /></Panel></div>
    {done.length > 0 && <div className="cols c3">{tile('check', tr('On plan'), tr('{0} of {1} months', good, done.length), good === done.length ? tr('No month went over.') : tr('{0} went over the budget.', done.length - good))}{tile('chart-line', tr('Usual range'), <span className="v">{trx('{0} to {1}', short(Math.min(...done.map((h) => h.used))), short(Math.max(...done.map((h) => h.used))))}</span>, tr('All the finished months are in here.'))}{tile('history', tr('Streak'), streak === 1 ? tr('1 month') : tr('{0} months', streak), tr('In a row inside the budget, until now.'))}</div>}
  </>;
}
function Monthly() {
  const s = useStore();
  const now = monthOf(s.today);
  // Someone new has no budget yet, so this month and the next ones are always here to fill in.
  const can = s.can, far = addMonths(now, 5);
  const months = [...new Set([...Object.keys(s.seen.budgets).filter((m) => !s.all || m <= far), ...(can ? Array.from({ length: 6 }, (_, k) => addMonths(now, k)) : [])])].sort();
  const row = (m: Month) => { const p = planOf(s.seen, m, s.main.id); return <MonthlyRow key={`${m}${p.budget}`} m={m} used={p.spent} budget={p.budget} now={m === now} />; };
  return <><div className="bn m" hidden={!s.can}><span className="acc"><Icon n="info" /></span><span className="sp">{s.view ? tr('Click an amount to change the plan of “{0}”.', s.view.name) : s.all ? tr('Click an amount to change the total for all wallets, or what each wallet gets.') : tr('Click an amount to change it. Press Enter to save.')}</span></div>
    <div className="card scr"><table className="tb" style={{ minWidth: 520 }}><thead><tr><th scope="col">{tr('Month')}</th><th scope="col">{tr('Budget')}</th><th scope="col">{tr('Spent')}</th><th scope="col" className="hide-s">{tr('Progress')}</th></tr></thead><tbody>{months.map(row)}</tbody></table></div></>;
}
function MonthlyRow({ m, used, budget, now }: { m: Month; used: number; budget: number; now: boolean }) {
  const s = useStore();
  const was = budget ? plain(budget) : '';
  const [text, setText] = useState(was);
  const save = () => { const c = parseMoney(text); if (c && c !== budget) s.setBudget(m, c); else setText(was); };
  return <tr className={now ? 'sel' : ''}><td><span className="row g8 nw">{monthName(m)} {m.slice(0, 4)}{now && <span className="pill a hide-s">{tr('In progress')}</span>}</span></td><td>{!s.can ? <Money c={budget} /> : s.all ? <button type="button" className="lk" aria-label={tr('Budget for {0} {1}', monthName(m), m.slice(0, 4))} onClick={() => s.open({ kind: 'split', month: m, cat: '' })}>{budget ? <Money c={budget} /> : tr('Set a budget')}</button> : <span className="in" style={{ height: 40, width: 132 }}><span className="mut">{sign()}</span><input className="v" inputMode="decimal" aria-label={tr('Budget for {0} {1}', monthName(m), m.slice(0, 4))} value={text} onChange={(e) => setText(e.target.value)} onBlur={save} onKeyDown={(e) => { if (e.key === 'Enter') e.currentTarget.blur(); if (e.key === 'Escape') setText(was); }} placeholder={plain(0)} /></span>}</td><td className="mut">{used ? <Money c={used} className="n" /> : tr('Nothing yet')}</td><td className="hide-s"><Bar part={budget ? used / budget : 0} /></td></tr>;
}
const LOOK = { Open: 'm', 'Awaiting Payment': 'a', Overdue: 'r', Paid: 'g', Scheduled: 'm' } as const;
export function Cards() {
  const s = useStore();
  const [show, setShow] = useState<'due' | 'all'>('due');
  const list = s.statements.filter((x) => (show === 'all' ? true : x.status === 'Awaiting Payment' || x.status === 'Overdue' || (x.status === 'Open' && x.closing <= addMonths(monthOf(s.today), 1) + '-31')));
  if (show === 'due') list.reverse();
  return <><div className="cols c3">{s.data.cards.filter((c) => !c.gone).map((c) => <div key={c.id}><CardFace {...c} /><p className="mut" style={{ marginTop: 10 }}>{trx('Closes: {0} · Due: {1}', c.closes, c.due)}{c.limit ? <>{tr(' · Limit: ')}<span className="v n">{round(c.limit)}</span></> : ''}</p>{(s.can || canHaveCards(s.data).length > 1) && <p className="row g8" style={{ marginTop: 4 }}>{canHaveCards(s.data).length > 1 && <span className="mut">{trx('Wallet: {0}', (s.data.wallets.find((w) => w.id === ownerOf(s.data, c.accounts)) ?? s.main).name)}</span>}{s.can && <button type="button" className="lk" aria-label={tr('Edit {0}', c.name)} onClick={() => s.open({ kind: 'card', id: c.id })}>{tr('Edit')}</button>}</p>}</div>)}{s.can && <button type="button" onClick={() => s.open({ kind: 'card' })} style={{ height: 190, border: '1px dashed var(--g400)', borderRadius: 12, display: 'flex', flexDirection: 'column', alignItems: 'center', justifyContent: 'center', gap: 8 }} className="b acc"><Icon n="plus" s={24} />{tr('Add Credit Card')}</button>}</div>
    <Panel title={tr('Statements')} n={list.length}>
      <div style={{ padding: '12px 20px', borderBottom: '1px solid var(--g300)' }}><Seg label={tr('Which statements')} value={show} onChange={setShow} options={[['due', tr('To pay')], ['all', tr('All#statements')]]} /></div>{list.length ? <div className="scr"><table className="tb" style={{ minWidth: 560 }}><thead><tr><th scope="col">{tr('Card')}</th><th scope="col">{tr('Due date')}</th><th scope="col" className="hide-s">{tr('Transactions')}</th><th scope="col">{tr('Status')}</th><th scope="col" className="r">{tr('Total')}</th></tr></thead><tbody>{list.map((x) => <tr key={x.id} className="hit" onClick={() => go(`/cards/${x.id}`)}><td><button type="button" className="b" style={{ textAlign: 'left' }}>{x.card.name}{canHaveCards(s.data).length > 1 && <span className="xs mut" style={{ display: 'block', fontWeight: 400 }}>{cardWallet(s.data, x.card, monthOf(x.closing))}</span>}</button></td><td>{dateLabel(x.due)}</td><td className="mut hide-s">{x.txs.length}</td><td><span className={`pill ${LOOK[x.status]}`}>{tr(x.status)}</span></td><td className="r"><Money c={x.charged} /></td></tr>)}</tbody></table></div> : <Empty>{tr('Nothing to pay.')}</Empty>}</Panel></>;
}
export function StatementScreen({ id }: { id: string }) {
  const s = useStore();
  const x = s.statements.find((y) => y.id === id);
  const [oldest, setOldest] = useState(true);
  if (!x) return <div className="card"><Empty>{tr('This statement has no transactions.')}</Empty></div>;
  const list = oldest ? x.txs : [...x.txs].reverse();
  const planned = x.paidOn;
  return <div className="cols ml"><div className="col g20"><CardFace {...x.card} /><div className="card"><Facts rows={[...(canHaveCards(s.data).length > 1 ? [[tr('Wallet'), cardWallet(s.data, x.card, monthOf(x.closing))] as [string, string]] : []), [tr('Closing Date'), dateLabel(x.closing)], [tr('Due Date'), dateLabel(x.due)], [tr('Status'), <span className={`pill ${LOOK[x.status]}`}>{tr(x.status)}</span>], ...(planned ? [[x.status === 'Paid' ? tr('Paid on') : tr('Scheduled for'), dateLabel(planned)] as [string, string]] : []), ...(x.total !== x.charged ? [[tr('Credit from earlier statements'), <Money c={x.charged - x.total} sign />] as [string, ReactNode]] : []), [tr('Total'), <Money c={x.charged} />]]} /></div>
    {!s.can ? null : planned ? <Button look="w o" onClick={() => s.unpay(id)}>{x.status === 'Paid' ? tr('Mark as not paid') : tr('Cancel the schedule')}</Button> : <Button look="w" onClick={() => s.open({ kind: 'pay', id })}>{tr('Pay Statement')}</Button>}</div>
    <Panel title={tr('Transactions')} n={x.txs.length} end={<button type="button" className="lk" onClick={() => setOldest(!oldest)}>{oldest ? tr('Oldest first') : tr('Newest first')}</button>}>{list.map((t) => <TxRow key={t.id} t={t} full />)}</Panel></div>;
}

/** What a wallet has today: rows after today do not count yet. */
export const useNow = () => { const s = useStore(); return (id: string) => ledger(s.data, id, s.today).filter((t) => t.date <= s.today).at(-1)?.after ?? s.data.wallets.find((w) => w.id === id)!.opening; };
export const useInMain = () => { const s = useStore(); return (cents: number, cur: string) => (cur === s.main.currency ? cents : s.data.rates[cur] ? convert(cents, cur, s.data.rates[cur]) : null); };
export function Wallets() {
  const s = useStore();
  const now = useNow();
  const inMain = useInMain();
  const total = s.data.wallets.reduce((a, w) => a + (inMain(now(w.id), w.currency) ?? 0), 0);
  const other = s.data.wallets.map((w) => w.currency).filter((c, k, all) => c !== s.main.currency && all.indexOf(c) === k), unknown = other.filter((c) => !s.data.rates[c]);
  const income = s.data.txs.filter((t) => t.cents > 0 && !t.transfer && !t.card && !t.unlisted && monthOf(t.date) === monthOf(s.today)).sort((a, b) => a.date.localeCompare(b.date)), cur = (t: { wallet: string }) => s.data.wallets.find((w) => w.id === t.wallet)!.currency, worth = (list: typeof income) => list.reduce((a, t) => a + (inMain(t.cents, cur(t)) ?? 0), 0);
  const moves = s.data.txs.filter((t) => t.transfer && t.cents > 0 && t.date <= s.today).sort((a, b) => b.date.localeCompare(a.date));
  return <div className="cols mr"><div className="col g20"><section className="dk" style={{ paddingBottom: 24 }}><div className="row wrap"><span className="mut">{other.length ? tr('Approximate total') : tr('All wallets')}</span><span className="sp" /><span className="xs mut">{!other.length ? '' : unknown.length ? tr('Without {0}: no rate yet', unknown.join(', ')) : s.real ? tr('Estimate at the rates of your latest transfers') : tr('Estimate at a made-up rate: {0}', rateText(other[0], s.data.rates[other[0]]))}</span></div><div className="t-lg" style={{ marginTop: 4 }}>{other.length > 0 && tr('≈ ')}<Money roll c={total} sign /></div></section>
    <Panel title={tr('Your wallets')} n={s.data.wallets.length} end={s.manages && <button type="button" className="lk" onClick={() => s.open({ kind: 'wallet' })}>{tr('New wallet')}</button>}>{s.data.wallets.map((w) => <button key={w.id} type="button" className="li" style={{ minHeight: 72 }} onClick={() => go(`/wallets/${w.id}`)}><Box big n={currencyIcon(w.currency)} /><span className="tx"><b>{w.name}</b><span className="xs mut">{currencyName(w.currency)}{w.main ? tr(' · main wallet') : ''}</span></span><span style={{ textAlign: 'right' }}><Money c={now(w.id)} cur={w.currency} sign />{w.currency !== s.main.currency && inMain(now(w.id), w.currency) != null && <span className="xs mut v n" style={{ display: 'block', fontSize: 12, lineHeight: '16px' }}>≈ {cash(inMain(now(w.id), w.currency)!)}</span>}</span><span className="mut"><Icon n="chevron-right" s={18} /></span></button>)}</Panel></div>
    <div className="col g20"><Panel title={tr('Income in {0}', monthName(monthOf(s.today)))}><div className="pad"><div className="t-lg"><Money roll c={worth(income)} /></div><p className="xs mut"><span className="v n">{cash(worth(income.filter((t) => t.date > s.today)))}</span>{tr(' still to come')}</p></div>{income.map((t) => <TxRow key={t.id} t={t} cur={cur(t)} />)}</Panel>
      <Panel title={tr('Last transfers')}><Rows list={moves} first={4}>{(t) => { const w = s.data.wallets.find((y) => y.id === t.wallet)!; return <div className="li" key={t.id}><Box n="arrow-right-left" /><span className="tx"><b>{trx('{0} to {1}#move', t.from ?? t.title.replace(/^(From|De|Do) /, ''), w.name)}</b><span className="xs mut">{dateLabel(t.date)}</span></span><Money c={t.cents} cur={w.currency} /></div>; }}</Rows>{!moves.length && <Empty>{tr('No transfers yet.')}</Empty>}</Panel></div></div>;
}
export function WalletScreen({ id }: { id: string }) {
  const s = useStore();
  const now = useNow(), inMain = useInMain();
  const [asking, setAsking] = useState(false);
  const w = s.data.wallets.find((y) => y.id === id), held = s.data.txs.filter((t) => t.wallet === id && !t.card), cards = s.data.cards.filter((c) => !c.gone && ownerOf(s.data, c.accounts) === id), inside = held.length, moves = held.filter((t) => t.move).length;
  if (!w) return <div className="card"><Empty>{tr('This wallet does not exist.')}</Empty></div>;
  const every = listed(s.data, id, s.today), rows = every.filter((t) => t.date <= s.today).reverse(), next = every.filter((t) => t.date > s.today);
  return <div className="cols ml"><div className="col g20"><section className="dk" style={{ paddingBottom: 24 }}><div className="mut">{tr('Balance today')}</div><div className="t-lg"><Money roll c={now(id)} cur={w.currency} sign /></div>{w.currency !== s.main.currency && inMain(now(id), w.currency) != null && <div className="mut v n">≈ {cash(inMain(now(id), w.currency)!)}</div>}</section><div className="card"><Facts rows={[[tr('Currency'), `${currencyName(w.currency)} (${w.currency})`], [tr('Opening balance'), <Money c={w.opening} cur={w.currency} sign />]]} /></div>
      {s.manages && <div className="row wrap">{w.main && <Button look="sm" icon="sliders-horizontal" onClick={() => s.open({ kind: 'adjust' })}>{tr('Adjust balance')}</Button>}{!(w.main && s.real?.place.kind === 'group') && <Button look="sm o" icon="pencil" onClick={() => s.open({ kind: 'wallet', id })}>{w.main ? tr('Rename') : tr('Edit wallet')}</Button>}{!w.main && <Button look="sm r" icon="trash-2" onClick={() => setAsking(true)}>{tr('Delete')}</Button>}</div>}
      {asking && <div className="bn lines a" role="alert"><span className="am"><Icon n="info" /></span><span className="sp"><b>{trx('Delete {0}?', w.name)}</b><span className="mut" style={{ display: 'block' }}>{inside ? tr('{0} {1} with it.', inside, inside === 1 ? tr('transaction goes') : tr('transactions go')) : tr('It has no transactions.')}{moves ? tr(' {0} {1} also removed from your other wallets, so their balances change.', moves, moves === 1 ? tr('transfer is') : tr('transfers are')) : ''}{cards.map((c) => tr(' {0} goes to {1} from the statement due {2}. What it paid for before leaves your totals.', c.name, s.main.name, dateLabel(firstOpen(s.data, c, s.today).due))).join('')}</span><span className="row g8" style={{ marginTop: 10 }}><Button look="sm r" onClick={() => { go('/wallets'); s.deleteWallet(id, w.name); }}>{tr('Delete wallet')}</Button><Button look="sm q" onClick={() => setAsking(false)}>{tr('Cancel')}</Button></span></span></div>}</div>
    <div className="col g20">{!w.main && <WalletPlan id={id} />}{next.length > 0 && <Panel title={tr('Coming up')} n={next.length}><Rows key={id} list={next} first={3}>{(t) => <TxRow key={t.id} t={t} full cur={w.currency} />}</Rows></Panel>}<Panel title={tr('Latest transactions')} n={rows.length}><Rows key={id} list={rows} first={40}>{(t) => <TxRow key={t.id} t={t} full cur={w.currency} />}</Rows>{!rows.length && <Empty>{tr('Nothing here yet.')}</Empty>}</Panel></div></div>;
}

/** The way back: what the phones had, without anything the web did. */
function TakeBack() {
  const s = useStore(), group = s.real?.place.kind === 'group', [step, setStep] = useState<'' | 'ask' | 'busy'>('');
  return <div className="bn lines" style={{ margin: '0 20px 16px' }}><span className="acc"><Icon n="history" /></span><span className="sp"><b>{group ? tr('Take back everything you changed on the web') : tr('Take back everything the web changed')}</b><span className="mut" style={{ display: 'block' }}>{group ? tr('The group goes back to what the phones saved. What other people change stays.') : tr('Your data goes back to what your phones saved. What you add on a phone stays.')}</span>
    <span className="row g8" style={{ marginTop: 10 }}>{step === 'ask' ? <><Button look="sm r" onClick={async () => { setStep('busy'); await s.takeBack(); setStep(''); }}>{tr('Yes, take it all back')}</Button><Button look="sm q" onClick={() => setStep('')}>{tr('Cancel')}</Button></> : <Button look="sm o" disabled={step === 'busy'} onClick={() => setStep('ask')}>{step === 'busy' ? tr('Taking it back…') : tr('Take back')}</Button>}</span></span></div>;
}
/** How people get into a group, from here. */
function FamilyPanel() {
  const s = useStore(), group = s.real?.place.kind === 'group', other = s.places.find((p) => p.kind === 'group');
  if (!s.real || (!s.join && !group)) return null;
  return <Panel title={tr('Family group')}><div className="pad col g16">
    {s.real.invite ? <div className="row wrap"><p className="sp mut" style={{ minWidth: 220 }}>{tr('Invite someone who uses the website or Android, and choose what they see. They need a Google account.')}</p><Button look="sm" icon="user-plus" onClick={() => s.open({ kind: 'invite' })}>{tr('Invite someone')}</Button></div>
      : s.mine ? <p className="mut">{trx('You see a part of this group. {0} chose what you see.', s.mine.from || tr('The owner'))}</p> : group ? <p className="mut">{tr('Only the owner of this group can invite people on the website.')}</p>
        : other ? <div className="row wrap"><p className="sp mut" style={{ minWidth: 220 }}>{tr('To invite someone, open your family group first.')}</p><Button look="sm o" icon="users" onClick={() => s.goTo?.(other)}>{trx('Open {0}', other.name)}</Button></div>
          : !s.makes && <p className="mut">{tr('A family group starts on a phone. On the iPhone, open the group and turn on “Also keep in Google Drive”. Then you can open it here and invite people.')}</p>}
    {s.makes && <div className="row wrap"><p className="sp mut" style={{ minWidth: 220 }}>{tr('A new group is its own space, with its own balance and budgets. If you have a group on your iPhone, turn on “Also keep in Google Drive” there instead.')}</p><Button look="sm o" icon="plus" onClick={() => s.open({ kind: 'group' })}>{tr('New family group')}</Button></div>}
    {s.join && <div><p className="b" style={{ marginBottom: 8 }}>{tr('Did someone invite you?')}</p><LinkField onInvite={async (i) => { if (s.saver?.unsent) await s.saver.send(); if (!s.saver?.unsent) s.join!(i); }} /></div>}
  </div></Panel>;
}
const BAD = { file: tr('This file is not a backup of Nituva on the web, or it is damaged. A backup from a phone opens on the phone.'), newer: tr('This backup was made by a newer version of Nituva. Load this page again, then try once more.'), other: tr('This backup is from another account.') };
/** Personal in a file, and back. */
function Backups() {
  const s = useStore(), pick = useRef<HTMLInputElement>(null), [held, setHeld] = useState<{ b: Backup; p: Plan } | null>(null), [wrong, setWrong] = useState('');
  const take = async (file?: File) => { setWrong(''); setHeld(null); if (!file) return; try { const b = readBackup(await file.text(), s.saver!.space); setHeld({ b, p: planRestore(s.saver!.tables, b.tables) }); } catch (e) { setWrong(e instanceof BadBackup ? BAD[e.why] : BAD.file); } };
  const span = held && spanOf(held.b), same = held && !held.p.changes.length;
  return <Panel title={tr('Backups')}><div className="pad col g16">
    <p className="mut">{tr('A backup is a file on this computer with everything in your Personal. It is not locked, so keep it in a safe place.')}</p>
    <input ref={pick} type="file" accept=".json,application/json" hidden onChange={(e) => { void take(e.target.files?.[0]); e.target.value = ''; }} />
    {held ? <div className="bn lines a" role="alert"><span className="am"><Icon n="info" /></span><span className="sp"><b style={{ display: 'block' }}>{same ? tr('Everything is already as in this backup') : tr('Restore the backup of {0}?', clock(new Date(held.b.at)))}</b>
      {span && <span style={{ display: 'block' }}>{held.b.transactions === 1 ? tr('It has 1 transaction, of {0}.', dateLabel(span[0])) : tr('It has {0} transactions, from {1} to {2}.', held.b.transactions, dateLabel(span[0]), dateLabel(span[1]))}</span>}
      {!same && <span style={{ display: 'block' }}>{tr('Rows that come back: {0}. Rows that change: {1}. Newer rows that go away: {2}.', held.p.back, held.p.changed, held.p.gone)} {tr('It also changes your phones at their next sync. What you have now is saved in a file first.')}</span>}
      <span className="row wrap g8" style={{ marginTop: 10 }}>{!same && <Button look="sm r" onClick={() => { const { changes } = held.p; setHeld(null); s.restore(changes); }}>{tr('Restore')}</Button>}<Button look="sm q" onClick={() => setHeld(null)}>{same ? tr('Close') : tr('Cancel')}</Button></span></span></div>
      : <div className="row wrap g8"><Button look="sm" onClick={() => s.saveBackup()}>{tr('Back up now')}</Button><Button look="sm o" onClick={() => pick.current?.click()}>{tr('Restore from a file')}</Button></div>}
    {wrong && <p className="rd" role="alert">{wrong}</p>}
  </div></Panel>;
}
/** This person's photo, and the way to choose another. */
function OwnPhoto() {
  const s = useStore(), pick = useRef<HTMLInputElement>(null), [wrong, setWrong] = useState(false);
  const face = s.photo ? <img className="av" src={s.photo} width={56} height={56} alt="" /> : <span className="ini" style={{ width: 56, height: 56, fontSize: 28 }}>{s.me.name[0]?.toUpperCase()}</span>;
  if (!s.me.id) return face;
  const take = async (file?: File) => { setWrong(false); if (file) try { await s.setPhoto(file); } catch { setWrong(true); } };
  return <>{face}<input ref={pick} type="file" accept="image/*" hidden onChange={(e) => { void take(e.target.files?.[0]); e.target.value = ''; }} />
    <span className="row g8 wrap" style={{ order: 2 }}><Button look="sm o" onClick={() => pick.current?.click()}>{s.photo ? tr('Change photo') : tr('Add a photo')}</Button>{s.photo && <Button look="sm q" onClick={() => void s.setPhoto(null)}>{tr('Remove photo')}</Button>}</span>
    {wrong && <p className="rd" role="alert" style={{ order: 3, width: '100%' }}>{tr('This picture could not be opened. Try a JPEG or PNG.')}</p>}
    <p className="xs mut" style={{ order: 4, width: '100%' }}>{tr('The people of your family groups see your photo. Your name comes from your Google account.')}</p></>;
}
const clock = (d: Date) => d.toLocaleString(LOCALE, { month: 'short', day: 'numeric', hour: 'numeric', minute: '2-digit' });
export function Settings({ logout, bell }: { logout: () => void; bell: Bell }) {
  const s = useStore();
  const keys = [...(s.can ? [[tr('New transaction'), 'N']] : []), [tr('Search'), '/'], [tr('Previous and next month'), ''], [tr('Hide values'), 'H']];
  return <div className="col g20" style={{ maxWidth: 720 }}>
    <div className="card pad row wrap"><OwnPhoto /><div className="sp" style={{ minWidth: 0 }}><b className="t-md">{s.me.name}</b><p className="mut" style={{ overflowWrap: 'anywhere' }}>{trx('{0} · signed in with Google', s.me.email)}</p></div></div>
    <PeopleCard />
    <FamilyPanel />
    {s.real ? <Panel title={s.own ? tr('Your data in Google Drive') : tr('Your data from Google Drive')} end={s.own ? undefined : <span className="pill m">{tr('Only viewing')}</span>}>
      <Facts rows={[[tr('Showing'), s.real.place.name], [tr('Read at'), clock(s.real.readAt)], [s.own ? tr('Last change before that') : tr('Last change sent by a phone'), s.real.sentAt ? clock(new Date(s.real.sentAt)) : tr('Unknown')], [tr('Transactions'), s.real.counts.transactions.toLocaleString(LOCALE)], [tr('Currency'), s.real.currencyKnown ? s.main.currency : tr('{0} (no phone saved it, so this is a guess)', s.main.currency)]]} />
      {s.real.missing > 0 && <p className="mut pad" style={{ paddingTop: 0 }}>{trx('{0} {1} could not be read yet, so some changes may be missing.', s.real.missing, s.real.missing === 1 ? tr('file') : tr('files'))}</p>}
      {s.own && <p className="mut" style={{ padding: '0 20px 12px' }}>{s.real.place.kind === 'group' ? s.mine ? tr('What you save here goes to your part of this group in Google Drive. The others get it when the owner opens Nituva.') : tr('What you save here goes to your own file of this group in Google Drive. People on iCloud get it when the owner’s iPhone syncs.') : tr('To use the same data on a phone, sign in to Nituva there with this same Google account, then connect Google Drive in Settings, Sync.')}</p>}
      <p className="xs mut" style={{ padding: '0 20px 16px' }}>{tr('To see newer changes from a phone, read again.')}</p>
      {s.own && !s.mine && !(s.real.place.kind === 'personal' && s.real.place.space.web) && <TakeBack />}
      <div className="row wrap" style={{ padding: '0 20px 20px' }}><Button look="sm" icon="refresh-cw" onClick={() => s.leave?.(false)}>{tr('Read again')}</Button><Button look="sm q" icon="cloud-off" onClick={() => s.leave?.(true)}>{tr('Close my data')}</Button></div></Panel>
      : <><div className="bn a"><span className="am"><Icon n="flask-conical" s={22} /></span><div className="sp"><b>{tr('This is a private test with made-up data')}</b><p className="mut">{tr('What you change stays in this tab and goes away when you close it.')}</p></div><Button look="sm q" icon="refresh-cw" onClick={s.reset}>{tr('Start again')}</Button></div>
      {s.leave && <div className="card pad row wrap"><span className="acc"><Icon n="cloud" /></span><div className="sp"><b>{tr('See your own data')}</b><p className="mut">{tr('Open the copy your phone keeps in Google Drive.')}</p></div><Button look="sm" onClick={() => s.leave?.(false)}>{tr('Connect Google Drive')}</Button></div>}</>}
    {s.own && s.can && !s.mine && <Panel title={tr('Bank files')}><button type="button" className="li" onClick={() => go('/import')}><span className="mut"><Icon n="file-up" /></span><span className="tx"><b>{tr('Import from your bank')}</b><span className="xs mut">{tr('A statement or a card bill: PDF, CSV or Excel')}</span></span><Icon n="chevron-right" s={18} /></button></Panel>}
    {s.own && !s.group && <Backups />}
    <NoticesPanel bell={bell} />
    <Panel title={tr('Preferences')}><div className="li"><span className="mut"><Icon n="sun-moon" /></span><span className="tx"><b>{tr('Theme')}</b></span><Seg label={tr('Theme')} value={s.theme as 'system'} onChange={s.setTheme} options={[['system', tr('Computer')], ['light' as 'system', tr('Light')], ['dark' as 'system', tr('Dark')]]} /></div><div className="li"><span className="mut"><Icon n="languages" /></span><span className="tx"><b>{tr('Language')}</b></span><Seg label={tr('Language')} value={LANG} onChange={(v) => void s.setLang(v)} options={[['en', 'English'], ['pt', 'Português']]} /></div></Panel>
    {!s.mine && <Panel title={tr('Categories and tags')}>{[['/categories', 'layout-grid', tr('Categories'), tr('Names, icons, colors and order')], ['/budgets/tags', 'tag', tr('Allocation tags'), tr('Group categories to see what a set costs')]].map(([to, n, t, sub]) => <button key={to} type="button" className="li" onClick={() => go(to)}><span className="mut"><Icon n={n} /></span><span className="tx"><b>{t}</b><span className="xs mut">{sub}</span></span><Icon n="chevron-right" s={18} /></button>)}</Panel>}
    <GuideList />
    <div className="hide-s"><Panel title={tr('Keyboard')}>{keys.map(([t, k]) => <div className="li" key={t} style={{ minHeight: 48 }}><span className="tx">{t}</span>{k ? <span className="kbd">{k}</span> : <><span className="kbd"><Icon n="chevron-left" s={12} /></span><span className="kbd"><Icon n="chevron-right" s={12} /></span></>}</div>)}</Panel></div>
    <div><Button look="sm q" icon="log-out" onClick={logout}>{tr('Logout')}</Button></div></div>;
}
