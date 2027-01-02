// The people of a family group: what each one sees, may do and may spend. Only for viewing, as on the phone's group screen.
import { tr, trx } from './i18n';
import { useState } from 'react';
import { dateLabel, monthName } from './model';
import { ALERTS, limitsOf, PRESET, seesAll, type Person } from './family';
import { catIcon, Face, Limit, look, usePeople } from './parts';
import { go } from './router';
import { GroupPanel, useUnask } from './group-windows';
import { useStore } from './store';
import { askKey, quietKey } from './key';
import { readRights } from './rights';
import type { Stand } from './private';
import { dayFrom } from './write';
import { Box, Button, Empty, Facts, Icon, Panel, cash } from './ui';

const EDITS = { none: tr('None'), own: tr('Their own'), all: tr('All') }, SHARE = { progress: tr('Sees how much is used'), addOnly: tr('Can add, sees no amounts'), full: tr('Sees everything in it'), ownLimit: tr('Own limit') };
const Mark = ({ on, text }: { on: boolean; text: string }) => <div className="li" style={{ minHeight: 48 }}><span className={on ? 'acc' : 'mut'}><Icon n={on ? 'check' : 'x'} s={18} /></span><span className={`tx ${on ? '' : 'mut'}`}>{text}<span className="sr">{on ? tr(': yes') : tr(': no')}</span></span></div>;

/** Money sent or asked for that waits for a yes or a no. */
export function WaitingPanel() {
  const s = useStore(), { people, find, who } = usePeople(), unask = useUnask(), m = s.money;
  const mine = (m?.mine ?? []).filter((x) => x.state !== 'sent'), own = new Set([...(m?.incoming ?? []).map((x) => x.link.id)]), may = new Set((m?.asked ?? []).map((a) => a.id));
  const sent = s.data.txs.filter((t) => t.link?.waiting && !own.has(t.link.id)), asks = (s.real?.asks ?? []).filter((a) => a.by !== s.me.id || !m), n = sent.length + asks.length + own.size + mine.length;
  if (!s.real || !people.length || !n) return null;
  const note = (date: string, text?: string) => <span className="xs mut">{dateLabel(date)}{text ? ` · ${text}` : ''}</span>, money = (c: number) => <span className="v n in-b">{cash(Math.abs(c))}</span>, go = <span className="mut"><Icon n="chevron-right" s={18} /></span>;
  return <Panel title={tr('Waiting for an answer')} n={n} end={!m && <span className="xs mut">{tr('Answer on the phone')}</span>}>
    {m?.incoming.map((x) => <button type="button" className="li" key={x.link.id} onClick={() => s.open({ kind: 'answer', id: x.link.id })}><Face p={find(x.maker)} s={40} /><span className="tx"><b>{trx('{0} sent you {1}', who(x.maker), money(x.cents))}</b>{note(x.date, x.link.note)}</span>{go}</button>)}
    {asks.map((a) => { const row = <><Face p={find(a.by)} s={40} /><span className="tx"><b>{trx('{0} asked for ', who(a.by))}{money(a.cents)}</b>{note(a.date, a.note)}</span></>; return may.has(a.id) ? <button type="button" className="li" key={a.id} onClick={() => s.open({ kind: 'answer', id: a.id, asked: true })}>{row}{go}</button> : <div className="li" key={a.id}>{row}</div>; })}
    {mine.map(({ q, state }) => <div className="li rt" key={q.id}><Face p={find(s.me.id)} s={40} /><span className="tx"><b>{trx('You asked for {0}', money(q.amount))}</b><span className="xs mut">{state === 'refused' ? <span className="rd">{tr('The answer was no')}</span> : dateLabel(dayFrom(q.date))}{q.note ? ` · ${q.note}` : ''}</span></span><span className="rtc"><Button look="sm q" onClick={() => unask(q.id)}>{state === 'refused' ? tr('Clear') : tr('Cancel request')}</Button></span></div>)}
    {sent.map((t) => <button type="button" className="li" key={t.id} onClick={() => s.open({ kind: 'details', id: t.id })}><Face p={find(t.log?.by)} s={40} /><span className="tx"><b>{trx('{0} sent {1} to {2}', who(t.log?.by), money(t.cents), t.link!.to === s.me.id ? tr('you') : find(t.link!.to)?.first ?? tr('someone'))}</b>{note(t.date, t.link!.note)}</span></button>)}
  </Panel>;
}

export function People() {
  const s = useStore(), { people, find, all } = usePeople();
  const here = people.filter((p) => !p.gone), gone = people.filter((p) => p.gone);
  const [id, setId] = useState(s.me.id);
  const p = find(id) ?? here[0];
  if (!p) return <Panel title={tr('People')}><Empty>{s.real?.place.kind === 'group' ? tr('This group has no people in Google Drive yet.') : tr('Open a family group to see its people.')}</Empty></Panel>;
  return <>
    <div className="faces" role="group" aria-label={tr('People')}>{[...here, ...gone].map((x) => <button type="button" key={x.id} className="face" aria-pressed={x === p} onClick={() => setId(x.id)}><Face p={x} s={64} /><b className="cut">{x.id === s.me.id ? tr('You') : x.first}</b><span className="xs mut">{s.mine && !x.owner && !x.gone && x.id !== s.me.id ? tr('Member') : x.role}</span></button>)}</div>
    <WaitingPanel /><ShareNote /><Invited />
    {p.gone ? <Panel title={p.name}><Empty>{trx('{0}. What this person added stays in the group.', p.role)}</Empty></Panel> : all || p.id === s.me.id ? <Details key={p.id} p={p} /> : <Panel title={p.name}><Empty>{tr('Only people who see the whole group can see this.')}</Empty></Panel>}
    <GroupPanel />
    {!s.real?.owner && <p className="xs mut">{tr('Only the owner of this group can change what someone sees or spends.')}</p>}</>;
}

/** How far a limit is. Someone looks limited only when they are. */
const STAND: Record<Stand, (n: string) => string> = {
  phone: (n) => tr('Your choice is saved. {0} uses iCloud, so your iPhone finishes this at its next sync. Until then {1} still sees the whole group.', n, n),
  icloud: (n) => tr('{0} uses iCloud. Your iPhone keeps their part up to date.', n),
  making: (n) => tr('The part for {0} is being made. Until they open it, {1} still sees the whole group.', n, n),
  moving: (n) => tr('The part for {0} is ready. {1} still sees the whole group until they open the newest Nituva.', n, n),
  own: (n) => tr('{0} sees only this part of the group.', n),
};
/** The copies for people with limits could not be brought up to date. */
function ShareNote() {
  const s = useStore(), [busy, setBusy] = useState(false);
  if (!s.unshared) return null;
  const again = async () => { setBusy(true); try { if (!(await quietKey(s.me)) || s.unshared === 'sign_in') await askKey(s.me); await s.share(); } catch { /* the note stays */ } setBusy(false); };
  return <div className="bn lines a" role="alert"><span className="am"><Icon n="info" /></span><span className="sp"><b style={{ display: 'block' }}>{tr('Not everyone with limits is up to date')}</b>{trx('{0} They may still see what they saw before.', s.unshared === 'sign_in' ? tr('Google closed the connection.') : s.unshared === 'full' ? tr('Your Google Drive is full.') : tr('Google Drive did not take the last changes.'))}</span><Button look="sm o" disabled={busy} onClick={() => void again()}>{busy ? tr('Trying…') : tr('Try again')}</Button></div>;
}
/** People who got a link to a part of the group and did not open it yet. */
function Invited() {
  const s = useStore(), [copied, setCopied] = useState('');
  if (!s.waiting.length) return null;
  const copy = async (file: string, link: string) => { try { await navigator.clipboard.writeText(link); setCopied(file); } catch { setCopied(''); } };
  return <Panel title={tr('Invited, not here yet')} n={s.waiting.length}>{s.waiting.map((w) => { const r = readRights(w.access); return <div className="li rt" key={w.file}><Box n="user-plus" /><span className="tx"><b>{w.email}</b><span className="xs mut">{trx('{0} · website link', r ? PRESET[r.preset][0] : tr('Sees a part'))}</span></span><span className="rtc"><Button look="sm o" icon={copied === w.file ? 'check' : 'copy'} onClick={() => void copy(w.file, `${location.origin}/#${s.linkFor(w)}`)}>{copied === w.file ? tr('Copied') : tr('Copy link')}</Button><Button look="sm q" onClick={() => void s.cancelInvite(w)}>{tr('Cancel invite')}</Button></span></div>; })}</Panel>;
}

function Details({ p }: { p: Person }) {
  const s = useStore(), a = p.access, whole = seesAll(p), limits = limitsOf(s.data, p, s.month), others = (a?.shares ?? []).filter(([, x]) => x.kind !== 'ownLimit'), sends = s.mayTake && p.id !== s.me.id;
  const sees: [string, boolean][] = [[tr('Balance and forecast'), whole || !!a?.balance], [tr('Income'), whole || !!a?.income], [tr('Other people’s expenses'), whole || !!a?.others]];
  return <div className="cols">
    <div className="col g20">
      <section className="card pad row wrap g16"><Face p={p} s={56} /><div style={{ minWidth: 0, flex: '1 1 180px' }}><h2 className="t-md">{p.name}</h2><p className="mut">{p.owner ? tr('Owner. Sees and does everything.') : a ? `${PRESET[a.preset][0]}${a.custom ? tr(', changed') : ''}. ${PRESET[a.preset][1]}` : tr('{0}. Sees the whole group, because the owner has not chosen what to show.', p.role)}</p></div>{s.real?.owner && !p.owner && (!p.limited || p.rights) && <Button look="sm" icon="pencil" onClick={() => s.open({ kind: 'rights', id: p.id })}>{tr('Change')}</Button>}</section>
      {(sends || s.mayRemove(p.id)) && <div className="row wrap g8">{sends && <Button look="sm o" icon="arrow-right-left" onClick={() => s.open({ kind: 'money', person: p.id })}>{tr('Send money')}</Button>}<span className="sp" />{s.mayRemove(p.id) && <Button look="sm r" icon="log-out" onClick={() => s.open({ kind: 'out', id: p.id })}>{tr('Remove from the group')}</Button>}</div>}
      {p.limited && p.stand && s.real?.owner && <div className={`bn lines ${p.stand === 'own' || p.stand === 'icloud' ? 'm' : 'a'}`} role="status"><span className={p.stand === 'own' || p.stand === 'icloud' ? 'acc' : 'am'}><Icon n={p.stand === 'own' ? 'check' : 'info'} /></span><span className="sp">{p.rights ? STAND[p.stand](p.first) : tr('The choice for {0} was made with a newer Nituva, so this page can not show or change it.', p.first)}</span></div>}
      {limits.length > 0 && <Panel title={tr('Limits in {0}', monthName(s.month))} n={limits.length}>{limits.map((l) => <Limit key={l.cat ?? ''} icon={l.cat ? catIcon(l.cat) : 'wallet'} name={l.cat ?? (limits.length > 1 ? tr('Everything else') : tr('Everything'))} limit={l.limit} used={l.used} go={l.cat && s.plan.allocations.some((x) => x.cat === l.cat) ? () => s.open({ kind: 'allocationDetails', cat: l.cat! }) : undefined} />)}</Panel>}
      {others.length > 0 && <Panel title={tr('Other allocations')} n={others.length}>{others.map(([cat, x]) => <div className="li" key={cat}><Box {...look(cat)} /><span className="tx"><b>{cat}</b><span className="xs mut">{SHARE[x.kind]}</span></span></div>)}</Panel>}
      {!whole && !limits.length && !others.length && <Panel title={tr('Allocations')}><Empty>{trx('No allocation is open to {0}.', p.first)}</Empty></Panel>}
    </div>
    <div className="col g20">
      <Panel title={tr('Can see')}>{sees.map(([t, on]) => <Mark key={t} on={on} text={t} />)}</Panel>
      <Panel title={tr('Can do')}><Facts rows={[[tr('Add expenses'), p.can.add ? tr('Yes') : tr('No')], [tr('Edit and delete'), EDITS[p.can.edits]], [tr('Invite people'), p.can.invite ? tr('Yes') : tr('No')], [tr('Change what others see'), p.owner || a?.change ? tr('Yes') : tr('No')]]} /></Panel>
      {!!a?.cards.length && <Panel title={tr('Shared cards')} n={a.cards.length}>{a.cards.map((c) => <div className="li" key={c}><Box n="credit-card" /><span className="tx"><b>{c}</b><span className="xs mut">{tr('Sees their own purchases, not the bill')}</span></span></div>)}</Panel>}
      {a && !whole && <Panel title={tr('Alerts on their phone')} n={a.alerts.length}>{a.alerts.length ? a.alerts.map((n) => <Mark key={n} on text={ALERTS[n]} />) : <Empty>{tr('All alerts are off.')}</Empty>}</Panel>}
    </div></div>;
}
/** On Home: who is in the group. */
export function PeopleCard() {
  const { people } = usePeople(), limited = !!useStore().mine, here = people.filter((p) => !p.gone);
  if (!here.length) return null;
  return <a className="card pad row g16 linkrow" href="/people" onClick={(e) => { e.preventDefault(); go('/people'); }}><span className="stack" aria-hidden>{here.slice(0, 5).map((p) => <Face key={p.id} p={p} s={36} />)}</span><span className="tx"><b style={{ display: 'block' }}>{here.length === 1 ? tr('1 person in this group') : tr('{0} people in this group', here.length)}</b><span className="xs mut" style={{ display: 'block' }}>{limited ? tr('What you see and can spend') : tr('What each one sees and can spend')}</span></span><span className="mut"><Icon n="chevron-right" s={18} /></span></a>;
}
