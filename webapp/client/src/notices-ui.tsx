// The bell: what there is to tell, the switches for it, and the notifications of the browser itself.
import { useCallback, useEffect, useMemo, useState } from 'react';
import { LANG, LOCALE, tr } from './i18n';
import { dateLabel, weekday } from './model';
import { noticesOf, ring, WANTED, type Notice, type NoticeKind, type Wanted } from './notices';
import { Face, usePeople } from './parts';
import { go } from './router';
import { todayIso } from './sample';
import { useStore } from './store';
import { Button, cash, Drawer, Empty, Icon, IconButton, Panel, Switch } from './ui';

const read = <T,>(key: string, or: T): T => { try { return (JSON.parse(localStorage.getItem(key) ?? 'null') as T | null) ?? or; } catch { return or; } };
const write = (key: string, v: unknown) => { try { localStorage.setItem(key, JSON.stringify(v)); } catch { /* A full or closed storage only means a reminder can show twice. */ } };
/** A phone or a tablet has the app for this, and its browser can't show a notification from an open page. */
const canRing = () => 'Notification' in window && !matchMedia('(pointer:coarse)').matches;
const ICON: Record<NoticeKind, string> = { in: 'calendar', out: 'calendar', parts: 'layers', repeats: 'repeat', closed: 'credit-card', due: 'alarm-clock', check: 'credit-card', negative: 'triangle-alert', people: 'users' };

export interface Bell { list: Notice[]; fresh: ReadonlySet<string>; look: () => void; want: Wanted; choose: (w: Wanted) => void; /** The browser shows them too. */ rings: boolean; setRings: (on: boolean) => Promise<boolean>; open: (n: Notice) => void }
/** Lives once, in the frame of the app. */
export function useBell(): Bell {
  const s = useStore(), { who } = usePeople(), cur = s.main.currency, key = `nituva-seen-${s.viewKey}`;
  const [want, setWant] = useState<Wanted>(() => ({ ...WANTED, ...read<Partial<Wanted>>('nituva-wanted', {}) })), [rings, keepRings] = useState(() => canRing() && Notification.permission === 'granted' && read<boolean>('nituva-rings', false));
  const me = s.me.id, group = !!s.group, off = s.remindersOff, hide = s.hide;
  const list = useMemo(() => noticesOf({ data: s.data, today: s.today, want, off, group, me, who, money: (c) => (hide ? '•••' : cash(c, cur)) }), [s.data, s.today, want, off, group, me, hide, cur]); // eslint-disable-line react-hooks/exhaustive-deps
  /** Missing: this browser never showed this place. What is from before today is old news then. */
  const [seen, setSeen] = useState<ReadonlySet<string>>(() => { const v = read<{ day: string; ids: string[] } | null>(key, null); return new Set(v?.ids ?? list.filter((n) => n.day < s.today).map((n) => n.id)); });
  const keep = useCallback((next: ReadonlySet<string>, now: Notice[], day: string) => { setSeen(next); write(key, { day, ids: now.filter((n) => next.has(n.id)).map((n) => n.id) }); }, [key]);
  // Something typed here today is not news for who typed it.
  const [first] = useState(() => ({ day: '', ids: new Set<string>() }));
  useEffect(() => {
    if (first.day !== s.today) { first.day = s.today; first.ids = new Set(list.map((n) => n.id)); return; }
    const typed = list.filter((n) => n.once && !first.ids.has(n.id) && !seen.has(n.id)); for (const n of list) first.ids.add(n.id);
    if (typed.length) keep(new Set([...seen, ...typed.map((n) => n.id)]), list, s.today);
  }, [list, s.today]); // eslint-disable-line react-hooks/exhaustive-deps
  const open = useCallback((n: Notice) => { s.close(); if (n.statement) go(`/cards/${n.statement}`); else if (n.tx && s.data.txs.some((t) => t.id === n.tx)) s.open({ kind: 'details', id: n.tx }); else if (n.kind === 'people') go('/transactions'); else go('/'); }, [s]);
  useEffect(() => {
    if (!rings) return;
    const tick = () => {
      // Who looks at the page sees the bell.
      if (document.visibilityState === 'visible' || Notification.permission !== 'granted') return;
      const day = todayIso(), told = read<{ day: string; ids: string[] }>(`${key}-rung`, { day, ids: [] }), had = new Set(told.day === day ? told.ids : []), now = ring(list, day, new Date().getHours(), seen, had);
      if (!now.length) return;
      write(`${key}-rung`, { day, ids: [...had, ...now.map((n) => n.id)] });
      const show = (title: string, body: string, act: () => void) => { const n = new Notification(title, { body, tag: title + body, lang: LANG }); n.onclick = () => { window.focus(); act(); n.close(); }; };
      if (now.length > 3) show(tr('{0} reminders for today', now.length), now.slice(0, 3).map((n) => n.text).join('\n'), () => s.open({ kind: 'notices' })); else for (const n of now) show(n.title, n.text, () => open(n));
    };
    const t = setInterval(tick, 60_000); document.addEventListener('visibilitychange', tick);
    return () => { clearInterval(t); document.removeEventListener('visibilitychange', tick); };
  }, [rings, list, seen, key, open, s]);
  return {
    list, fresh: new Set(list.filter((n) => !seen.has(n.id)).map((n) => n.id)), look: () => keep(new Set(list.map((n) => n.id)), list, s.today), want, choose: (w) => { setWant(w); write('nituva-wanted', w); }, rings, open,
    setRings: async (on) => { const ok: boolean = on && (Notification.permission === 'granted' || (await Notification.requestPermission()) === 'granted'); keepRings(ok); write('nituva-rings', ok); return ok || !on; },
  };
}

export function BellButton({ bell }: { bell: Bell }) {
  const s = useStore(), n = bell.fresh.size;
  return <span className="bell"><IconButton label={n ? tr('Notifications, {0} new', n) : tr('Notifications')} n="bell" onClick={() => s.open({ kind: 'notices' })} />{n > 0 && <span className="dot" aria-hidden />}</span>;
}

export function NoticesDrawer({ bell }: { bell: Bell }) {
  const s = useStore(), { find } = usePeople(), [fresh] = useState(bell.fresh);
  useEffect(() => bell.look(), []); // eslint-disable-line react-hooks/exhaustive-deps
  const days = [...new Set(bell.list.map((n) => n.day))], name = (d: string) => { const ago = (Date.parse(s.today) - Date.parse(d)) / 86_400_000; return ago === 0 ? tr('Today') : ago === 1 ? tr('Yesterday') : `${weekday(d)}, ${dateLabel(d)}`; };
  return <Drawer title={tr('Notifications')} onClose={s.close} foot={<Button look="sm q" icon="settings" onClick={() => { s.close(); go('/settings'); }}>{tr('Choose what to be told')}</Button>}>
    {!days.length && <Empty>{tr('Nothing to tell. Your bills, card statements and low balance warnings of the last 7 days show up here.')}</Empty>}
    {days.map((d) => <section key={d} className="card" style={{ background: 'var(--surface)', flex: 'none' }}><div className="ch"><h3 className="cap">{name(d)}</h3></div>{bell.list.filter((n) => n.day === d).map((n) => <button type="button" key={n.id} className="li note" onClick={() => bell.open(n)}>
      {n.by ? <Face p={find(n.by)} s={32} /> : <span className={n.kind === 'negative' ? 'am' : 'acc'}><Icon n={ICON[n.kind]} /></span>}
      <span className="tx"><b>{n.title}</b><span className="xs mut">{n.text}</span>{n.at && <span className="xs mut">{new Date(n.at).toLocaleTimeString(LOCALE, { hour: 'numeric', minute: '2-digit' })}</span>}</span>{fresh.has(n.id) && <><span className="dot" aria-hidden /><span className="sr">{tr('New')}</span></>}</button>)}</section>)}
  </Drawer>;
}

/** The switches, in Settings. */
export function NoticesPanel({ bell }: { bell: Bell }) {
  const s = useStore(), { want, choose } = bell, [no, setNo] = useState(false), able = canRing();
  const line = (icon: string, title: string, sub: string, on: boolean, set: (v: boolean) => void) => <div className="li" key={title}><span className="mut"><Icon n={icon} /></span><span className="tx"><b>{title}</b><span className="xs mut">{sub}</span></span><Switch label={title} on={on} onChange={set} /></div>;
  return <Panel title={tr('Notifications')}>
    {able && line('bell-ring', tr('Show on this computer'), tr('After 8 in the morning, while Nituva is open in a tab'), bell.rings, (on) => void bell.setRings(on).then((ok) => setNo(!ok)))}
    {no && <p className="am" role="alert" style={{ padding: '12px 20px', borderBottom: '1px solid var(--g300)' }}>{tr('This browser blocks the notifications of Nituva. Allow them in the settings of the site, next to the address.')}</p>}
    {s.setReminders && line('bell', tr('Reminders'), s.group ? tr('The bills of this group, here and on all your phones') : tr('Your bills, here and on all your phones'), !s.remindersOff, (on) => s.setReminders!(!on))}
    {!s.remindersOff && line('calendar', tr('Each transaction on its day'), tr('Money that comes in or goes out today'), want.transactions, (v) => choose({ ...want, transactions: v }))}
    {!s.group && line('credit-card', tr('Credit Card Statements'), tr('When one closes, and when it is due'), want.cards, (v) => choose({ ...want, cards: v }))}
    {!s.group && line('triangle-alert', tr('Negative Balance Warning'), tr('The day before your balance goes below zero'), want.negative, (v) => choose({ ...want, negative: v }))}
    {!!s.group && line('users', tr('What the others do'), tr('When someone in the group adds or changes a transaction'), want.people, (v) => choose({ ...want, people: v }))}
    <p className="xs mut" style={{ padding: '12px 20px 16px' }}>{able ? tr('With Nituva closed, only the phone app can tell you. The bell always shows the last 7 days.') : tr('On a phone, the Nituva app tells you. The bell here always shows the last 7 days.')}</p>
  </Panel>;
}
