import { StrictMode, useEffect, useRef, useState, type ReactNode } from 'react';
import { createRoot } from 'react-dom/client';
import './nituva.css';
import { addMonths, dateLabel, monthLabel, monthName, monthOf, weekday } from './model';
import { AllocationDetails, AllocationWindow, CardWindow, PayWindow, TransferWindow, TxDetails, TxWindow } from './parts';
import { go, usePath } from './router';
import { Budgets, Cards, Home, Settings, StatementScreen, Transactions, Wallets, WalletScreen } from './screens';
import { StoreProvider, useStore, type Me } from './store';
import { Button, Icon, IconButton, Mark, Popover } from './ui';

const NAV: [string, string, string][] = [['/', 'Home', 'house'], ['/transactions', 'Transactions', 'arrow-left-right'], ['/budgets', 'Budgets', 'chart-column'], ['/cards', 'Cards', 'credit-card'], ['/wallets', 'Wallets', 'wallet']];
const inside = (path: string, to: string) => (to === '/' ? path === '/' : path === to || path.startsWith(`${to}/`));

async function logout() {
  await fetch('/api/logout', { method: 'POST' });
  sessionStorage.clear();
  location.href = '/login';
}

function useTheme(choice: string) {
  const [dark, setDark] = useState(() => matchMedia('(prefers-color-scheme: dark)').matches);
  useEffect(() => { const m = matchMedia('(prefers-color-scheme: dark)'); const f = () => setDark(m.matches); m.addEventListener('change', f); return () => m.removeEventListener('change', f); }, []);
  return choice === 'system' ? (dark ? 'dark' : 'light') : choice;
}

function App() {
  const s = useStore();
  const path = usePath();
  const theme = useTheme(s.theme);
  const [text, setText] = useState('');
  const search = useRef<HTMLInputElement>(null);
  const main = useRef<HTMLElement>(null);
  const [adding, setAdding] = useState(false);
  const statement = path.startsWith('/cards/') ? s.statements.find((x) => x.id === path.slice(7)) : undefined;
  const wallet = path.startsWith('/wallets/') ? s.data.wallets.find((w) => w.id === path.slice(9)) : undefined;

  let title = NAV.find(([to]) => inside(path, to))?.[1] ?? (path === '/settings' ? 'Settings' : 'Not found');
  let sub = '', back = '', months = true, end: ReactNode = null, screen: ReactNode;
  if (path === '/') { sub = `${weekday(s.today)}, ${dateLabel(s.today)}`; screen = <Home />; }
  else if (path === '/transactions') { sub = `${s.rows.filter((t) => monthOf(t.date) === s.month).length} in ${monthName(s.month)}`; screen = <Transactions text={text} setText={setText} />; }
  else if (inside(path, '/budgets')) { sub = monthLabel(s.month); screen = <Budgets path={path} />; months = path !== '/budgets/history' && path !== '/budgets/monthly'; if (path === '/budgets') end = <Button look="sm hide-s" icon="plus" onClick={() => s.open({ kind: 'allocation' })}>New allocation</Button>; }
  else if (path === '/cards') { sub = `${s.data.cards.length} credit cards`; months = false; screen = <Cards />; end = <Button look="sm hide-s" icon="plus" onClick={() => s.open({ kind: 'card' })}>Add card</Button>; }
  else if (path.startsWith('/cards/')) { title = statement ? `${statement.card.name} Statement` : 'Statement'; sub = statement ? `Due ${dateLabel(statement.due)}` : ''; back = '/cards'; months = false; screen = <StatementScreen id={path.slice(7)} />; }
  else if (inside(path, '/wallets')) { months = false; end = <Button look="sm o" icon="arrow-right-left" onClick={() => s.open({ kind: 'transfer' })}>Transfer</Button>; if (path === '/wallets') { sub = `${s.data.wallets.length} wallets`; screen = <Wallets />; } else { title = wallet?.name ?? 'Wallet'; back = '/wallets'; screen = <WalletScreen id={path.slice(9)} />; } }
  else if (path === '/settings') { months = false; screen = <Settings logout={logout} />; }
  else { months = false; screen = <p className="mut">This page does not exist. <a className="lk" href="/">Go to Home</a></p>; }

  useEffect(() => { document.title = `${title} · Nituva`; }, [title]);
  useEffect(() => { main.current?.scrollTo(0, 0); setAdding(false); s.close(); }, [path]);
  useEffect(() => {
    const key = (e: KeyboardEvent) => {
      const el = e.target as HTMLElement;
      if (s.layer || adding || e.metaKey || e.ctrlKey || e.altKey || /^(INPUT|SELECT|TEXTAREA)$/.test(el.tagName)) return;
      const k = e.key.toLowerCase();
      if (k === 'n') { e.preventDefault(); s.open({ kind: 'tx' }); } else if (k === 'h') s.setHide(!s.hide);
      else if (k === '/') { e.preventDefault(); search.current?.focus(); } else if (months && e.key === 'ArrowLeft') s.setMonth(addMonths(s.month, -1)); else if (months && e.key === 'ArrowRight') s.setMonth(addMonths(s.month, 1));
    };
    document.addEventListener('keydown', key);
    return () => document.removeEventListener('keydown', key);
  });

  const l = s.layer;
  const layer = !l ? null : l.kind === 'tx' ? <TxWindow key={l.edit?.id ?? 'new'} edit={l.edit} cat={l.cat} /> : l.kind === 'details' ? <TxDetails key={l.id} id={l.id} /> : l.kind === 'allocation' ? <AllocationWindow cat={l.cat} /> : l.kind === 'allocationDetails' ? <AllocationDetails key={l.cat} cat={l.cat} /> : l.kind === 'card' ? <CardWindow /> : l.kind === 'pay' ? <PayWindow id={l.id} /> : l.kind === 'transfer' ? <TransferWindow /> : null;
  const link = (to: string, t: string, i: string) => <a key={to} href={to} title={t} aria-current={inside(path, to) ? 'page' : undefined} onClick={(e) => { if (e.metaKey || e.ctrlKey) return; e.preventDefault(); go(to); }}><Icon n={i} /><span className="lb">{t}</span></a>;
  const mine: [string, string, () => void][] = [['arrow-left-right', 'Transaction', () => s.open({ kind: 'tx' })], ['chart-pie', 'Allocation', () => s.open({ kind: 'allocation' })], ['arrow-right-left', 'Transfer', () => s.open({ kind: 'transfer' })], ['credit-card', 'Credit card', () => s.open({ kind: 'card' })]];

  return (
    <div className="nv app" data-theme={theme} data-hide={s.hide}>
      <div className="shell" inert={!!l}>
        <aside className="side">
          <a className="brand" href="/" aria-label="Nituva home" onClick={(e) => { e.preventDefault(); go('/'); }}><Mark /><span>Nituva</span></a>
          <button type="button" className="btn sm w" aria-expanded={adding} onClick={() => setAdding(true)}><Icon n="plus" s={18} w={2} /><span className="lb">New</span></button>
          <nav className="nav" aria-label="Main">{NAV.map((n) => link(...n))}</nav><span className="sp" />
          <nav className="nav" aria-label="Account">{link('/settings', 'Settings', 'settings')}</nav>
        </aside>
        <main className="main" ref={main}>
          <header className="top">{back && <IconButton label="Back" n="chevron-left" onClick={() => go(back)} />}<div style={{ minWidth: 0 }}><h1>{title}</h1>{sub && <p className="xs mut">{sub}</p>}</div><span className="test hide-m" title="Nothing here is real"><Icon n="flask-conical" s={14} />Made-up data</span><span className="sp" />
            {months && <div className="month"><IconButton label="Previous month" n="chevron-left" s={18} onClick={() => s.setMonth(addMonths(s.month, -1))} /><button type="button" className="b" style={{ padding: '0 4px', whiteSpace: 'nowrap' }} title="Go to this month" onClick={() => s.setMonth(monthOf(s.today))}>{monthLabel(s.month)}</button><IconButton label="Next month" n="chevron-right" s={18} onClick={() => s.setMonth(addMonths(s.month, 1))} /></div>}
            {end}
            {months && <label className="in hide-s searchbox" style={{ height: 40, width: 200, fontSize: 14 }}><Icon n="search" s={18} /><span className="sr">Search transactions</span><input ref={search} type="search" placeholder="Search" style={{ fontSize: 14 }} value={text} onChange={(e) => { setText(e.target.value); if (path !== '/transactions') go('/transactions'); }} /></label>}
            <IconButton label={s.hide ? 'Show values' : 'Hide values'} n={s.hide ? 'eye-off' : 'eye'} onClick={() => s.setHide(!s.hide)} /></header>
          <div className="body">{screen}</div>
        </main>
      </div>
      <nav className="tabbar" aria-label="Main, phone" inert={!!l}>{[NAV[0], NAV[2]].map(([to, t, i]) => <a key={to} href={to} aria-label={t} aria-current={inside(path, to) ? 'page' : undefined} onClick={(e) => { e.preventDefault(); go(to); }}><Icon n={i} s={24} /></a>)}<button type="button" className="add" aria-label="New" onClick={() => setAdding(true)}><Icon n="plus" s={24} w={2} /></button>{[NAV[3], NAV[4], ['/settings', 'Settings', 'settings']].map(([to, t, i]) => <a key={to} href={to} aria-label={t} aria-current={inside(path, to) ? 'page' : undefined} onClick={(e) => { e.preventDefault(); go(to); }}><Icon n={i} s={24} /></a>)}</nav>
      {adding && !l && <Popover label="New" onClose={() => setAdding(false)} style={{}}>{mine.map(([i, t, f]) => <button key={t} type="button" className="mi" style={{ width: '100%' }} onClick={() => { setAdding(false); f(); }}><Icon n={i} s={18} />{t}{t === 'Transaction' && <span className="kbd hide-s">N</span>}</button>)}</Popover>}
      {layer}
      {s.toast && <div className="toast" role="status"><span>{s.toast.text}</span>{s.toast.undo && <button type="button" className="b" style={{ color: '#E37BE5' }} onClick={s.toast.undo}>Undo</button>}</div>}
    </div>
  );
}

const root = createRoot(document.getElementById('root')!);
fetch('/api/me').then(async (r) => {
  if (r.status === 401) { location.href = '/login'; return; }
  if (!r.ok) throw new Error(String(r.status));
  const me = (await r.json()) as Me;
  root.render(<StrictMode><StoreProvider me={me}><App /></StoreProvider></StrictMode>);
}).catch(() => root.render(<div className="nv" data-theme="light" style={{ padding: 48, minHeight: '100dvh' }}><h1 className="t-lg">Nituva did not open</h1><p className="mut">Check your connection, then reload this page.</p></div>));
