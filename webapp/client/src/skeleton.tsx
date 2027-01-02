// Grey shapes in the place of what is still loading, in the same layout as the real screens.
import { tr } from './i18n';
import type { CSSProperties, ReactNode } from 'react';
import { hasKey } from './key';
import { Icon, Mark } from './ui';

export const NAV: [string, string, string][] = [['/', tr('Home'), 'house'], ['/transactions', tr('Transactions'), 'arrow-left-right'], ['/budgets', tr('Budgets'), 'chart-column'], ['/cards', tr('Cards'), 'credit-card'], ['/wallets', tr('Wallets'), 'wallet']];

const Sk = ({ w, h = 12, r, style }: { w: number | string; h?: number; r?: number | string; style?: CSSProperties }) => <span className="sk" style={{ width: w, height: h, borderRadius: r, ...style }} />;
const Rows = ({ n }: { n: number }) => <>{Array.from({ length: n }, (_, k) => <div key={k} className="li"><Sk w={40} h={40} r={8} /><div className="sp col g8"><Sk w={`${[52, 38, 60, 45][k % 4]}%`} h={14} /><Sk w={`${[30, 24, 34, 20][k % 4]}%`} h={10} /></div><Sk w={76} h={14} /></div>)}</>;
const List = ({ n, bar }: { n: number; bar?: boolean }) => <div className="card"><div className="row" style={{ padding: '18px 20px', borderBottom: '1px solid var(--g300)' }}><Sk w={110} h={14} /><span className="sp" /><Sk w={48} /></div>{bar && <div style={{ padding: '12px 20px', borderBottom: '1px solid var(--g300)' }}><Sk w={230} h={38} r={8} /></div>}<Rows n={n} /></div>;

/** The Home screen before its numbers are here. `note` says what is happening, out loud too. */
export function HomeSkeleton({ note }: { note?: ReactNode }) {
  return <>
    <div className="shell" aria-busy="true">
      <aside className="side"><span className="brand"><Mark /><span>Nituva</span></span><nav className="nav" aria-hidden>{NAV.map(([to, t, i], k) => <a key={to} aria-current={k ? undefined : 'page'}><Icon n={i} /><span className="lb">{t}</span></a>)}</nav></aside>
      <main className="main">
        <header className="top"><div><h1>{tr('Home')}</h1><Sk w={120} h={10} style={{ marginTop: 4 }} /></div><span className="sp" /><Sk w={168} h={40} r={8} /><Sk w={40} h={40} r={8} /></header>
        <div className="body">
          {note && <div className="card pad" role="status">{note}</div>}
          <div className="cols hm" aria-hidden>
            <div className="dk"><div className="row"><Sk w={96} h={16} /><span className="sp" /><Sk w={22} h={22} /></div><hr /><Sk w={130} /><Sk w={190} h={28} style={{ marginTop: 10 }} /><Sk w="100%" h={130} r={12} style={{ margin: '18px 0 20px' }} /><Sk w="100%" h={6} /><div className="row" style={{ margin: '26px 0 12px' }}><Sk w={90} h={16} /><span className="sp" /><Sk w={90} h={16} /></div><Sk w="100%" h={8} /></div>
            <div className="dk"><div className="row"><Sk w={96} h={16} /><span className="sp" /><Sk w={22} h={22} /></div><hr /><div className="col" style={{ alignItems: 'center', gap: 24, paddingTop: 12 }}><span className="sk hole" /><Sk w="100%" h={16} /><Sk w="100%" h={16} /></div></div>
          </div>
          <div className="cols" aria-hidden><List n={6} bar /><List n={5} /></div>
        </div>
      </main>
    </div>
    <nav className="tabbar" aria-hidden>{[NAV[0], NAV[2], NAV[1], NAV[3], NAV[4]].map(([to, , i], k) => <a key={to} aria-current={k ? undefined : 'page'}><Icon n={i} s={24} /></a>)}</nav>
  </>;
}

const KEY = 'first';
/** The next visit shows the right shapes before the server answers. It holds only "door" or "app". */
export const rememberFirst = (what: 'door' | 'app') => localStorage.setItem(KEY, what);
/** Before the server says who this is. */
export function Waiting() {
  const choice = localStorage.getItem('theme') ?? 'system';
  const dark = choice === 'system' ? matchMedia('(prefers-color-scheme: dark)').matches : choice === 'dark';
  const door = localStorage.getItem(KEY) !== 'app' && sessionStorage.getItem('source') !== 'sample' && !hasKey();
  return <div className="nv app" data-theme={dark ? 'dark' : 'light'}>{door
    ? <main className="door" aria-busy="true"><div className="doorbox"><div className="row"><Mark s={40} /><span className="t-lg">Nituva</span></div><Sk w="70%" h={28} /><div className="col g16">{[92, 84, 88].map((w) => <div key={w} className="row"><Sk w={20} h={20} /><Sk w={`${w}%`} h={14} /></div>)}</div><Sk w="100%" h={48} r={8} /><Sk w="100%" h={48} r={8} /></div></main>
    : <HomeSkeleton />}</div>;
}
export const PlacesSkeleton = () => <div className="col g8" aria-hidden>{[0, 1].map((k) => <div key={k} className="opt"><div className="col g8 sp"><Sk w="45%" h={14} /><Sk w="65%" h={10} /></div></div>)}</div>;
