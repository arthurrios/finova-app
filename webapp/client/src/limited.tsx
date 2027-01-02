// Home for someone who sees only a part of the group: what they can still spend, and only the rows they hold. The sums of
// the whole group are never worked out here, because this page does not have them.
import { catIcon, look, TxRow } from './parts';
import { budgetMonth, dayOf, daysIn, monthName, monthOf, monthShort, type Tx } from './model';
import { faceOf, type Limit as Row } from './rights';
import { PeopleCard } from './people';
import { useStore } from './store';
import { Bar, Box, Empty, Icon, Money, Panel, Rows, cash } from './ui';

export function LimitedHome() {
  const s = useStore(), me = s.mine;
  if (!me) return null;
  const { view: v, rights: r } = me, face = faceOf(r, v, me.entries, s.me.id!), over = face.kind !== 'balance' && face.limit != null && face.headline < 0, now = monthOf(s.today) === s.month;
  const say = { balance: now ? 'Balance today' : 'Balance at the end of the month', ownLimit: over ? 'Over your limit' : 'You can still spend', groupLimit: over ? 'Over the group’s limits' : 'Left in the group’s limits', spent: 'You spent this month' }[face.kind];
  const rows = s.data.txs.filter((t) => budgetMonth(t) === s.month && !t.transfer && !(t.unlisted === 'head' && !t.cents)).sort((a, b) => b.date.localeCompare(a.date)), shown = (t: Tx) => <TxRow key={t.id} t={t} />;
  const own = rows.filter((t) => t.log?.by === s.me.id), others = rows.filter((t) => t.log?.by !== s.me.id);
  const limit = (l: Row) => <div className="li" key={l.key ?? ''}><Box {...(l.key == null ? { n: 'wallet' } : look(l.name))} /><span className="tx"><b>{l.key == null ? (v.limits.length > 1 ? 'Everything else' : 'Everything') : l.name}</b><span className="xs mut v n">{cash(l.used)} / {cash(l.limit)}</span><Bar part={l.limit ? l.used / l.limit : l.used ? 2 : 0} /></span><span className="col" style={{ alignItems: 'flex-end' }}><Money c={Math.abs(l.limit - l.used)} /><span className="xs mut">{l.used > l.limit ? 'over' : 'left'}</span></span></div>;
  const nothing = !v.limits.length && !v.whole.length && !v.progress.length && !v.addOnly.length;
  return <>
    <div className="bn lines m"><span className="acc"><Icon n="eye" /></span><span className="sp"><b style={{ display: 'block' }}>You see a part of this group</b>{me.from || 'The owner'} chose what you see here. {s.places.length > 1 ? 'Your own money is in Personal. Switch with the button at the top.' : 'The rest of the group stays closed to you.'}</span></div>
    <div className="cols">
      <div className="col g20">
        <section className="dk" aria-label={`${monthName(s.month)}: ${say}`}>
          <h2 className="b" style={{ textTransform: 'uppercase' }}>{monthShort(s.month)} <span className="mut xs">/ {s.month.slice(0, 4)}</span></h2><hr />
          <div className="mut">{say}</div><div className={`t-lg ${over ? 'rd' : ''}`}><Money roll c={over ? -face.headline : face.headline} sign={face.kind === 'balance'} /></div>
          {face.kind === 'balance' && v.forecast != null && <div className="row" style={{ marginTop: 12 }}><span className="mut sp">End of month</span><Money roll c={v.forecast} sign /></div>}
          {face.limit != null && <><div className="row" style={{ marginTop: 18 }}><div><div className="mut xs">{face.kind === 'groupLimit' ? 'Used' : 'You spent'}</div><Money roll c={face.used} className="n" /></div><span className="sp" /><div style={{ textAlign: 'right' }}><div className="mut xs">{face.kind === 'groupLimit' ? 'Limit' : 'Your limit'}</div><Money roll c={face.limit} className="n" /></div></div><Bar edge part={face.limit ? face.used / face.limit : face.used ? 2 : 0} /></>}
          {face.limit != null && now && <p className="xs mut" style={{ marginTop: 10 }}>{daysIn(s.month) - dayOf(s.today) + 1} days left in {monthName(s.month)}, with today</p>}
        </section>
        {v.limits.length > 0 && <Panel title="Your limits" n={v.limits.length}>{v.limits.map(limit)}</Panel>}
        {v.whole.length > 0 && <Panel title="Shared with you" n={v.whole.length}>{v.whole.map(limit)}</Panel>}
        {v.progress.length > 0 && <Panel title="How much is used" n={v.progress.length}>{v.progress.map((p) => <div className="li" key={p.key}><Box {...look(p.name)} /><span className="tx"><b>{p.name}</b><span className="xs mut">{p.percent ? `About ${p.percent}% used` : 'Nothing used yet'}</span><Bar part={p.percent / 100} /></span></div>)}</Panel>}
        {v.addOnly.length > 0 && <Panel title="Where you can add" n={v.addOnly.length}>{v.addOnly.map((a) => <button type="button" className="li" key={a.key} disabled={!r.add || !s.can} onClick={() => s.open({ kind: 'tx', cat: a.name })}><Box n={catIcon(a.name)} /><span className="tx"><b>{a.name}</b><span className="xs mut">Add an expense</span></span><span className="mut"><Icon n="plus" s={18} /></span></button>)}</Panel>}
        {nothing && <Panel title="Your limits"><Empty>No limits were set for you in {monthName(s.month)}.</Empty></Panel>}
      </div>
      <div className="col g20">
        <Panel title="What you added" n={own.length}><Rows key={`own ${s.month}`} list={own} first={12}>{shown}</Rows>{!own.length && <Empty>You added nothing in {monthName(s.month)} yet.</Empty>}</Panel>
        {(others.length > 0 || r.others || r.income) && <Panel title="From the others" n={others.length}><Rows key={`others ${s.month}`} list={others} first={12}>{shown}</Rows>{!others.length && <Empty>Nothing that is shared with you in {monthName(s.month)}.</Empty>}</Panel>}
        <PeopleCard />
      </div>
    </div></>;
}
