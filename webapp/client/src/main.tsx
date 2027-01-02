import { tr } from './i18n';
import { Coach } from './coach';
import { StrictMode, useEffect, useRef, useState, type ReactNode } from 'react';
import { createRoot } from 'react-dom/client';
import './nituva.css';
import { addMonths, dateLabel, monthLabel, monthName, monthOf, weekday } from './model';
import { Door, placeId, type Opened, type Place, type Session } from './door';
import { AdjustWindow, FinalWindow, AllocationDetails, AllocationWindow, CardWindow, EarlyWindow, PayWindow, TransferWindow, TxDetails, TxWindow, ChooseWindow, WalletWindow } from './parts';
import { readInvite, type Invite } from './invite';
import { InviteWindow } from './join';
import { AnswerWindow, GroupWindow, MoneyWindow, OutWindow } from './group-windows';
import { ImportPage } from './import-page';
import { LimitedHome } from './limited';
import { People } from './people';
import { RightsWindow } from './rights-window';
import { askKey, forget } from './key';
import { PartWindow, SplitWindow } from './split-windows';
import { go, usePath } from './router';
import { NAV, rememberFirst, Waiting } from './skeleton';
import { ViewWindow } from './view-window';
import { Categories, CategoryWindow, TagWindow } from './categories-page';
import { Budgets, Cards, Home, PlaceButton, Settings, StatementScreen, Transactions, ViewButton, Wallets, WalletScreen } from './screens';
import { BellButton, NoticesDrawer, useBell } from './notices-ui';
import { StoreProvider, useStore, type Me } from './store';
import { Button, Icon, IconButton, Mark, Popover, showIn } from './ui';

// An invite link holds the key of a group. It leaves the address bar before anything else happens.
const linked = readInvite(location.hash);
if (linked) history.replaceState(null, '', '/');

const inside = (path: string, to: string) => (to === '/' ? path === '/' : path === to || path.startsWith(`${to}/`));

async function logout() {
  await fetch('/api/logout', { method: 'POST' });
  sessionStorage.clear();
  forget();
  location.href = '/login';
}

function useTheme(choice: string) {
  const [dark, setDark] = useState(() => matchMedia('(prefers-color-scheme: dark)').matches);
  useEffect(() => { const m = matchMedia('(prefers-color-scheme: dark)'); const f = () => setDark(m.matches); m.addEventListener('change', f); return () => m.removeEventListener('change', f); }, []);
  return choice === 'system' ? (dark ? 'dark' : 'light') : choice;
}

/** Real data that can be changed: whether the last change is in Google Drive yet. */
function SaveNote() {
  const s = useStore(), [busy, setBusy] = useState(false);
  const stopped = s.saving.state === 'stopped' ? s.saving.why : '';
  useEffect(() => {
    const ask = (e: BeforeUnloadEvent) => { if (s.saver?.unsent) e.preventDefault(); };
    addEventListener('beforeunload', ask);
    return () => removeEventListener('beforeunload', ask);
  }, [s.saver]);
  if (!stopped) return <span className="test mine hide-m" role="status" title={tr('Each change goes to your own Google Drive')}><Icon n={s.saving.state === 'saved' ? 'cloud' : 'refresh-cw'} s={14} />{s.saving.state === 'saved' ? tr('Saved in Drive') : tr('Saving…')}</span>;
  const again = async () => {
    if (stopped === 'restarted') { s.leave?.(false); return; }
    setBusy(true);
    try { await s.saver!.send(stopped === 'sign_in' || stopped === 'permission' ? await askKey(s.me) : undefined); } catch { /* the button stays */ }
    setBusy(false);
  };
  return <button type="button" className="test stop" role="alert" disabled={busy} title={WHY[stopped] ?? WHY.network} onClick={again}><Icon n="info" s={14} />{stopped === 'sign_in' ? tr('Sign in again to save') : stopped === 'restarted' ? tr('Open your data again') : tr('Not saved. Try again')}</button>;
}
const WHY: Record<string, string> = {
  sign_in: tr('Google asks you to sign in again. Your changes are waiting in this tab.'), permission: tr('Google did not allow saving. Try again and leave the Google Drive box ticked.'),
  full: tr('Your Google Drive is full. Free some space, then try again. Your changes are waiting in this tab.'), restarted: tr('A phone replaced the copy in Google Drive, so the last changes here were not saved.'),
  network: tr('Google Drive did not answer. Your changes are waiting in this tab.'),
};

function App() {
  const s = useStore();
  const path = usePath();
  const theme = useTheme(s.theme);
  const [text, setText] = useState('');
  const search = useRef<HTMLInputElement>(null);
  const main = useRef<HTMLElement>(null), bell = useBell();
  const [adding, setAdding] = useState(false);
  const statement = path.startsWith('/cards/') ? s.statements.find((x) => x.id === path.slice(7)) : undefined;
  const wallet = path.startsWith('/wallets/') ? s.data.wallets.find((w) => w.id === path.slice(9)) : undefined;

  const adds = s.can && (!s.mine || s.mine.rights.add);
  let title = NAV.find(([to]) => inside(path, to))?.[1] ?? (path === '/settings' ? tr('Settings') : tr('Not found'));
  /** Everywhere that shows the money of a wallet. */
  const switches = !s.mine && s.data.wallets.length > 1 && (path === '/' || path === '/transactions' || inside(path, '/budgets') || !!wallet);
  /** A search looks in every month, so no month is chosen. */
  const searching = path === '/transactions' && !!text.trim();
  let sub = '', back = '', months = true, end: ReactNode = null, screen: ReactNode;
  if (path === '/') { sub = dateLabel(s.today); screen = s.mine ? <LimitedHome /> : <Home />; }
  // Someone who sees a part has no other screens: their sums would be wrong, and they would say it is the group's money.
  else if (s.mine && path !== '/people' && path !== '/settings') { title = tr('Home'); months = false; screen = <p className="mut">{tr('This page is not open to you in this group. ')}<a className="lk" href="/" onClick={(e) => { e.preventDefault(); go('/'); }}>{tr('Go to Home')}</a></p>; }
  else if (path === '/transactions') { sub = searching ? tr('Search in all months') : tr('{0} in {1}', s.list.filter((t) => monthOf(t.date) === s.month).length, monthName(s.month)); screen = <Transactions text={text} setText={setText} />; }
  else if (inside(path, '/budgets')) { sub = monthLabel(s.month); screen = <Budgets path={path} />; months = path !== '/budgets/history' && path !== '/budgets/monthly'; if (path === '/budgets' && s.can) end = <Button look="sm hide-s" icon="plus" onClick={() => s.open({ kind: 'allocation' })}>{tr('New allocation')}</Button>; }
  else if (path === '/cards') { const n = s.data.cards.filter((c) => !c.gone).length; sub = n === 1 ? tr('1 credit card') : tr('{0} credit cards', n); months = false; screen = <Cards />; if (s.can) end = <Button look="sm hide-s" icon="plus" onClick={() => s.open({ kind: 'card' })}>{tr('Add card')}</Button>; }
  else if (path.startsWith('/cards/')) { title = statement ? tr('{0} Statement', statement.card.name) : tr('Statement'); sub = statement ? tr('Due {0}', dateLabel(statement.due)) : ''; back = '/cards'; months = false; screen = <StatementScreen id={path.slice(7)} />; }
  else if (inside(path, '/wallets')) { months = false; if (s.data.wallets.length > 1 && s.can) end = <Button look="sm o" icon="arrow-right-left" onClick={() => s.open({ kind: 'transfer' })}>{tr('Transfer#do')}</Button>; if (path === '/wallets') { if (s.manages) end = <>{end}<Button look="sm hide-s" icon="plus" onClick={() => s.open({ kind: 'wallet' })}>{tr('New wallet')}</Button></>; sub = s.data.wallets.length === 1 ? tr('1 wallet') : tr('{0} wallets', s.data.wallets.length); screen = <Wallets />; } else { title = (!switches && wallet?.name) || tr('Wallet'); back = '/wallets'; screen = <WalletScreen id={path.slice(9)} />; } }
  else if (path === '/people') { title = tr('People'); sub = s.real?.place.kind === 'group' ? s.real.place.name : ''; screen = <People />; end = s.real?.invite && <><Button look="sm hide-s" icon="user-plus" onClick={() => s.open({ kind: 'invite' })}>{tr('Invite')}</Button><span className="only-s"><IconButton n="user-plus" label={tr('Invite')} on onClick={() => s.open({ kind: 'invite' })} /></span></>; }
  else if (path === '/categories') { title = tr('Categories'); back = '/settings'; months = false; screen = <Categories />; if (s.can) end = <Button look="sm" icon="plus" onClick={() => s.open({ kind: 'category' })}>{tr('New category')}</Button>; }
  else if (path === '/import') { title = tr('Import from your bank'); back = '/settings'; months = false; screen = s.own && s.can ? <ImportPage /> : <p className="mut">{tr('Connect Google Drive first. Then you can bring in the file of a bank.')}</p>; }
  else if (path === '/settings') { months = false; screen = <Settings logout={logout} bell={bell} />; }
  else { months = false; screen = <p className="mut">{tr('This page does not exist. ')}<a className="lk" href="/">{tr('Go to Home')}</a></p>; }

  useEffect(() => { document.title = `${title} · Nituva`; }, [title]);
  useEffect(() => { main.current?.scrollTo(0, 0); setAdding(false); s.close(); }, [path]);
  useEffect(() => {
    const key = (e: KeyboardEvent) => {
      const el = e.target as HTMLElement;
      if (s.layer || adding || e.metaKey || e.ctrlKey || e.altKey || /^(INPUT|SELECT|TEXTAREA)$/.test(el.tagName)) return;
      const k = e.key.toLowerCase();
      if (k === 'n') { e.preventDefault(); if (adds) s.open({ kind: 'tx' }); } else if (k === 'h') s.setHide(!s.hide);
      else if (k === '/') { e.preventDefault(); search.current?.focus(); } else if (searching) return; else if (months && e.key === 'ArrowLeft') s.setMonth(addMonths(s.month, -1)); else if (months && e.key === 'ArrowRight') s.setMonth(addMonths(s.month, 1));
    };
    document.addEventListener('keydown', key);
    return () => document.removeEventListener('keydown', key);
  });

  const l = s.layer, startNew = () => (s.mine ? s.open({ kind: 'tx' }) : setAdding(true));
  const layer = !l ? null : l.kind === 'wallet' ? <WalletWindow id={l.id} /> : l.kind === 'notices' ? <NoticesDrawer bell={bell} /> : l.kind === 'adjust' ? <AdjustWindow /> : l.kind === 'final' ? <FinalWindow id={l.id} /> : l.kind === 'category' ? <CategoryWindow key={l.id} id={l.id} /> : l.kind === 'tag' ? <TagWindow key={l.id} id={l.id} /> : l.kind === 'invite' ? <InviteWindow /> : l.kind === 'rights' ? <RightsWindow key={l.id} id={l.id} /> : l.kind === 'choose' ? <ChooseWindow /> : l.kind === 'view' ? <ViewWindow id={l.id} accounts={l.accounts} /> : l.kind === 'tx' ? <TxWindow key={l.edit?.id ?? 'new'} edit={l.edit} cat={l.cat} /> : l.kind === 'details' ? <TxDetails key={l.id} id={l.id} /> : l.kind === 'split' ? <SplitWindow month={l.month} cat={l.cat ?? ''} /> : l.kind === 'part' ? <PartWindow wallet={l.wallet} cat={l.cat} /> : l.kind === 'allocation' ? (s.all ? <SplitWindow cat={l.cat} /> : <AllocationWindow cat={l.cat} from={l.from} />) : l.kind === 'allocationDetails' ? <AllocationDetails key={l.cat} cat={l.cat} /> : l.kind === 'early' ? <EarlyWindow id={l.id} /> : l.kind === 'card' ? <CardWindow key={l.id} id={l.id} /> : l.kind === 'pay' ? <PayWindow id={l.id} /> : l.kind === 'transfer' ? <TransferWindow /> : l.kind === 'group' ? <GroupWindow key={l.act} act={l.act} /> : l.kind === 'out' ? <OutWindow id={l.id} /> : l.kind === 'money' ? <MoneyWindow person={l.person} ask={l.ask} link={l.link} /> : l.kind === 'answer' ? <AnswerWindow key={l.id} id={l.id} asked={l.asked} /> : null;
  const link = (to: string, t: string, i: string) => <a key={to} href={to} title={t} aria-current={inside(path, to) ? 'page' : undefined} onClick={(e) => { if (e.metaKey || e.ctrlKey) return; e.preventDefault(); go(to); }}><Icon n={i} /><span className="lb">{t}</span></a>;
  const mine: [string, string, () => void][] = [['arrow-left-right', tr('Transaction'), () => s.open({ kind: 'tx' })], ['chart-pie', tr('Allocation'), () => s.open({ kind: 'allocation' })], ...(!s.can || s.data.wallets.length < 2 ? [] : [['arrow-right-left', tr('Transfer'), () => s.open({ kind: 'transfer' })] as [string, string, () => void]]), ...(!s.moves ? [] : [['users', tr('Personal and family group'), () => s.open({ kind: 'money' })] as [string, string, () => void]]), ['credit-card', tr('Credit card'), () => s.open({ kind: 'card' })], ...(!s.manages ? [] : [['wallet', tr('Wallet'), () => s.open({ kind: 'wallet' })] as [string, string, () => void]])];

  return (
    <div className="nv app" data-theme={theme} data-hide={s.hide}>
      <div className="shell" inert={!!l}>
        <aside className="side">
          <a className="brand" href="/" aria-label={tr('Nituva home')} onClick={(e) => { e.preventDefault(); go('/'); }}><Mark /><span>Nituva</span></a>
          {adds && <button type="button" className="btn sm w" aria-expanded={adding} onClick={startNew}><Icon n="plus" s={18} w={2} /><span className="lb">{tr('New')}</span></button>}
          <nav className="nav" aria-label={tr('Main')}>{(s.mine ? NAV.slice(0, 1) : NAV).map((n) => link(...n))}{!!s.real?.people.length && link('/people', tr('People'), 'users')}</nav><span className="sp" />
          <nav className="nav" aria-label={tr('Account')}>{link('/settings', tr('Settings'), 'settings')}</nav>
        </aside>
        <main className="main" ref={main}>
          <header className="top">{back && <IconButton label={tr('Back')} n="chevron-left" onClick={() => go(back)} />}<div style={{ minWidth: 0 }}><h1>{title}</h1>{sub && <p className="xs mut">{path === '/' && <span className="hide-s">{weekday(s.today)}, </span>}{sub}</p>}</div>{s.real && s.places.length > 1 && <div className="hide-s"><PlaceButton /></div>}{switches && <div className="hide-s"><ViewButton here={wallet?.id} /></div>}{s.own ? <SaveNote /> : s.real ? <span className="test mine hide-m" title={tr('Your data from Google Drive. Nothing can be changed here.')}><Icon n="eye" s={14} />{tr('Only viewing')}</span> : <span className="test hide-m" title={tr('Nothing here is real')}><Icon n="flask-conical" s={14} />{tr('Made-up data')}</span>}<span className="sp" />
            {months && !searching && <div className="month"><IconButton label={tr('Previous month')} n="chevron-left" s={18} onClick={() => s.setMonth(addMonths(s.month, -1))} /><button type="button" className="b" style={{ padding: '0 4px', whiteSpace: 'nowrap' }} title={tr('Go to this month')} onClick={() => s.setMonth(monthOf(s.today))}>{monthLabel(s.month)}</button><IconButton label={tr('Next month')} n="chevron-right" s={18} onClick={() => s.setMonth(addMonths(s.month, 1))} /></div>}
            {end}
            {months && !s.mine && <label className="in hide-s searchbox" style={{ height: 40, width: 200, fontSize: 14 }}><Icon n="search" s={18} /><span className="sr">{tr('Search transactions')}</span><input ref={search} type="search" placeholder={tr('Search all months')} style={{ fontSize: 14 }} value={text} onChange={(e) => { setText(e.target.value); if (path !== '/transactions') go('/transactions'); }} /></label>}
            <BellButton bell={bell} />
            <IconButton label={s.hide ? tr('Show values') : tr('Hide values')} n={s.hide ? 'eye-off' : 'eye'} onClick={() => s.setHide(!s.hide)} /></header>
          <div className="body" key={path.split('/').slice(0, path.startsWith('/budgets') ? 2 : 3).join('/')}>{(switches || (s.own && s.places.length > 1 && path === '/')) && <div className="only-s"><div className="row wrap g8">{s.own && s.places.length > 1 && path === '/' && <PlaceButton />}{switches && <ViewButton here={wallet?.id} />}</div></div>}{screen}</div>
        </main>
      </div>
      <nav className="tabbar" aria-label={tr('Main, phone')} inert={!!l}>{(s.mine ? [NAV[0], ['/people', tr('People'), 'users']] : [NAV[0], NAV[2]]).map(([to, t, i]) => <a key={to} href={to} aria-label={t} aria-current={inside(path, to) ? 'page' : undefined} onClick={(e) => { e.preventDefault(); go(to); }}><Icon n={i} s={24} /></a>)}{s.mine && !adds ? null : !s.can ? <a href={NAV[1][0]} aria-label={NAV[1][1]} aria-current={inside(path, NAV[1][0]) ? 'page' : undefined} onClick={(e) => { e.preventDefault(); go(NAV[1][0]); }}><Icon n={NAV[1][2]} s={24} /></a> : <button type="button" className="add" aria-label={tr('New')} onClick={startNew}><Icon n="plus" s={24} w={2} /></button>}{[...(s.mine ? [] : [NAV[3], NAV[4]]), ['/settings', tr('Settings'), 'settings']].map(([to, t, i]) => <a key={to} href={to} aria-label={t} aria-current={inside(path, to) ? 'page' : undefined} onClick={(e) => { e.preventDefault(); go(to); }}><Icon n={i} s={24} /></a>)}</nav>
      {adding && !l && <Popover name="new" label={tr('New')} onClose={() => setAdding(false)} style={{}}>{mine.map(([i, t, f]) => <button key={t} type="button" className="mi" style={{ width: '100%' }} onClick={() => { setAdding(false); f(); }}><Icon n={i} s={18} />{t}{t === tr('Transaction') && <span className="kbd hide-s">N</span>}</button>)}</Popover>}
      {layer}
      <Coach />
      {s.toast && <div className="toast" key={s.toast.text} role="status"><span>{s.toast.text}</span>{s.toast.undo && <button type="button" className="b" style={{ color: '#E37BE5' }} onClick={s.toast.undo}>{tr('Undo')}</button>}</div>}
    </div>
  );
}

/** Made-up data for everyone. People with the "drive" feature choose first. */
function Root({ me }: { me: Me }) {
  const can = me.features.includes('drive');
  const [session, setSession] = useState<Session | null>(null);
  const [target, setTarget] = useState<Place>(), [invited, setInvited] = useState<Invite | null>(linked);
  const [view, setView] = useState<'door' | 'sample' | Opened>(() => (can && (linked || sessionStorage.getItem('source') !== 'sample') ? 'door' : 'sample'));
  const theme = useTheme(localStorage.getItem('theme') ?? 'system');
  const to = (v: typeof view) => {
    const real = typeof v === 'object' ? v : null;
    if (v === 'sample') sessionStorage.setItem('source', 'sample'); else sessionStorage.removeItem('source');
    showIn(real?.currency ?? 'USD');
    setView(v);
  };
  useEffect(() => rememberFirst(can ? 'door' : 'app'), [can]);
  if (view === 'door') return <div className="nv app" data-theme={theme}><Door me={me} invited={invited} onInvite={setInvited} session={session} target={target} onOpen={(r, from) => { setSession(from); setTarget(undefined); to(r); }} onSample={() => { setSession(null); setTarget(undefined); to('sample'); }} /></div>;
  const real = view === 'sample' ? null : view;
  return <StoreProvider key={real ? placeId(real.place) : 'sample'} me={me} source={{ real, leave: can ? (close) => { if (close) forget(); setSession(null); setTarget(undefined); to('door'); } : undefined, places: real && session ? session.places : [], goTo: (p) => { setTarget(p); to('door'); }, join: can && me.id && me.features.includes('save-group') ? (i) => { setInvited(i); setSession(null); setTarget(undefined); to('door'); } : undefined }}><App /></StoreProvider>;
}

const root = createRoot(document.getElementById('root')!);
root.render(<StrictMode><Waiting /></StrictMode>);
fetch('/api/me').then(async (r) => {
  if (r.status === 401) { location.href = '/login'; return; }
  if (!r.ok) throw new Error(String(r.status));
  const me = (await r.json()) as Me;
  root.render(<StrictMode><Root me={me} /></StrictMode>);
}).catch(() => root.render(<div className="nv" data-theme="light" style={{ padding: 48, minHeight: '100dvh' }}><h1 className="t-lg">{tr('Nituva did not open')}</h1><p className="mut">{tr('Check your connection, then reload this page.')}</p></div>));
