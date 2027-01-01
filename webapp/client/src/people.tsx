// The people of a family group: what each one sees, may do and may spend. Only for viewing, as on the phone's group screen.
import { useState } from 'react';
import { dateLabel, monthName } from './model';
import { ALERTS, limitsOf, PRESET, seesAll, type Person } from './family';
import { catIcon, Face, Limit, look, usePeople } from './parts';
import { go } from './router';
import { useStore } from './store';
import { Box, Empty, Facts, Icon, Panel, cash } from './ui';

const EDITS = { none: 'None', own: 'Their own', all: 'All' }, SHARE = { progress: 'Sees how much is used', addOnly: 'Can add, sees no amounts', full: 'Sees everything in it', ownLimit: 'Own limit' };
const Mark = ({ on, text }: { on: boolean; text: string }) => <div className="li" style={{ minHeight: 48 }}><span className={on ? 'acc' : 'mut'}><Icon n={on ? 'check' : 'x'} s={18} /></span><span className={`tx ${on ? '' : 'mut'}`}>{text}<span className="sr">{on ? ': yes' : ': no'}</span></span></div>;

/** Money sent or asked for that waits for a yes or a no. */
export function WaitingPanel() {
  const s = useStore(), { people, find, who } = usePeople();
  const sent = s.data.txs.filter((t) => t.link?.waiting);
  if (!s.real || !people.length || !(sent.length + s.real.asks.length)) return null;
  return <Panel title="Waiting for an answer" n={sent.length + s.real.asks.length} end={<span className="xs mut">Answer on the phone</span>}>
    {s.real.asks.map((a) => <div className="li" key={a.id}><Face p={find(a.by)} s={40} /><span className="tx"><b>{who(a.by)} asked for <span className="v n in-b">{cash(a.cents)}</span></b><span className="xs mut">{dateLabel(a.date)}{a.note ? ` · ${a.note}` : ''}</span></span></div>)}
    {sent.map((t) => <button type="button" className="li" key={t.id} onClick={() => s.open({ kind: 'details', id: t.id })}><Face p={find(t.log?.by)} s={40} /><span className="tx"><b>{who(t.log?.by)} sent <span className="v n in-b">{cash(Math.abs(t.cents))}</span> to {t.link!.to === s.me.id ? 'you' : find(t.link!.to)?.first ?? 'someone'}</b><span className="xs mut">{dateLabel(t.date)}{t.link!.note ? ` · ${t.link!.note}` : ''}</span></span></button>)}
  </Panel>;
}

export function People() {
  const s = useStore(), { people, find, all } = usePeople();
  const here = people.filter((p) => !p.gone), gone = people.filter((p) => p.gone);
  const [id, setId] = useState(s.me.id);
  const p = find(id) ?? here[0];
  if (!p) return <Panel title="People"><Empty>{s.real?.place.kind === 'group' ? 'This group has no people in Google Drive yet.' : 'Open a family group to see its people.'}</Empty></Panel>;
  return <>
    <div className="faces" role="group" aria-label="People">{[...here, ...gone].map((x) => <button type="button" key={x.id} className="face" aria-pressed={x === p} onClick={() => setId(x.id)}><Face p={x} s={64} /><b className="cut">{x.id === s.me.id ? 'You' : x.first}</b><span className="xs mut">{x.role}</span></button>)}</div>
    <WaitingPanel />
    {p.gone ? <Panel title={p.name}><Empty>{p.role}. What this person added stays in the group.</Empty></Panel> : all || p.id === s.me.id ? <Details key={p.id} p={p} /> : <Panel title={p.name}><Empty>Only people who see the whole group can see this.</Empty></Panel>}
    <p className="xs mut">To change what someone sees or spends, use the group screen on the iPhone. The website shows it, and the owner can invite people here.</p></>;
}

function Details({ p }: { p: Person }) {
  const s = useStore(), a = p.access, whole = seesAll(p), limits = limitsOf(s.data, p, s.month), others = (a?.shares ?? []).filter(([, x]) => x.kind !== 'ownLimit');
  const sees: [string, boolean][] = [['Balance and forecast', whole || !!a?.balance], ['Income', whole || !!a?.income], ['Other people’s expenses', whole || !!a?.others]];
  return <div className="cols">
    <div className="col g20">
      <section className="card pad row g16"><Face p={p} s={56} /><div className="sp" style={{ minWidth: 0 }}><h2 className="t-md">{p.name}</h2><p className="mut">{p.owner ? 'Owner. Sees and does everything.' : a ? `${PRESET[a.preset][0]}${a.custom ? ', changed' : ''}. ${PRESET[a.preset][1]}` : `${p.role}. Sees the whole group, because the owner has not chosen what to show.`}</p></div></section>
      {limits.length > 0 && <Panel title={`Limits in ${monthName(s.month)}`} n={limits.length}>{limits.map((l) => <Limit key={l.cat ?? ''} icon={l.cat ? catIcon(l.cat) : 'wallet'} name={l.cat ?? (limits.length > 1 ? 'Everything else' : 'Everything')} limit={l.limit} used={l.used} go={l.cat && s.plan.allocations.some((x) => x.cat === l.cat) ? () => s.open({ kind: 'allocationDetails', cat: l.cat! }) : undefined} />)}</Panel>}
      {others.length > 0 && <Panel title="Other allocations" n={others.length}>{others.map(([cat, x]) => <div className="li" key={cat}><Box {...look(cat)} /><span className="tx"><b>{cat}</b><span className="xs mut">{SHARE[x.kind]}</span></span></div>)}</Panel>}
      {!whole && !limits.length && !others.length && <Panel title="Allocations"><Empty>No allocation is open to {p.first}.</Empty></Panel>}
    </div>
    <div className="col g20">
      <Panel title="Can see">{sees.map(([t, on]) => <Mark key={t} on={on} text={t} />)}</Panel>
      <Panel title="Can do"><Facts rows={[['Add expenses', p.can.add ? 'Yes' : 'No'], ['Edit and delete', EDITS[p.can.edits]], ['Invite people', p.can.invite ? 'Yes' : 'No'], ['Change what others see', p.owner || a?.change ? 'Yes' : 'No']]} /></Panel>
      {!!a?.cards.length && <Panel title="Shared cards" n={a.cards.length}>{a.cards.map((c) => <div className="li" key={c}><Box n="credit-card" /><span className="tx"><b>{c}</b><span className="xs mut">Sees their own purchases, not the bill</span></span></div>)}</Panel>}
      {a && !whole && <Panel title="Alerts on their phone" n={a.alerts.length}>{a.alerts.length ? a.alerts.map((n) => <Mark key={n} on text={ALERTS[n]} />) : <Empty>All alerts are off.</Empty>}</Panel>}
    </div></div>;
}
/** On Home: who is in the group. */
export function PeopleCard() {
  const { people } = usePeople(), here = people.filter((p) => !p.gone);
  if (!here.length) return null;
  return <a className="card pad row g16 linkrow" href="/people" onClick={(e) => { e.preventDefault(); go('/people'); }}><span className="stack" aria-hidden>{here.slice(0, 5).map((p) => <Face key={p.id} p={p} s={36} />)}</span><span className="tx"><b style={{ display: 'block' }}>{here.length} {here.length === 1 ? 'person' : 'people'} in this group</b><span className="xs mut" style={{ display: 'block' }}>What each one sees and can spend</span></span><span className="mut"><Icon n="chevron-right" s={18} /></span></a>;
}
