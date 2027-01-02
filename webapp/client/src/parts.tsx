// The parts the screens share: month card, budget ring, rows, windows.
import { LOCALE, tr, trx } from './i18n';
import { canHaveCards, cardWallet, firstOpen, ownerOf, startWallet } from './accounts';
import { Fragment, useMemo, useRef, useState } from 'react';
import { addMonths, budgetMonth, dailyBalance, dateLabel, ledger, monthLabel, split, dayIn, dayNumber, dayOf, turnsAt, daysIn, monthName, monthOf, monthShort, ordinal, parseMoney, startDay, statementDates, type Allocation, type Missing, type Card, type Month, type Tx } from './model';
import { like, likeMissing } from './allocate';
import { CATEGORIES, nameOf, pickable, TINTS } from './sample';
import { divided, seesAll, type Link, type Log, type Person } from './family';
import { useTween } from './motion';
import { FREE, hover, pin, sliceAt, tagKey, usePick, useUnpin, type Slice } from './pick';
import { nextDays, samePattern, type Pattern, type Scope, type Weekend } from './repeat';
import { everyText, RepeatForm, withDay } from './repeat-form';
import { Shares } from './split-windows';
import { useStore } from './store';
import { account } from './views';
import { Arrow, Bar, Box, Button, Drawer, Facts, Field, Icon, IconButton, Modal, Money, Panel, cash, CURRENCIES, currencyIcon, currencyName, decimalsOf, plain, rateText, Roll, round, Seg, Select, short, sign, Switch } from './ui';
import { go } from './router';
import { repairOf } from './loose';
import { stayed } from './write';

export const catIcon = (cat: string) => CATEGORIES[cat] ?? 'Tag';
/** How a category looks in a row: its icon, in the color the person chose. */
export const look = (cat: string, transfer?: boolean) => (transfer ? { n: 'arrow-right-left' } : { n: catIcon(cat), tint: TINTS[cat] });
const GREY = '#7E807E';
export const useTagOf = () => { const { data } = useStore(); return (cat: string) => data.tags.find((t) => t.cats.includes(cat)) ?? { id: '', name: tr('Untagged'), color: GREY, cats: [] }; };
const DarkTitle = ({ month }: { month: string }) => <h2 className="b" style={{ textTransform: 'uppercase' }}>{monthShort(month)} <span className="mut xs">/ {month.slice(0, 4)}</span></h2>;

export function MonthCard() {
  const { rows, start, month, today, plan, about } = useStore(), toBudget = useToBudget();
  const total = daysIn(month);
  const now = monthOf(today) === month ? dayOf(today) : month < monthOf(today) ? total : 0;
  const [picked, setPicked] = useState<{ month: string; day: number } | null>(null);
  // The current month opens on today, like the phone. Other months open on their last day.
  const day = picked?.month === month ? picked.day : startDay(month, today);
  const days = dailyBalance(rows, start, month);
  const drawn = useTween(days);
  const lo = Math.min(...drawn), hi = Math.max(...drawn), room = (hi - lo) * 0.12 || 1000;
  const x = (d: number) => ((d - 1) / (total - 1)) * 1000;
  const y = (v: number) => 120 - ((v - lo + room) / (hi - lo + 2 * room)) * 120;
  const line = (from: number, to: number) => { let p = ''; for (let d = from; d <= to; d++) p += d === from ? `M${x(d)} ${y(drawn[d - 1])}` : `H${x(d)}V${y(drawn[d - 1])}`; return p; };
  const at = `${((day - 1) / (total - 1)) * 100}%`;
  const marks = [1, 8, 15, 22, total].filter((d) => !now || now === total || Math.abs(d - now) > 2);
  return (
    <section className="dk" aria-label={tr('{0} balance', monthName(month))}>
      <div className="row"><DarkTitle month={month} /><span className="sp" /><IconButton label={tr('Edit budget')} n="gear" small s={22} onClick={toBudget} /></div><hr />
      <div className="row wrap"><div><div className="mut">{trx('Balance on the {0}', ordinal(day))}</div><div className="t-lg">{about && tr('≈ ')}<Money roll c={days[day - 1]} sign /></div></div><span className="sp" />
        <div className="hide-s row g16">{now > 0 && now < total && <div style={{ textAlign: 'right' }}><div className="mut xs">{trx('Today, {0} {1}', monthShort(month), now)}</div><Money roll c={days[now - 1]} sign /></div>}<div style={{ textAlign: 'right' }}><div className="mut xs">{tr('End of month')}</div><Money roll c={days[total - 1]} sign /></div></div></div>
      <div style={{ position: 'relative', height: 130, margin: '18px 12px 6px', flex: '1 0 130px' }}>
        <svg className="reveal" width="100%" height="100%" viewBox="0 0 1000 120" preserveAspectRatio="none" role="img" aria-label={tr('Balance for each day of {0}', monthName(month))} style={{ overflow: 'visible' }}>
          <path d={`${line(1, total)}V120H0Z`} fill="rgba(218,75,221,.10)" />
          {now > 1 && <path d={line(1, now)} fill="none" stroke="var(--dmag)" strokeWidth="2.5" vectorEffect="non-scaling-stroke" strokeLinejoin="round" />}
          {now < total && <path d={line(Math.max(now, 1), total)} fill="none" stroke="var(--dmag)" strokeWidth="2" strokeDasharray="4 5" vectorEffect="non-scaling-stroke" opacity=".8" />}
        </svg>
        <div style={{ position: 'absolute', top: 0, bottom: 0, width: 1, background: '#676767', left: at }} className="follow" />
        <div style={{ position: 'absolute', width: 12, height: 12, borderRadius: '50%', background: '#F9FBF9', border: '3px solid var(--dmag)', transform: 'translate(-50%,-50%)', left: at, top: `${(y(drawn[day - 1]) / 120) * 100}%` }} className="follow" />
      </div>
      <input className="rng" type="range" min={1} max={total} value={day} onChange={(e) => setPicked({ month, day: Number(e.target.value) })} aria-label={tr('Day of the month')} aria-valuetext={dateLabel(dayIn(month, day))} style={{ '--p': at } as React.CSSProperties} />
      <div className="xs mut" aria-hidden style={{ position: 'relative', height: 16, margin: '2px 12px 14px' }}>
        {marks.map((d) => <span key={d} style={{ position: 'absolute', transform: 'translateX(-50%)', left: `${((d - 1) / (total - 1)) * 100}%` }}>{d}</span>)}
        {now > 0 && now < total && <span style={{ position: 'absolute', transform: 'translateX(-50%)', left: `${((now - 1) / (total - 1)) * 100}%`, color: '#F9FBF9', fontWeight: 700 }}>{tr('Today')}</span>}
      </div>
      <div className="row"><div><div className="mut xs">{tr('Used')}</div><Money roll c={plan.used} className="n" /></div><span className="sp" /><div style={{ textAlign: 'right' }}><div className="mut xs">{tr('Limit')}</div><Money roll c={plan.budget} className="n" /></div></div>
      <Bar edge part={plan.budget ? plan.used / plan.budget : 0} />
    </section>
  );
}

/** One piece of the ring, with the same gap at both edges. */
function arc(a0: number, a1: number, r0: number, r1: number, inset = 2) {
  const gap = inset + 0.6, p = (r: number, a: number) => `${(85 + r * Math.sin(a)).toFixed(2)} ${(85 - r * Math.cos(a)).toFixed(2)}`;
  r0 += inset; r1 -= inset;
  const d0 = gap / r1, d1 = gap / r0;
  if (a1 - a0 < 2 * d1 + 0.01) { const m = (a0 + a1) / 2; return `M${p(r0, m)}L${p(r1, m)}`; }
  const big = a1 - a0 - 2 * d0 > Math.PI ? 1 : 0;
  return `M${p(r1, a0 + d0)}A${r1} ${r1} 0 ${big} 1 ${p(r1, a1 - d0)}L${p(r0, a1 - d1)}A${r0} ${r0} 0 ${big} 0 ${p(r0, a0 + d1)}Z`;
}
/** All wallets: the total and its parts. One wallet: the list of months. */
const useToBudget = () => { const { all, can, open } = useStore(); return () => (all && can ? open({ kind: 'split', cat: '' }) : go('/budgets/monthly')); };
export function BudgetCard() {
  const { plan, month, rows, start, data, can, open } = useStore(), toBudget = useToBudget();
  const pick = usePick(), ring = useRef<SVGSVGElement>(null);
  useUnpin();
  const days = dailyBalance(rows, start, month);
  const end = days[days.length - 1];
  const left = plan.allocations.reduce((a, x) => a + Math.max(0, x.planned - x.used), 0);
  const whole = Math.max(plan.budget, plan.allocated, 1), turn = 2 * Math.PI, most = plan.allocations[0]?.planned ?? 1;
  const swept = useTween([...plan.allocations.map((x) => (x.planned / whole) * turn)], 0, 600);
  let a = 0;
  const slices: Slice[] = [], tagSlices: Slice[] = [];
  const outer = plan.allocations.map((x, i) => { const w = swept[i], k = 0.35 + 0.65 * Math.sqrt(x.planned / most), from = a; a += w; slices.push({ key: x.cat, from, to: a }); return { key: x.cat, d: arc(from, a, 66, 85), color: `rgb(${[218, 75, 221].map((c) => Math.round(c * k)).join()})`, label: tr('{0}: {1} used of {2}', x.cat, cash(x.used), cash(x.planned)) }; });
  const free = turn - a > 0.02 ? arc(a, turn, 66, 85) : null;
  if (free) slices.push({ key: FREE, from: a, to: turn });
  a = 0;
  const tagged = (cat: string) => data.tags.find((t) => t.cats.includes(cat));
  const groups = !data.tags.length ? [] : [...data.tags.map((t) => ({ name: t.name, color: t.color, sum: plan.allocations.filter((x) => tagged(x.cat)?.id === t.id).reduce((s, x) => s + x.planned, 0) })), { name: tr('Untagged'), color: GREY, sum: plan.allocations.filter((x) => !tagged(x.cat)).reduce((s, x) => s + x.planned, 0) }].filter((g) => g.sum);
  const inswept = useTween(groups.map((g) => (g.sum / whole) * turn), 0, 600);
  const inner = groups.map((g, i) => { const from = a; a += inswept[i]; tagSlices.push({ key: tagKey(g.name), from, to: a }); return { ...g, d: arc(from, a, 55, 62, 1) }; });
  // What the middle says: the lit slice, or the whole budget.
  const one = plan.allocations.find((x) => x.cat === pick.lit), group = groups.find((g) => tagKey(g.name) === pick.lit);
  const middle = one ? { name: one.cat, value: one.planned, note: tr('{0} used', short(one.used)) } : group ? { name: group.name, value: group.sum, note: tr('In this tag') } : pick.lit === FREE && free ? { name: tr('Unallocated'), value: Math.max(0, plan.unallocated), note: tr('Free to plan') } : null;
  const lit = middle ? pick.lit : null;
  const shade = (key: string, cat?: string) => (!lit || lit === key || (cat && group && (tagged(cat)?.name ?? tr('Untagged')) === group.name) ? (lit ? 'sl on' : 'sl') : 'sl off');
  const at = (e: React.PointerEvent | React.MouseEvent, touch: boolean) => {
    const b = ring.current!.getBoundingClientRect(), x = e.clientX - b.left - b.width / 2, y = e.clientY - b.top - b.height / 2;
    const r = (Math.hypot(x, y) / b.width) * 170, angle = (Math.atan2(x, -y) + turn) % turn;
    if (r > (touch ? 96 : 87) || r < (groups.length ? 52 : touch ? 54 : 64)) return null;
    return sliceAt(groups.length && r < 64 ? tagSlices : slices, angle, touch);
  };
  const choose = (key: string | null) => {
    const next = key === pick.pinned ? null : key;
    pin(next);
    if (next) requestAnimationFrame(() => showRow(next, ring.current));
  };
  const keys = slices.map((x) => x.key), stop = lit && keys.includes(lit) ? lit : keys[0];
  const onKey = (e: React.KeyboardEvent) => {
    const step = { ArrowRight: 1, ArrowDown: 1, ArrowLeft: -1, ArrowUp: -1 }[e.key];
    if (step) { e.preventDefault(); const k = keys[(keys.indexOf(stop) + step + keys.length) % keys.length]; ring.current?.querySelectorAll<SVGPathElement>('[role=button]')[keys.indexOf(k)]?.focus(); } else if (e.key === 'Enter' || e.key === ' ') { e.preventDefault(); choose(stop); }
  };
  const press = (key: string, label: string) => ({ role: 'button', tabIndex: key === stop ? 0 : -1, 'aria-label': label, 'aria-pressed': pick.pinned === key, onFocus: (e: React.FocusEvent) => { if (e.target.matches(':focus-visible')) hover(key); }, onBlur: () => hover(null) });
  return (
    <section className="dk" aria-label={tr('Budget')}>
      <div className="row"><DarkTitle month={month} /><span className="sp" /><IconButton label={tr('Edit budget')} n="gear" small s={22} onClick={toBudget} /></div><hr />
      <div className="row" style={{ alignItems: 'flex-start', marginBottom: 12 }}><div><div className="mut xs">{trx('By {0} {1}', monthShort(month), ordinal(days.length))}</div><div className="b v">{end < 0 ? '−' : ''}<Roll text={short(end)} /></div></div><span className="sp" /><div style={{ textAlign: 'right' }}><div className="mut xs">{tr('If fully used')}</div><div className={`b v ${end - left >= 0 ? 'gr' : ''}`} style={end - left < 0 ? { color: 'var(--dred)' } : undefined}>{end - left < 0 ? '−' : ''}<Roll text={short(end - left)} /></div></div></div>
      <div style={{ position: 'relative', width: 190, height: 190, margin: '0 auto' }}>
        <svg ref={ring} className="ring" data-pick width="190" height="190" viewBox="0 0 170 170" role="group" aria-label={tr('Budget split by allocation, {0} in total', cash(plan.budget))} onKeyDown={onKey} onClick={(e) => choose(at(e, (e.nativeEvent as PointerEvent).pointerType === 'touch'))} onPointerMove={(e) => { if (e.pointerType !== 'touch') hover(at(e, false)); }} onPointerLeave={(e) => { if (e.pointerType !== 'touch') hover(null); }}>
          {outer.map((o) => <path key={o.key} d={o.d} fill={lit === o.key ? 'var(--dmag)' : o.color} stroke={lit === o.key ? 'var(--dmag)' : o.color} strokeWidth="3" strokeLinejoin="round" className={shade(o.key, o.key)} {...press(o.key, o.label)} />)}
          {free && <path d={free} fill="#494A49" stroke="#494A49" strokeWidth="3" strokeLinejoin="round" className={shade(FREE)} {...press(FREE, tr('Unallocated: {0}', cash(Math.max(0, plan.unallocated))))} />}
          {inner.map((o) => <path key={o.name} d={o.d} fill={o.color} stroke={o.color} strokeWidth="2" strokeLinejoin="round" className={one && (tagged(one.cat)?.name ?? 'Untagged') === o.name ? 'sl' : shade(tagKey(o.name))} />)}
        </svg>
        <div style={{ position: 'absolute', inset: 0, display: 'flex', flexDirection: 'column', alignItems: 'center', justifyContent: 'center', pointerEvents: 'none' }}>{middle ? <div className="mid" key={lit}><b className="xs">{middle.name}</b><span className="t-md v">{round(middle.value)}</span><span className="xs mut v n">{middle.note}</span>{one && pick.pinned === one.cat && <button type="button" data-pick className="lk xs" onClick={() => open({ kind: 'allocationDetails', cat: one.cat })}>{tr('See details')}</button>}</div> : <><span className="t-md v"><Roll text={round(plan.budget)} /></span><span className="xs mut">{tr('Total Budget')}</span></>}</div>
      </div>
      <div className="row" style={{ marginTop: 'auto', paddingTop: 16 }}><div><div className="mut xs">{plan.unallocated < 0 ? tr('Over the budget') : tr('Unallocated')}</div><Money roll c={plan.unallocated} /></div><span className="sp" /><div style={{ textAlign: 'right' }}><div className="mut xs">{tr('Used')}</div><Money roll c={plan.used} /></div></div>
      <Bar edge part={plan.budget ? plan.used / plan.budget : 0} />
      {can && !plan.budget && <div style={{ marginTop: 16 }} data-coach="set-budget"><Button look="w sm" onClick={toBudget}>{trx('Set a budget for {0}', monthName(month))}</Button></div>}
    </section>
  );
}

/** Brings the row of a slice into view, but never pushes the ring itself off the screen. */
function showRow(key: string, ring: Element | null) {
  const row = [...document.querySelectorAll<HTMLElement>('[data-cat]')].find((r) => r.dataset.cat === key), box = ring?.closest('.main');
  if (!row || !ring || !box) return;
  const down = row.getBoundingClientRect().bottom + 16 - box.getBoundingClientRect().bottom, room = ring.getBoundingClientRect().top - box.getBoundingClientRect().top - 8;
  if (down > 0 && down <= room) box.scrollBy({ top: down, behavior: matchMedia('(prefers-reduced-motion: reduce)').matches ? 'auto' : 'smooth' });
}
/** Ties an allocation row to its slice: pointing at one lights the other. */
export function useSlice(cat: string) {
  const { lit } = usePick(), tag = useTagOf()(cat);
  return { 'data-pick': true, 'data-cat': cat, className: `li ${lit === cat || lit === tagKey(tag.name) ? 'lit' : ''}`, onPointerEnter: (e: React.PointerEvent) => { if (e.pointerType !== 'touch') hover(cat); }, onPointerLeave: (e: React.PointerEvent) => { if (e.pointerType !== 'touch') hover(null); } };
}

export const openRow = (t: Tx, open: ReturnType<typeof useStore>['open']) => (t.statement ? go(`/cards/${t.statement}`) : open({ kind: 'details', id: t.id }));
/** A member's photo, or the first letters of their name. */
export const Face = ({ p, s = 32 }: { p?: Person; s?: number }) => (p?.photo ? <img className={`av ${p.gone ? 'off' : ''}`} src={p.photo} width={s} height={s} alt="" /> : <span className={`ini ${!p || p.gone ? 'off' : ''}`} aria-hidden style={{ width: s, height: s, fontSize: Math.max(8, Math.round(s * 0.38)) }}>{p?.initials ?? '?'}</span>);
export const usePeople = () => { const { real, me } = useStore(), people = real?.people ?? [], self = people.find((p) => p.id === me.id); return { people, /** Whether this login may see how the group is set up. */ all: !self || seesAll(self), find: (id?: string) => people.find((p) => p.id === id), /** How a sentence starts with this person. */ who: (id?: string) => (id && id === me.id ? tr('You') : people.find((p) => p.id === id)?.name ?? (id ? tr('Former member') : tr('Someone'))) }; };
/** Who added a row of a family group: only the face, the name is in the details. */
export function By({ t, s = 18 }: { t: Tx; s?: number }) {
  const { people, find, who } = usePeople();
  return people.length && t.log?.by ? <span style={{ flex: 'none', display: 'inline-flex' }} title={tr('Added by {0}', who(t.log.by))}><Face p={find(t.log.by)} s={s} /><span className="sr">{trx('Added by {0}, ', who(t.log.by))}</span></span> : null;
}
const moment = (t: number) => new Date(t).toLocaleString(LOCALE, { month: 'short', day: 'numeric', year: 'numeric', hour: 'numeric', minute: '2-digit' });
/** Who added a row of a family group, and who changed what. */
function InGroup({ log }: { log?: Log }) {
  const { people, find, who } = usePeople();
  const [all, setAll] = useState(false);
  if (!log || !people.length) return null;
  const line = (key: string, id: string | undefined, text: string, at?: number) => <li key={key}><Face p={find(id)} /><div className="sp"><b>{text}</b>{at && <div className="xs mut">{moment(at)}</div>}</div></li>;
  return <section className="card" style={{ background: 'var(--surface)', flex: 'none' }}><div className="ch"><h2 className="cap">{tr('In the group')}</h2><span className="sp" />{log.changes.length > 0 && <button type="button" className="lk" aria-expanded={all} onClick={() => setAll(!all)}>{all ? tr('Hide changes') : tr('Show changes ({0})', log.changes.length)}</button>}</div>
    <ul className="steps">{line('made', log.by, log.by ? tr('Added by {0}', who(log.by) === tr('You') ? tr('you') : who(log.by)) : tr('Added before the group kept who adds'), log.at)}{all && [...log.changes].reverse().map((c, k) => line(String(k), c.by, c.text ? tr('{0} changed {1}', who(c.by), c.text) : tr('{0} brought it back', who(c.by)), c.at))}</ul>
    {all && <p className="xs mut" style={{ padding: '0 20px 16px' }}>{tr('Shows the last change of each detail.')}</p>}</section>;
}
/** A person's limit, with what is used and left. */
export function Limit({ icon, name, limit, used, go }: { icon: string; name: string; limit: number; used: number; go?: () => void }) {
  const inside = <><Box n={icon} /><span className="tx"><b>{name}</b><span className="xs mut v n">{cash(used)} / {cash(limit)}</span><Bar part={limit ? used / limit : used ? 2 : 0} /></span><span className="col" style={{ alignItems: 'flex-end' }}><Money c={Math.abs(limit - used)} /><span className="xs mut">{used > limit ? tr('over') : tr('left')}</span></span></>;
  return go ? <button type="button" className="li" onClick={go}>{inside}</button> : <div className="li">{inside}</div>;
}
/** A repeating expense whose category has no allocation in the month. */
export function MissingRow({ m }: { m: Missing }) {
  const s = useStore();
  return <button type="button" className="li" onClick={() => s.open(!s.can ? { kind: 'details', id: m.id } : { kind: 'allocation', cat: m.cat, from: m })}><Box {...look(m.cat)} off /><span className="tx"><b>{m.title}</b><span className="xs mut">{trx('No allocation · {0}', m.every)}</span></span><Money c={m.cents} /></button>;
}

/** Rows of one month. A small gap, without words, parts what is coming from what already happened. */
export const monthRow = (list: Tx[], today: string, month?: string) => (t: Tx, i: number) => <Fragment key={t.id}>{turnsAt(list, i, today) && <div className="turn" aria-hidden />}<TxRow t={t} full={!!month && monthOf(t.date) !== month} /></Fragment>;
export function TxRow({ t, full, cur }: { t: Tx; full?: boolean; cur?: string }) {
  const { open, plan, statements } = useStore();
  const count = t.statement ? statements.find((s) => s.id === t.statement)?.txs.length : 0;
  const off = t.cents < 0 && !t.statement && !t.transfer && plan.outside.some((o) => o.cat === t.cat);
  return (
    <button type="button" className="li" onClick={() => openRow(t, open)}>
      <Box {...look(t.cat, t.transfer)} off={off} />
      <span className="tx"><b>{t.title}</b><span className="xs mut by"><By t={t} /><span>{full ? dateLabel(t.date) : dayNumber(t.date)}{t.at ? ` · ${t.at}` : ''}{count ? tr(' · {0} transactions', count) : ''}</span></span></span>
      {t.fx && <span className="xs mut v n hide-s" title={tr('Received in {0}', t.fx.cur)}>{cash(t.fx.cents, t.fx.cur)}</span>}
      {t.repeats && <span className="mut" title={t.every ?? tr('Repeats')}><Icon n="reload" s={16} /></span>}{t.installment && <span className="xs mut">({t.installment.join('/')})</span>}{t.whole && <span className="xs mut">{trx('{0}x', t.whole)}</span>}{t.early && <span className="xs mut">{tr('Paid early')}</span>}{t.refunded && <span className="xs mut">{tr('Cancelled')}</span>}
      <Amount t={t} cur={cur} />
    </button>
  );
}
/** In its own currency. A transfer inside "All wallets" is neither in nor out. */
export const Amount = ({ t, cur }: { t: Tx; cur?: string }) => <><Money c={t.was?.cents ?? t.cents} cur={t.was?.cur ?? cur} />{t.joined ? <span className="mut" style={{ display: 'inline-flex' }}><Icon n="arrow-right-left" s={14} /></span> : <Arrow up={t.cents > 0} />}</>;
export function AllocationRow({ a }: { a: Allocation }) {
  const s = useStore(), { open } = s;
  const tag = useTagOf()(a.cat);
  return (
    <button type="button" {...useSlice(a.cat)} onClick={() => open({ kind: 'allocationDetails', cat: a.cat })}>
      <Box {...look(a.cat)} /><span className="tx"><b>{a.cat}</b><span className="xs mut" style={{ display: 'flex', gap: 6, alignItems: 'center' }}>{s.data.tags.length > 0 && <span className="dot" style={{ background: tag.color }} title={tag.name} />}<span className="v n">{cash(a.used)} / {cash(a.planned)}</span></span></span>
      <Money c={a.planned - a.used} /><Arrow up={a.planned >= a.used} />
    </button>
  );
}

export const COLORS: Record<string, string> = { black: '#000,#555', orange: '#F97316,#EA580C', purple: '#8B5CF6,#6D28D9', gold: '#F59E0B,#D97706', blue: '#3B82F6,#1D4ED8', green: '#10B981,#059669', platinum: '#64748B,#475569', red: '#EF4444,#B91C1C' };
export const CardFace = ({ name, last4, brand, color, main }: { name: string; last4: string; brand: string; color: string; main?: boolean }) => (
  <div className="cc" style={{ background: `linear-gradient(135deg,${COLORS[color] ?? COLORS.black})` }}><div className="row"><span className="b">{name}</span><span className="sp" />{main && <span className="pill" style={{ background: 'rgba(0,0,0,.28)', color: '#fff', fontSize: 10 }}>{tr('DEFAULT')}</span>}</div><div className="row"><span style={{ opacity: 0.8 }}>**** **** **** {last4}</span><span className="sp" /><b>{brand === 'Other' ? '' : brand}</b></div></div>
);

export const CategorySelect = ({ value, onChange, income, skip = [] }: { value: string; onChange: (v: string) => void; income?: boolean; skip?: string[] }) => <Select label={tr('Category')} value={value} onChange={onChange} options={pickable(income, value).filter((c) => !skip.includes(c)).map((c) => [c, c])} lead={<span className="ic"><Icon n={catIcon(value)} /></span>} />;
/** What the form starts with. The made-up data and the phone do not have the same list. */
const usual = (income: boolean) => { const all = pickable(income), want = nameOf(income ? 'salary' : 'groceries'); return all.includes(want) ? want : all[0] ?? ''; };
export const inputMoney = (cents?: number, cur?: string) => (cents ? plain(cents, cur) : '');
const Option = ({ title, sub, on, onClick, disabled }: { title: string; sub: string; on: boolean; onClick: () => void; disabled?: boolean }) => <button type="button" className={`opt ${on ? 'on' : ''}`} aria-pressed={on} onClick={onClick} disabled={disabled}><span className="rad" /><span><b style={{ display: 'block' }}>{title}</b><span className="xs mut">{sub}</span></span></button>;

export function TxWindow({ edit, cat: given }: { edit?: Tx; cat?: string }) {
  const s = useStore();
  const inMonth = monthOf(s.today) === s.month ? s.today : `${s.month}-01`;
  const [title, setTitle] = useState(edit?.title ?? '');
  const [income, setIncome] = useState(edit ? edit.cents > 0 : false);
  const [value, setValue] = useState(edit ? inputMoney(edit.cents, s.data.wallets.find((w) => w.id === edit.wallet)?.currency) : '');
  const [date, setDate] = useState(edit?.date ?? inMonth);
  const [cat, setCat] = useState(edit?.cat ?? given ?? usual(false));
  const [card, setCard] = useState(edit?.card ?? '');
  // A wallet's own page counts as that wallet being open. Anywhere else, what Home shows decides.
  const [wallet, setWallet] = useState(() => edit?.wallet ?? startWallet(s.data, { open: /^\/wallets\/([^/]+)$/.exec(location.pathname)?.[1] ?? (s.all ? undefined : s.main.id), outside: s.view ? s.outside : undefined, last: s.lastWallet() }));
  /** Paid with a card. Which one may still be open. */
  const [byCard, setByCard] = useState(!!edit?.card);
  const [note, setNote] = useState('');
  const [mode, setMode] = useState<'once' | 'monthly' | 'installments'>('once');
  const [parts, setParts] = useState('2');
  const [repeat, setRepeat] = useState<Pattern>(edit?.pattern ?? { unit: 'm', every: 1, days: [dayOf(edit?.date ?? inMonth)] }), [off, setOff] = useState<Weekend>(edit?.weekend ?? 'exact'), [scope, setScope] = useState<Scope>('one');
  const [tried, setTried] = useState(false), [allocate, setAllocate] = useState(false);
  // Deleted while the form is open: never another one without a word.
  const here = s.data.wallets.find((w) => w.id === wallet), several = !edit && s.data.wallets.length > 1;
  const cents = parseMoney(value, decimalsOf((here ?? s.main).currency));
  const errors = { title: title.trim() ? '' : tr('Write a title'), value: cents ? '' : tr('Write an amount above zero'), date: /^\d{4}-\d{2}-\d{2}$/.test(date) ? '' : tr('Choose a date'), wallet: here || edit ? '' : tr('Choose the wallet'), card: !income && byCard && !card ? tr('Choose a card') : '' };
  const mine = (c: Card, closing?: Month) => s.data.wallets.find((w) => w.id === ownerOf(s.data, c.accounts, closing)) ?? s.main;
  const named = canHaveCards(s.data).length > 1, foreign = !!here && !canHaveCards(s.data).includes(here);
  // Every card can pay: the card decides the wallet. Those of the chosen wallet come first. Another currency has no cards.
  const cards = s.data.cards.filter((c) => (!c.gone && (edit || !foreign)) || c.id === edit?.card).sort((a, b) => (edit ? 0 : Number(mine(b).id === wallet) - Number(mine(a).id === wallet))), chosen = cards.find((c) => c.id === card);
  const dates = chosen && !errors.date ? statementDates(chosen, date) : null;
  // The whole repeat at once: never when one of its rows is tied to other money, an exchange rate or an owner's limits.
  const row = edit && s.data.txs.find((t) => t.id === edit.id), series = row?.pattern && row.series && !s.mine && (row.wallet === s.main.id || row.card) ? s.data.txs.filter((t) => t.series === row.series) : [], free = (list: Tx[]) => list.length > 1 && list.every((t) => !t.locked && !t.rated);
  const scopes: [Scope, string][] = [['one', tr('Only this one')], ...(row && free(series.filter((t) => t.date >= row.date)) ? [['later', tr('This and later')] as [Scope, string], ...(free(series) ? [['all', tr('All of them')] as [Scope, string]] : [])] : [])];
  // Another wallet repeats every month on its day, like on the phones.
  const choosing = edit ? scope !== 'one' : mode === 'monthly' && !s.mine && (wallet === s.main.id || (!income && !!card)), paid = !income && !!card, none = choosing && !errors.date && !nextDays(repeat, date, 'exact', 1).length;
  // Only in the plan of the main wallet, and only while the category has none in its first month. A card purchase counts in the month of its statement.
  const until = repeat.until && chosen ? dayIn(monthOf(statementDates(chosen, repeat.until).due), 31) : repeat.until, day = dates?.due ?? date;
  const also = edit || income || mode === 'once' || !cents || errors.date || wallet !== s.main.id || !s.plans || (dates && mode === 'monthly' && repeat.unit === 'w') ? undefined
    : mode === 'installments' ? like({ unit: 'm', every: 1, days: [dayOf(day)], until: dayIn(addMonths(monthOf(day), Number(parts) - 1), 31) }, day, s.today, split(cents, Number(parts))[0])
      : like(choosing ? { ...repeat, ...(until ? { until } : {}) } : { unit: 'm', every: 1, days: [dayOf(date)] }, dates ? dayIn(monthOf(day), dayOf(date)) : date, s.today, cents);
  const alone = also && !(cat in (s.data.allocations[also.months[0]?.m] ?? {})) ? also : undefined;
  const changeDate = (to: string) => { if (/^\d{4}-\d{2}-\d{2}$/.test(to) && to > '2000') { setRepeat((p) => withDay(p, date, to)); } setDate(to); };
  const save = () => {
    setTried(true);
    if (Object.values(errors).some(Boolean) || !cents || none) return;
    const signed = income ? cents : -cents, off2 = paid ? 'exact' as const : off;
    const to = { title: title.trim(), cat, ...(rated ? {} : { cents: signed }), date, card: income ? undefined : card || undefined };
    const swapped = edit && scope !== 'one' && !samePattern(repeat, date === edit.date ? edit.pattern! : withDay(edit.pattern!, edit.date, date));
    if (edit && scope !== 'one') s.editSeries(edit.id, { ...to, weekend: off2 }, scope, swapped ? repeat : undefined);
    else if (edit) s.editTx(edit.id, to);
    else s.addTx({ ...to, cents: signed, mode, parts: Number(parts), wallet, ...(choosing ? { repeat, weekend: off2 } : {}) }, allocate ? alone : undefined);
    s.setMonth(monthOf(date));
    s.close();
  };
  /** Someone with a limit hears it before they save, like on the phone. */
  const month = errors.date ? s.month : dates ? monthOf(dates.due) : monthOf(date), each = cents && !edit && mode === 'installments' ? Math.round(cents / Number(parts)) : cents, left = s.mine && !income && each ? s.mine.left(cat, month, each, edit && !income && edit.cat === cat && budgetMonth(edit) === month && edit.log?.by === s.me.id ? -edit.cents : 0) : undefined;
  // The parts of a card purchase follow their statements.
  const fixed = s.own && !!edit?.card && !!edit.installment;
  const away = wallet !== s.main.id, cur = (here ?? s.main).currency, rated = s.own && !!edit?.rated;
  const pick = (to: boolean) => { if (rated) return; setIncome(to); setCat(usual(to)); if (to && mode === 'installments') setMode('once'); };
  const payCard = (id: string) => { setCard(id); setNote(''); const c = s.data.cards.find((x) => x.id === id); if (c && !edit) setWallet(mine(c).id); };
  const payBy = (on: boolean) => { setByCard(on); setNote(''); if (!on) return setCard(''); const own = edit ? cards : cards.filter((c) => mine(c).id === wallet); payCard((own.find((c) => c.main) ?? own[0])?.id ?? ''); };
  /** What is typed stays. The amount keeps its number in the new currency, and a card of another wallet is taken away. */
  const moveTo = (id: string) => {
    const to = s.data.wallets.find((w) => w.id === id), from = decimalsOf(cur), less = to ? from - decimalsOf(to.currency) : 0;
    if (to && less > 0 && cents) setValue(inputMoney(Math.trunc(cents / 10 ** less), to.currency));
    setNote(chosen && !income ? tr('{0} belongs to {1}, so this is now cash or debit.', chosen.name, mine(chosen).name) : '');
    if (chosen || (to && !canHaveCards(s.data).includes(to))) { setCard(''); setByCard(false); }
    setWallet(id);
  };
  return (
    <Modal title={edit ? tr('Edit transaction') : tr('New transaction')} sub={fixed ? tr('This changes only this one. Its day and card follow the statement.') : edit?.series && scopes.length < 2 ? tr('This changes only this one.') : undefined} onClose={s.close} onSubmit={save} foot={<><Button look="sm q" onClick={s.close}>{tr('Cancel')}</Button><Button look="sm" submit>{tr('Save')}</Button></>}>
      <Field label={tr('Transaction title')} error={tried ? errors.title : ''}>{(p) => <input {...p} value={title} maxLength={60} onChange={(e) => setTitle(e.target.value)} autoComplete="off" />}</Field>
      <div className="row" role="group" aria-label={tr('Type')}><button type="button" className={`tsel sp gr ${income ? 'in' : ''}`} aria-pressed={income} onClick={() => pick(true)}><Icon n="up" s={16} />{tr('Income')}</button><button type="button" className={`tsel sp rd ${income ? '' : 'on'}`} aria-pressed={!income} onClick={() => pick(false)}><Icon n="down" s={16} />{tr('Expense')}</button></div>
      {several && <div><Select label={tr('Wallet')} value={here ? wallet : ''} onChange={moveTo} error={tried ? errors.wallet : ''} options={[...(here ? [] : [['', tr('Choose the wallet')] as [string, string]]), ...s.data.wallets.map((w) => [w.id, w.currency === s.main.currency ? w.name : `${w.name} · ${w.currency}`] as [string, string])]} />{!income && (note || (named && chosen)) && <p className="xs mut" role="status" style={{ marginTop: 6 }}>{note || tr('This card belongs to {0}.', mine(chosen!).name)}</p>}</div>}
      <div className="row" style={{ alignItems: 'flex-start' }}>
        <Field label={mode === 'installments' ? tr('Total value') : tr('Value')} error={tried ? errors.value : ''} lead={<span className="mut">{sign(cur)}</span>}>{(p) => <input {...p} disabled={rated} title={rated ? tr('Its value follows an exchange rate. Change it on your phone.') : undefined} inputMode="decimal" placeholder={plain(0, cur)} value={value} onChange={(e) => setValue(e.target.value)} autoComplete="off" />}</Field>
        {!fixed && <Field label={mode === 'once' ? tr('Date') : tr('Initial date')} error={tried ? errors.date : ''}>{(p) => <input {...p} type="date" value={date} onChange={(e) => changeDate(e.target.value)} />}</Field>}</div>
      <CategorySelect value={cat} onChange={setCat} income={income} />
      {left != null && <div className={`bn lines ${left < 0 ? 'a' : 'm'}`} role="status" style={{ flex: 'none' }}><span className={left < 0 ? 'am' : 'acc'}><Icon n={left < 0 ? 'info' : 'wallet'} /></span><span className="sp">{left < 0 ? <>{trx('This goes {0} over your limit in {1}. You can still save it.', <b className="v n">{cash(-left)}</b>, monthName(month))}</> : <>{trx('After this you can still spend {0} in {1}.', <b className="v n">{cash(left)}</b>, monthName(month))}</>}</span></div>}
      {!income && !fixed && !(away && edit && !edit.card) && cards.length > 0 && <><div className="fld"><span>{tr('Payment Method')}</span><div className="row" style={{ alignItems: 'stretch' }}><Option title={tr('Cash / Debit')} sub={tr('Affects balance immediately')} on={!byCard} onClick={() => payBy(false)} /><Option title={tr('Credit Card')} sub={tr('Goes to card statement')} on={byCard} onClick={() => payBy(true)} /></div></div>
        {byCard && <div><Select label={tr('Card')} value={card} onChange={payCard} error={tried ? errors.card : ''} options={[...(card ? [] : [['', tr('Choose a card')] as [string, string]]), ...cards.map((c) => [c.id, `${c.name} ****${c.last4}${named ? ` · ${mine(c).name}` : ''}`] as [string, string])]} />{chosen && dates && <p className="xs mut" style={{ marginTop: 6 }}>{trx('Goes to the statement due {0}{1}', dateLabel(dates.due), named && tr(', in {0}', mine(chosen, monthOf(dates.closing)).name))}</p>}</div>}</>}
      {scopes.length > 1 && <div className="fld"><span>{tr('What changes')}</span><Seg label={tr('What changes')} value={scope} onChange={setScope} options={scopes} /></div>}
      {!edit && <div className="fld"><span>{tr('Transaction mode')}</span><Seg label={tr('Transaction mode')} value={mode} onChange={setMode} options={income ? [['once', tr('Normal')], ['monthly', tr('Recurring')]] : [['once', tr('Normal')], ['monthly', tr('Recurring')], ['installments', tr('Installments')]]} /></div>}
      {!edit && mode === 'installments' && <Select label={tr('Number of Installments')} value={parts} onChange={setParts} options={Array.from({ length: 23 }, (_, k) => [String(k + 2), `${k + 2} × ${cash((cents ?? 0) / (k + 2), cur)}`])} />}
      {choosing && <RepeatForm value={repeat} set={setRepeat} date={date} today={s.today} weekend={off} setWeekend={setOff} onCard={paid} bad={none} note={edit ? tr('Days that already passed do not move.') : undefined} />}
      {alone && <div className="row"><div className="sp"><b>{tr('Also create an allocation')}</b><p className="xs mut">{trx('{0} for {1}, with the same repeat.', cash(alone.perTime * (alone.months[0]?.times ?? 1)), cat)}</p></div><Switch label={tr('Also create an allocation')} on={allocate} onChange={setAllocate} /></div>}
    </Modal>
  );
}

/** Money between Personal and a family group: the two sides are one transfer. */
function LinkNote({ link }: { link: Link }) {
  const { real, places } = useStore(), { find } = usePeople();
  const group = real?.place.kind === 'group' ? real.place.name : places.find((p) => p.kind === 'group' && p.record.group === link.groupId)?.name ?? tr('a family group');
  return <div className="bn m lines" style={{ flex: 'none' }}><span className="acc"><Icon n="arrow-right-left" /></span><span>{link.note && <b style={{ display: 'block' }}>{link.note}</b>}{link.waiting && <span style={{ display: 'block' }}>{trx('{0} has not added it to Personal yet.', find(link.to)?.name ?? tr('This person'))}</span>}{trx('Linked between Personal and {0}. Changing or deleting one side changes the other.', group)}</span></div>;
}

/** Months that lost their repeat, or old copies next to one: the phones offer the same (LooseSeries.kt). */
function Repairs({ id }: { id: string }) {
  const s = useStore(), plan = useMemo(() => s.ask((g) => repairOf(g, id)), [s.data, id]), [asking, setAsking] = useState(false);
  if (!plan) return null;
  const done = (act: () => void) => { s.close(); act(); }, no = <Button look="sm q" onClick={() => setAsking(false)}>{tr('Cancel')}</Button>, n = plan.ids.length, from = monthLabel(plan.from), to = monthLabel(plan.to);
  const extra = plan.extra > 0 && <span className="mut" style={{ display: 'block' }}>{tr('Second copies in the same month: {0}. They stay as they are.', plan.extra)}</span>;
  if (!asking) return <Button look="w o" icon={plan.kind === 'link' ? 'repeat' : 'trash-2'} onClick={() => setAsking(true)}>{plan.kind === 'link' ? tr('Link matching months') : tr('Delete old copies')} ({n})</Button>;
  if (plan.kind === 'link') return (
    <div className="bn m lines" role="alert" style={{ flex: 'none' }}><span className="acc"><Icon n="info" /></span><span className="sp"><b>{tr('Link these months?')}</b>
      <span className="mut" style={{ display: 'block' }}>{tr('{0} transactions with this name, from {1} to {2}, will become one repeat. You can then change or delete them together. Amounts and dates stay the same.', n, from, to)}</span>{extra}
      {plan.overlap !== 'none' && <span className="mut" style={{ display: 'block' }}>{plan.overlap === 'same' ? tr('Another repeat with this name already uses some of these months. These will be linked, but will not repeat.') : tr('Another repeat with this name, on another day, already uses some of these months. Repeat this one only if you want both.')}</span>}
      {plan.overlap !== 'same' && plan.missing.length > 0 && <span className="mut" style={{ display: 'block' }}>{tr('“Link and repeat” also adds the missing months: {0}.', plan.missing.length)}</span>}
      <span className="row g8 wrap" style={{ marginTop: 10 }}>{plan.overlap !== 'same' && <Button look="sm" onClick={() => done(() => s.link(plan, true))}>{tr('Link and repeat')}</Button>}<Button look={plan.overlap === 'same' ? 'sm' : 'sm o'} onClick={() => done(() => s.link(plan, false))}>{tr('Only link')}</Button>{no}</span></span></div>
  );
  return (
    <div className="bn lines a" role="alert" style={{ flex: 'none' }}><span className="am"><Icon n="info" /></span><span className="sp"><b>{tr('Delete the old copies?')}</b>
      <span className="mut" style={{ display: 'block' }}>{tr('{0} old transactions with this name, from {1} to {2}, are in the same months as the recurring one. They will be deleted. The recurring one and past dates stay.', n, from, to)}</span>{extra}
      {plan.amounts.length > 0 && <span className="mut" style={{ display: 'block' }}>{tr('The amount is different in some months: {0}. Which amounts do you want to keep?', plan.amounts.length)}</span>}
      <span className="row g8 wrap" style={{ marginTop: 10 }}>{plan.amounts.length ? <><Button look="sm r" onClick={() => done(() => s.dropCopies(plan, true))}>{tr('Keep the old amounts')}</Button><Button look="sm r" onClick={() => done(() => s.dropCopies(plan, false))}>{tr('Keep the new amounts')}</Button></> : <Button look="sm r" onClick={() => done(() => s.dropCopies(plan, false))}>{tr('Delete copies')}</Button>}{no}</span></span></div>
  );
}

export function TxDetails({ id }: { id: string }) {
  const s = useStore(), coming = useComing();
  const [asking, setAsking] = useState(false);
  const t = s.data.txs.find((x) => x.id === id) ?? s.list.find((x) => x.id === id);
  if (!t) return null;
  // A card purchase of a deleted or closed wallet is still on its statement.
  const held = s.data.wallets.find((w) => w.id === t.wallet), wallet = held ?? s.main;
  const card = s.data.cards.find((c) => c.id === t.card);
  const due = t.stmt ? s.statements.find((x) => x.id === t.stmt)?.due : card && !s.real && !t.whole ? statementDates(card, t.date).due : '';
  const a = budgetMonth(t) === s.month && wallet.main ? s.plan.allocations.find((x) => x.cat === t.cat) : undefined;
  const list = s.list.filter((r) => monthOf(r.date) === monthOf(t.date) && !r.statement).map((r) => r.id).reverse();
  const at = list.indexOf(id);
  const jump = (k: number) => (at >= 0 && list[at + k] ? () => s.open({ kind: 'details', id: list[at + k] }) : undefined);
  const later = t.series ? s.data.txs.filter((x) => x.series === t.series && (t.whole || x.date >= t.date)) : [];
  // One part of a purchase that the phone keeps an eye on locks the whole purchase.
  const locked = t.locked ?? (t.whole ? later.find((x) => x.locked)?.locked : undefined), fits = !s.own || later.every((x) => !x.locked);
  // In a part of a group: only what the owner lets this person change.
  const may = !s.mine || s.mine.rights.edits === 'all' || (s.mine.rights.edits === 'own' && t.log?.by === s.me.id);
  // Money between Personal and a group changes on both sides at once, when this login has both.
  const linked = s.own && s.can && may && !!t.link && (s.group ?? t.link.groupId) === t.link.groupId && s.places.some((p) => p.kind === 'group' && p.record.group === t.link!.groupId);
  const given = t.refund ? s.data.txs.filter((x) => x.refunded === t.id) : [], ahead = s.can && !t.advance && !t.refund ? coming(s.data.txs.find((x) => x.series === t.series && x.installment) ?? t) : [], settled = t.advance ? (s.data.early ?? []).filter((x) => x.paidBy === t.id) : [];
  const [dropping, setDropping] = useState(false), back = -ahead.reduce((a, x) => a + x.cents, 0), left = ahead.length === 1 ? tr('1 installment') : tr('{0} installments', ahead.length);
  const remove = (ids: string[], text: string, stop = false) => { s.deleteTxs(ids, text, stop); s.close(); };
  return (
    <Drawer title={tr('Transaction Details')} onClose={s.close} step={[jump(-1), jump(1)]}
      foot={!s.can || !may || t.advance || t.refund || (s.own && locked) ? undefined : asking ? <><Button look="sm q" onClick={() => setAsking(false)}>{tr('Cancel')}</Button><span className="sp" /><Button look="sm r" onClick={() => remove([t.id], tr('“{0}” was deleted', t.title))}>{tr('Only this one')}</Button><Button look="sm r" onClick={() => remove(later.map((x) => x.id), tr('{0} transactions were deleted', later.length), true)} disabled={!fits}>{tr('This and later')}</Button></>
        : <><Button look="sm r" icon="trash-2" onClick={() => (t.whole ? remove(later.map((x) => x.id), tr('“{0}” was deleted', t.title)) : later.length > 1 ? setAsking(true) : remove([t.id], tr('“{0}” was deleted', t.title)))}>{tr('Delete')}</Button><span className="sp" />{!t.transfer && !t.whole && <Button look="sm" icon="pencil" onClick={() => s.open({ kind: 'tx', edit: t })}>{tr('Edit')}</Button>}</>}>
      <div className="row"><Box big {...look(t.cat, t.transfer)} /><div className="sp"><b className="t-md">{t.title}</b><p className="mut">{t.transfer ? tr('Transfer') : t.cat}</p></div><span className="pill">{t.installment || t.whole ? tr('Installments') : t.repeats ? tr('Recurring') : tr('Normal')}</span></div>
      <div className="t-lg row g8"><Money roll c={t.cents} cur={wallet.currency} /><Arrow up={t.cents > 0} s={20} /></div>
      <div className="card" style={{ background: 'var(--surface)' }}><Facts rows={[[tr('Date'), dateLabel(t.date)], [tr('Type'), t.transfer ? tr('Transfer') : t.cents > 0 ? tr('Income') : tr('Expense')], [tr('Payment method'), card ? card.name : tr('Cash / Debit')], ...(t.every ? [[tr('Repeats'), t.every] as [string, string]] : []), ...(t.fx ? [[tr('Received in'), `${cash(t.fx.cents, t.fx.cur)} ${t.fx.cur}`], [t.fx.typed ? tr('Rate received') : tr('Rate'), t.fx.rate ? rateText(t.fx.cur, t.fx.rate) : tr('Follows the market until payday')], ...(t.fx.typed ? [[tr('Final value'), tr('Typed by hand, rates do not change it')]] : [])] as [string, string][] : []), ...(t.installment ? [[tr('Installment'), tr('{0} of {1}', t.installment[0], t.installment[1])] as [string, string]] : []), ...(t.whole ? [[tr('Installments'), `${t.whole}x`] as [string, string]] : []), ...(t.early ? [[tr('Status'), tr('Paid early, not counted again')] as [string, string]] : []), ...(t.sent ? [[tr('Sent to other wallets'), cash(t.sent)], [tr('Stayed here'), cash(Math.max(0, t.cents - t.sent))]] as [string, string][] : []), ...(due ? [[tr('Statement due'), dateLabel(due)] as [string, string]] : []), ...(s.mine ? [] : [[tr('Wallet'), held ? `${wallet.name} · ${wallet.currency}` : tr('A wallet you no longer have')] as [string, string]])]} /></div>
      {a && t.cents < 0 && <button type="button" className="card" style={{ padding: '16px 20px', display: 'flex', flexDirection: 'column', gap: 10, background: 'var(--surface)' }} onClick={() => s.open({ kind: 'allocationDetails', cat: a.cat })}><span className="row"><b className="sp">{trx('{0} allocation', a.cat)}</b><span className="v">{cash(a.planned - a.used)} {a.used > a.planned ? tr('over') : tr('left')}</span></span><Bar part={a.planned ? a.used / a.planned : 2} /><span className="xs mut v n">{trx('{0} of {1} used in {2}', cash(a.used), cash(a.planned), monthName(s.month))}</span></button>}
      {t.fx && s.can && !s.mine && !t.early && t.cents > 0 && (!locked || (t.sent && !t.link)) && <Button look="w o" icon="pencil" onClick={() => s.open({ kind: 'final', id: t.id })}>{t.fx.typed ? tr('Change the final value') : tr('Enter final value')}</Button>}
      {s.own && s.can && !s.mine && !t.installment && !t.transfer && <Repairs key={t.id} id={t.id} />}
      {ahead.length > 0 && <Button look="w o" icon="calendar" onClick={() => s.open({ kind: 'early', id: ahead[0].id })}>{tr('Pay installments early')}</Button>}
      {ahead.length > 0 && !dropping && <Button look="w o" icon="undo-2" onClick={() => setDropping(true)}>{tr('Cancel purchase')}</Button>}
      {ahead.length > 0 && dropping && <div className="bn lines a" role="alert" style={{ flex: 'none' }}><span className="am"><Icon n="info" /></span><span className="sp"><b>{tr('Cancel this purchase?')}</b><span className="mut" style={{ display: 'block' }}>{ahead[0].card ? trx('A credit of {0} goes on your next statement, for what is still to be billed ({1}). Those installments keep being charged, so the two cancel each other out.', <Money c={back} />, left) : trx('A credit of {0} is added today, for what is still to come ({1}). Those installments stay, so the two cancel each other out.', <Money c={back} />, left)}</span><span className="row g8 wrap" style={{ marginTop: 10 }}><Button look="sm r" onClick={() => { s.close(); s.cancelPurchase(ahead.map((x) => x.id), s.data.cards.find((c) => c.id === ahead[0].card && !c.gone)?.id, ahead[0].title); }}>{tr('Cancel purchase')}</Button><Button look="sm q" onClick={() => setDropping(false)}>{tr('Keep it')}</Button></span></span></div>}
      {t.refund && <><Panel title={tr('Installments refunded')} n={given.length}>{given.map((x) => <div className="li" key={x.id}><span className="tx"><b>{tr('Installment {0} of {1}', x.installment?.[0] ?? 1, x.installment?.[1] ?? 1)}</b><span className="xs mut">{dateLabel(x.date)}</span></span><Money c={x.cents} /></div>)}</Panel><p className="xs mut">{tr('These installments keep being charged on their own statements. This credit covers their total, so in the end the effect is zero.')}</p>{s.can && !s.mine && <div><Button look="sm r" onClick={() => { s.undoCancel(t.id); s.close(); }}>{tr('Undo cancellation')}</Button><p className="xs mut" style={{ marginTop: 6 }}>{tr('The credit is deleted, and the purchase is not cancelled any more.')}</p></div>}</>}
      {t.advance && <><Panel title={tr('Installments included')} n={settled.length}>{settled.map((x) => <div className="li" key={x.id}><span className="tx"><b>{tr('Installment {0} of {1}', x.installment?.[0] ?? 1, x.installment?.[1] ?? 1)}</b><span className="xs mut">{dateLabel(x.date)}</span></span><Money c={x.cents} /></div>)}</Panel>{s.can && !s.mine && <div><Button look="sm r" onClick={() => { s.undoEarly(t.id); s.close(); }}>{tr('Undo early payment')}</Button><p className="xs mut" style={{ marginTop: 6 }}>{tr('The installments go back to their statements, and this payment is deleted.')}</p></div>}</>}
      {t.refunded && <p className="mut">{tr('This purchase was cancelled. To bring it back, open its refund and undo it.')}</p>}
      {t.link && <LinkNote link={t.link} />}{linked && <Button look="w o" icon="pencil" onClick={() => s.open({ kind: 'money', link: t.link })}>{tr('Change or delete')}</Button>}{s.own && locked && !linked && !t.advance && !t.refund && !t.refunded && <p className="mut">{trx('{0} Change it on your phone.', locked)}</p>}{asking && !fits && <p className="mut">{tr('A later one is linked to other money, so only the phone can delete them all.')}</p>}
      <InGroup log={t.log} />
    </Drawer>
  );
}

export function AllocationWindow({ cat: given, from }: { cat?: string; from?: Missing }) {
  const s = useStore();
  const now = s.data.allocations[s.month] ?? {};
  const editing = !!given && given in now;
  const free = pickable().filter((c) => !(c in now));
  const [cat, setCat] = useState(given ?? free[0] ?? '');
  const [value, setValue] = useState(inputMoney(editing ? now[given!] : from ? from.cents : s.plan.outside.find((o) => o.cat === given)?.used));
  const [later, setLater] = useState(true);
  const [tried, setTried] = useState(false);
  const cents = parseMoney(value);
  const used = [...s.plan.allocations, ...s.plan.outside].find((x) => x.cat === cat)?.used ?? 0;
  const left = s.plan.unallocated + (editing ? now[given!] : 0) - (cents ?? 0);
  // Not simply every month: it can follow the expense, and then it stops with it.
  const same = from && !editing && cat === from.cat ? likeMissing(s.data, from, s.month, s.today) : undefined, follows = same && !same.plain ? same : undefined;
  const save = () => { setTried(true); if (!cents || !cat) return; if (follows && later) s.allocateLike(cat, { ...follows, perTime: follows.pattern.unit === 'w' ? Math.round(cents / (follows.months[0]?.times || 1)) : cents }); else s.setAllocation(s.month, cat, cents, later); s.close(); };
  return (
    <Modal title={editing ? tr('Edit {0}', given) : tr('New Allocation')} sub={tr('{0} {1} in {2}', cash(s.plan.unallocated), s.plan.unallocated < 0 ? tr('over the budget') : tr('still unallocated'), monthName(s.month))} onClose={s.close} onSubmit={save} foot={<><Button look="sm q" onClick={s.close}>{tr('Cancel')}</Button><Button look="sm" submit>{editing ? tr('Save') : tr('Create Allocation')}</Button></>}>
      {!editing && <CategorySelect value={cat} onChange={setCat} skip={Object.keys(now)} />}
      <Field label={tr('Amount')} error={tried && !cents ? tr('Write an amount above zero') : ''} lead={<span className="mut">{sign()}</span>}>{(p) => <input {...p} inputMode="decimal" placeholder={plain(0)} value={value} onChange={(e) => setValue(e.target.value)} autoComplete="off" />}</Field>
      <div className="row"><div className="sp"><b>{editing ? tr('Change the next months too') : follows ? trx('Repeat like “{0}”', from!.title) : tr('Repeat every month')}</b><p className="xs mut">{follows ? `${everyText(follows.pattern)}${follows.pattern.until ? ` · ${tr('until {0}', monthLabel(monthOf(follows.pattern.until)))}` : ''}. ` : ''}{tr('The amount is for the whole month.')}</p></div><Switch label={follows ? tr('Repeat like “{0}”', from!.title) : tr('Repeat every month')} on={later} onChange={setLater} /></div>
      <div className="bn m lines"><span className="acc"><Icon n="info" /></span><span>{trx('You already spent {0} on {1} this month. ', <b>{cash(used)}</b>, cat)}{left >= 0 ? <>{trx('This leaves {0} unallocated.', <b>{cash(left)}</b>)}</> : <>{trx('This goes {0} over the budget.', <b>{cash(left)}</b>)}</>}</span></div>
    </Modal>
  );
}
export function AllocationDetails({ cat }: { cat: string }) {
  const s = useStore();
  const tag = useTagOf()(cat);
  const [asking, setAsking] = useState(false);
  const order = s.plan.allocations.map((a) => a.cat);
  const at = order.indexOf(cat);
  const a = s.plan.allocations[at];
  if (!a) return null;
  const goesOn = Object.entries(s.seen.allocations).some(([m, x]) => m > s.month && cat in x);
  const remove = (later: boolean) => { s.setAllocation(s.month, cat, null, later); s.close(); };
  const txs = [...s.seen.txs, ...(s.seen.closed ?? [])].filter((t) => t.cat === cat && t.cents < 0 && !t.transfer && t.wallet === s.main.id);
  const spent = (m: string) => txs.filter((t) => budgetMonth(t) === m).reduce((x, t) => x - t.cents, 0);
  const history = Array.from({ length: 6 }, (_, k) => addMonths(s.month, k - 5)).map((m) => ({ m, used: spent(m), planned: s.seen.allocations[m]?.[cat] ?? 0 }));
  const top = Math.max(...history.map((h) => h.used), 1);
  const jump = (k: number) => (order[at + k] ? () => s.open({ kind: 'allocationDetails', cat: order[at + k] }) : undefined);
  const mine = txs.filter((t) => budgetMonth(t) === s.month).sort((x, y) => y.date.localeCompare(x.date));
  const part = a.planned ? a.used / a.planned : 2;
  const about = s.seen.about?.[s.month]?.[cat], { people, all } = usePeople(), parts = all ? divided(s.data, people, s.month, cat) : [];
  return (
    <Drawer title={tr('{0} Budget', cat)} onClose={s.close} step={[jump(-1), jump(1)]} foot={!s.can ? undefined : s.all ? <><span className="sp" /><Button look="sm" onClick={() => s.open({ kind: 'split', cat })}>{tr('Change total or split')}</Button></> : asking ? <><Button look="sm q" onClick={() => setAsking(false)}>{tr('Cancel')}</Button><span className="sp" /><Button look="sm r" onClick={() => remove(false)}>{tr('Only this month')}</Button><Button look="sm r" onClick={() => remove(true)}>{tr('This and later')}</Button></> : <><Button look="sm r" icon="trash-2" onClick={() => (goesOn ? setAsking(true) : remove(false))}>{tr('Delete')}</Button><span className="sp" /><Button look="sm" onClick={() => s.open({ kind: 'allocation', cat })}>{tr('Edit Allocation')}</Button></>}>
      <div className="row"><Box big {...look(cat)} /><div className="sp"><b className="t-md">{cat}</b>{s.data.tags.length > 0 && <div className="row mut" style={{ gap: 6 }}><span className="dot" style={{ background: tag.color }} />{tag.name}</div>}{about?.every && <div className="row mut" style={{ gap: 6 }}><Icon n="reload" s={14} />{about.every}</div>}</div>{part >= 0.75 && <span className={`pill ${part > 1 ? 'r' : 'a'}`}>{part > 1 ? tr('Over') : tr('Near')}</span>}</div>
      <div><div className="mut xs">{a.used > a.planned ? tr('Over by') : tr('Remaining')}</div><div className="t-lg"><Money c={a.planned - a.used} /></div></div>
      <div><Bar part={part} /><div className="row xs mut" style={{ marginTop: 6 }}><span className="v n">{trx('Used {0}', cash(a.used))}</span><span className="sp" /><span className="v n">{trx('Allocated {0}', cash(a.planned))}</span></div></div>
      {s.all && <Shares cat={cat} />}
      {parts.length > 0 && <div style={{ flex: 'none' }}><Panel title={tr('Divided between people')}>{parts.map((x) => <div className="li" key={x.person?.id ?? 'rest'}>{x.person ? <Face p={x.person} s={40} /> : <Box n="users" off />}<span className="tx"><b>{x.person?.first ?? tr('Everyone else')}</b><span className="xs mut v n">{cash(x.used)} / {cash(x.limit)}</span></span><Money c={x.limit - x.used} /><Arrow up={x.limit >= x.used} /></div>)}</Panel></div>}
      <div style={{ flex: 'none' }}><Panel title={tr('Transactions')} n={mine.length}>{mine.length ? mine.map((t) => <TxRow key={t.id} t={t} full />) : <p className="mut pad">{tr('Nothing spent yet.')}</p>}</Panel></div>
      <div style={{ flex: 'none' }}><Panel title={tr('Last months')}><div className="pad" style={{ display: 'flex', gap: 12 }}>{history.map((h) => <div key={h.m} style={{ flex: 1, textAlign: 'center' }} title={`${cash(h.used)}`}><div style={{ height: 72, display: 'flex', alignItems: 'flex-end' }}><div style={{ width: '100%', height: `${Math.max((h.used / top) * 100, 2)}%`, borderRadius: '4px 4px 0 0', background: h.used > h.planned ? 'var(--red)' : 'var(--mag)' }} /></div><span className="xs mut">{monthShort(h.m)}</span></div>)}</div></Panel></div>
      <InGroup log={about?.log} />
    </Drawer>
  );
}

export function CardWindow({ id }: { id?: string }) {
  const s = useStore(), old = s.data.cards.find((c) => c.id === id), [asking, setAsking] = useState(false);
  const [name, setName] = useState(old?.name ?? '');
  const [last4, setLast4] = useState(old?.last4 ?? '');
  const [brand, setBrand] = useState(old ? old.brand || 'Other' : 'Visa');
  const [limit, setLimit] = useState(inputMoney(old?.limit));
  const [closes, setCloses] = useState(String(old?.closes ?? 4));
  const [due, setDue] = useState(String(old?.due ?? 13));
  const [color, setColor] = useState(old?.color ?? 'purple');
  const [main, setMain] = useState(!!old?.main);
  // Asked, never guessed: a card in the wrong wallet sends every purchase there.
  const accounts = canHaveCards(s.data), one = accounts.length === 1, now = old && ownerOf(s.data, old.accounts), [account, setAccount] = useState(now && accounts.some((w) => w.id === now) ? now : one ? s.main.id : '');
  const [tried, setTried] = useState(false);
  const bad = { name: name.trim() ? '' : tr('Write a name'), last4: /^\d{4}$/.test(last4) ? '' : tr('Write the 4 digits'), account: account ? '' : tr('Choose the wallet') };
  const save = () => { setTried(true); if (bad.name || bad.last4 || bad.account) return; const card = { id: old?.id ?? crypto.randomUUID(), name: name.trim(), last4, brand, color, closes: Number(closes), due: Number(due), limit: parseMoney(limit) ?? 0, main }; if (old) s.editCard({ ...card, accounts: old.accounts }, account); else s.addCard({ ...card, ...(account === s.main.id ? {} : { accounts: `000000=${account}` }) }); s.close(); };
  const newDays = old && (Number(closes) !== old.closes || Number(due) !== old.due);
  const days: [string, string][] = Array.from({ length: 31 }, (_, k) => [String(k + 1), String(k + 1)]);
  return (
    <Modal title={old ? tr('Edit Credit Card') : tr('Add Credit Card')} onClose={s.close} onSubmit={save} foot={<>{old && <><Button look="sm r" icon="trash-2" onClick={() => setAsking(true)}>{tr('Delete')}</Button><span className="sp" /></>}<Button look="sm q" onClick={s.close}>{tr('Cancel')}</Button><Button look="sm" submit>{tr('Save')}</Button></>}>
      <CardFace name={name || tr('Main card')} last4={last4 || '0000'} brand={brand} color={color} main={main} />
      <div className="row" style={{ alignItems: 'flex-start' }}><Field label={tr('Card Name')} error={tried ? bad.name : ''}>{(p) => <input {...p} maxLength={30} value={name} onChange={(e) => setName(e.target.value)} autoComplete="off" />}</Field><Field label={tr('Last 4 Digits')} error={tried ? bad.last4 : ''}>{(p) => <input {...p} inputMode="numeric" maxLength={4} value={last4} onChange={(e) => setLast4(e.target.value.replace(/\D/g, ''))} autoComplete="off" />}</Field></div>
      <div><Select label={tr('Wallet')} value={account} onChange={setAccount} error={tried ? bad.account : ''} options={[...(one ? [] : [['', tr('Choose the wallet')] as [string, string]]), ...accounts.map((w) => [w.id, w.name] as [string, string])]} /><p className="xs mut" style={{ marginTop: 6 }}>{one ? s.data.wallets.length > 1 ? tr('Cards are in {0}, and this is your only wallet in {1}.', s.main.currency, s.main.currency) : tr('It’s your only wallet.') : old && account !== now ? tr('From the statement due {0}. Earlier ones stay {1}.', dateLabel(firstOpen(s.data, { ...old, closes: Number(closes), due: Number(due) }, s.today).due), old.accounts ? tr('where they are') : tr('in {0}', s.main.name)) : tr('Its purchases and its statements go to this wallet.')}</p></div>
      <div className="row"><Select label={tr('Card Brand')} value={brand} onChange={setBrand} options={[...['Visa', 'Mastercard', 'Amex', 'Elo', 'Hipercard'].map((b) => [b, b] as [string, string]), ['Other', tr('Other')]]} /><Field label={tr('Credit Limit (optional)')} lead={<span className="mut">{sign()}</span>}>{(p) => <input {...p} inputMode="decimal" value={limit} onChange={(e) => setLimit(e.target.value)} autoComplete="off" />}</Field></div>
      <div className="row"><Select label={tr('Closing Day')} value={closes} onChange={setCloses} options={days} /><Select label={tr('Due Day')} value={due} onChange={setDue} options={days} /></div>{newDays && <p className="xs mut" style={{ marginTop: -8 }}>{tr('The new days count for statements that have not closed yet.')}</p>}
      <div className="fld"><span>{tr('Card Color')}</span><div className="row g8">{Object.keys(COLORS).map((c) => <button key={c} type="button" aria-label={c} aria-pressed={c === color} onClick={() => setColor(c)} style={{ width: 32, height: 32, borderRadius: '50%', background: `linear-gradient(135deg,${COLORS[c]})`, boxShadow: c === color ? '0 0 0 2px var(--sheet),0 0 0 4px var(--g700)' : undefined }} />)}</div></div>
      <div className="row"><div className="sp"><b>{tr('Default Card')}</b><p className="xs mut">{tr('Pre-select this card when adding transactions')}</p></div><Switch label={tr('Default Card')} on={main} onChange={setMain} /></div>
      {old && asking && <div className="bn lines a" role="alert" ref={(e) => e?.scrollIntoView({ block: 'end' })} style={{ flex: 'none' }}><span className="am"><Icon n="info" /></span><span className="sp"><b>{trx('Delete {0}?', old.name)}</b><span className="mut" style={{ display: 'block' }}>{tr('Its purchases and statements stay.')}</span><span className="row g8" style={{ marginTop: 10 }}><Button look="sm r" onClick={() => { s.close(); s.deleteCard(old.id, old.name); }}>{tr('Delete card')}</Button><Button look="sm q" onClick={() => setAsking(false)}>{tr('Cancel')}</Button></span></span></div>}
    </Modal>
  );
}

/** Installments of a purchase that are not on a closed statement yet. None when the phone cancelled the purchase. */
export function useComing() {
  const s = useStore();
  return (t: Tx): Tx[] => {
    const all = t.series ? s.data.txs.filter((x) => x.series === t.series && x.installment) : [];
    if (s.mine || t.cents >= 0 || all.some((x) => x.refunded || x.transfer || (!x.card && x.wallet !== s.main.id))) return [];
    return all.filter((x) => { const st = x.card ? s.statements.find((y) => y.txs.some((z) => z.id === x.id)) : undefined; return st ? st.status === 'Open' : x.date > s.today; }).sort((a, b) => b.installment![0] - a.installment![0]);
  };
}
export function EarlyWindow({ id }: { id: string }) {
  const s = useStore(), coming = useComing(), t = s.data.txs.find((x) => x.id === id), list = t ? coming(t) : [], card = s.data.cards.find((c) => c.id === t?.card && !c.gone);
  const [on, setOn] = useState<string[]>([]), [date, setDate] = useState(s.today), [to, setTo] = useState(card ? 'card' : 'out'), [tried, setTried] = useState(false);
  if (!t) return null;
  const chosen = list.filter((x) => on.includes(x.id)), total = -chosen.reduce((a, x) => a + x.cents, 0), ok = /^\d{4}-\d{2}-\d{2}$/.test(date), flip = (x: string) => setOn(on.includes(x) ? on.filter((y) => y !== x) : [...on, x]);
  const save = () => { setTried(true); if (!chosen.length || !ok) return; s.payEarly(chosen.map((x) => x.id), date, to === 'card' ? card?.id : undefined, t.title); s.close(); };
  return (
    <Modal title={tr('Pay installments early')} sub={tr('Each one you select stops counting in its own month.')} onClose={s.close} onSubmit={save} foot={<><span className="sp"><span className="xs mut" style={{ display: 'block' }}>{chosen.length === 1 ? tr('1 installment selected') : tr('{0} installments selected', chosen.length)}</span><b><Money c={total} /></b></span><Button look="sm q" onClick={s.close}>{tr('Cancel')}</Button><Button look="sm" submit disabled={!chosen.length}>{tr('Confirm')}</Button></>}>
      <Panel title={tr('Future installments')} n={list.length} end={<button type="button" className="lk" onClick={() => setOn(chosen.length === list.length ? [] : list.map((x) => x.id))}>{chosen.length === list.length ? tr('Clear') : tr('Select all')}</button>}><div style={{ maxHeight: 260, overflowY: 'auto' }}>{list.map((x) => <button key={x.id} type="button" role="checkbox" aria-checked={on.includes(x.id)} className="li" onClick={() => flip(x.id)}><span className={`ck ${on.includes(x.id) ? 'on' : ''}`}>{on.includes(x.id) && <Icon n="check" s={13} w={3} />}</span><span className="tx"><b>{tr('Installment {0} of {1}', x.installment![0], x.installment![1])}</b><span className="xs mut">{dateLabel(x.date)}</span></span><Money c={x.cents} /></button>)}</div></Panel>
      <div className="row" style={{ alignItems: 'flex-start' }}><Field label={tr('Payment date')} error={tried && !ok ? tr('Choose a date') : ''}>{(p) => <input {...p} type="date" value={date} onChange={(e) => setDate(e.target.value)} />}</Field>{card && <Select label={tr('Charge to')} value={to} onChange={setTo} options={[['card', tr('Card’s open statement')], ['out', tr('Outside the card')]]} />}</div>
      <p className="xs mut">{to === 'card' && card ? tr('It goes on the open statement of {0}.', card.name) : tr('It is a separate debit, outside the card.')}</p>
    </Modal>
  );
}

export function PayWindow({ id }: { id: string }) {
  const s = useStore();
  const st = s.statements.find((x) => x.id === id);
  const [date, setDate] = useState(st && st.due > s.today ? st.due : s.today);
  if (!st) return null;
  const save = () => { if (!date) return; s.pay(id, date, st.charged); s.close(); };
  return (
    <Modal title={tr('Pay statement')} sub={s.real ? tr('The amount leaves your balance on the due date.') : tr('The amount leaves your balance on the date you choose.')} onClose={s.close} onSubmit={save} foot={<><Button look="sm q" onClick={s.close}>{tr('Cancel')}</Button><Button look="sm" submit disabled={!date}>{tr('Save')}</Button></>}>
      <div className="card" style={{ background: 'var(--surface)' }}><Facts rows={[[tr('Card'), `${st.card.name} ****${st.card.last4}`], ...(canHaveCards(s.data).length > 1 ? [[tr('Paid from'), cardWallet(s.data, st.card, monthOf(st.closing))] as [string, string]] : []), [tr('Due date'), dateLabel(st.due)], [tr('Total'), <Money c={st.charged} />]]} /></div>
      <div className="row" style={{ alignItems: 'stretch' }}><Option title={tr('Pay today')} sub={tr('Recorded with today’s date')} on={date === s.today} onClick={() => setDate(s.today)} />{st.due > s.today && <Option title={tr('Schedule')} sub={tr('Recorded on a future date')} on={date > s.today} onClick={() => setDate(st.due)} />}</div>
      <Field label={tr('Payment date')}>{(p) => <input {...p} type="date" value={date} onChange={(e) => setDate(e.target.value)} />}</Field>
      <p className="xs mut">{tr('This only records the payment in Nituva. No money is moved.')}</p>
    </Modal>
  );
}

export function TransferWindow() {
  const s = useStore();
  const all = s.data.wallets;
  const [[a1, b1], setSides] = useState([s.main.id, all.find((w) => !w.main)?.id ?? '']);
  const [sent, setSent] = useState('');
  const [got, setGot] = useState('');
  const [date, setDate] = useState(s.today);
  const [tried, setTried] = useState(false);
  const from = all.find((w) => w.id === a1), to = all.find((w) => w.id === b1);
  if (!from || !to) return null;
  // Choosing the wallet of the other side swaps them.
  const pick = (k: 0 | 1, id: string) => setSides(k === 0 ? [id, id === b1 ? a1 : b1] : [id === a1 ? b1 : a1, id]);
  const a = parseMoney(sent, decimalsOf(from.currency)), b = from.currency === to.currency ? a : parseMoney(got, decimalsOf(to.currency));
  // The rate reads best as the main currency for one of the other.
  const back = to.currency === s.main.currency, [one, many] = back ? [from, to] : [to, from], rate = a && b ? (back ? b : a) / 10 ** decimalsOf(many.currency) / ((back ? a : b) / 10 ** decimalsOf(one.currency)) : 0;
  const save = () => { setTried(true); if (!a || !b || !date) return; s.transfer(from.id, to.id, a, b, date); s.close(); };
  const side = (label: string, w: typeof from, l: string, v: string, set: (t: string) => void, bad: boolean, hide = false) => <div className="card" style={{ flex: '1 1 200px', padding: 16, background: 'var(--surface)', display: 'flex', flexDirection: 'column', gap: 12 }}><Select label={label} value={w.id} onChange={(id) => pick(label === tr('From') ? 0 : 1, id)} options={all.map((x) => [x.id, `${x.name} (${x.currency})`])} />{!hide && <Field label={l} error={bad ? tr('Write an amount') : ''} lead={<span className="mut">{sign(w.currency)}</span>}>{(p) => <input {...p} inputMode="decimal" placeholder={plain(0, w.currency)} value={v} onChange={(e) => set(e.target.value)} autoComplete="off" />}</Field>}</div>;
  return (
    <Modal title={tr('New transfer')} sub={tr('Between two of your wallets')} width={640} onClose={s.close} onSubmit={save} foot={<><Button look="sm q" onClick={s.close}>{tr('Cancel')}</Button><Button look="sm" submit>{tr('Transfer#do')}</Button></>}>
      <div className="row wrap" style={{ alignItems: 'stretch' }}>{side(tr('From'), from, tr('You send'), sent, setSent, tried && !a)}<div style={{ alignSelf: 'center' }}><IconButton label={tr('Swap wallets')} n="arrow-right-left" on onClick={() => setSides([b1, a1])} /></div>{side(tr('To'), to, tr('You receive'), got, setGot, tried && !b, from.currency === to.currency)}</div>
      <Field label={tr('Date')}>{(p) => <input {...p} type="date" value={date} onChange={(e) => setDate(e.target.value)} />}</Field>
      {from.currency !== to.currency && <div className="card" style={{ background: 'var(--surface)' }}><Facts rows={[[tr('Rate used'), rate ? rateText(one.currency, rate, many.currency) : tr('Type both amounts')]]} /></div>}
    </Modal>
  );
}

/** A new wallet, or the name and opening amount of one. The main balance only has a name. */
export function WalletWindow({ id }: { id?: string }) {
  const s = useStore(), old = s.data.wallets.find((w) => w.id === id), top = !!old?.main;
  const [name, setName] = useState(old && !(top && old.name === tr('Main')) ? old.name : '');
  const [currency, setCurrency] = useState(old?.currency ?? s.main.currency);
  const [value, setValue] = useState(old?.opening ? plain(old.opening, old.currency) : '');
  const [side, setSide] = useState<'have' | 'owe'>(old && old.opening < 0 ? 'owe' : 'have');
  const [date, setDate] = useState(s.today);
  const [tried, setTried] = useState(false);
  const empty = !value.trim() || /^[0.,\s]+$/.test(value), cents = empty ? 0 : parseMoney(value, decimalsOf(currency)), opening = cents == null ? null : side === 'owe' ? -cents : cents;
  const same = s.data.wallets.some((w) => w.id !== id && w.name.toLowerCase() === name.trim().toLowerCase());
  const bad = { name: !name.trim() && !top ? tr('Write a name') : same ? tr('Another wallet has this name') : '', value: opening == null ? tr('Write an amount, or leave it empty for zero') : '' };
  const save = () => {
    setTried(true);
    if (bad.name || (!top && (bad.value || !date))) return;
    if (top) s.nameMain(name.trim()); else if (old) s.editWallet(old.id, { name: name.trim(), opening: opening! }); else s.addWallet({ name: name.trim(), currency, opening: opening!, date });
    s.close();
  };
  return (
    <Modal title={old ? tr('Edit wallet') : tr('New wallet')} sub={old ? undefined : tr('One for each bank works well. “All wallets” adds them up.')} onClose={s.close} onSubmit={save} foot={<><Button look="sm q" onClick={s.close}>{tr('Cancel')}</Button><Button look="sm" submit>{tr('Save')}</Button></>}>
      <Field label={tr('Wallet name')} error={tried ? bad.name : ''}>{(p) => <input {...p} maxLength={40} placeholder="Nubank" value={name} onChange={(e) => setName(e.target.value)} autoComplete="off" />}</Field>
      {top ? <p className="mut">{tr('This is your main wallet. Give it the name of a bank, or leave it empty to call it Main.')}</p> : <>
        {!old && <Select label={tr('Currency')} value={currency} onChange={setCurrency} options={[s.main.currency, ...CURRENCIES.filter((c) => c !== s.main.currency)].map((c) => [c, `${currencyName(c)} (${c})`])} />}
        <div className="row" style={{ alignItems: 'flex-start' }}><Field label={tr('Opening balance')} error={tried ? bad.value : ''} lead={<span className="mut">{sign(currency)}</span>}>{(p) => <input {...p} inputMode="decimal" placeholder={plain(0, currency)} value={value} onChange={(e) => setValue(e.target.value)} autoComplete="off" />}</Field>{!old && <Field label={tr('On this day')} error={tried && !date ? tr('Choose a date') : ''}>{(p) => <input {...p} type="date" value={date} onChange={(e) => setDate(e.target.value)} />}</Field>}</div>
        <Seg label={tr('Above or below zero')} value={side} onChange={setSide} options={[['have', tr('I have this')], ['owe', tr('I am below zero')]]} />
        <p className="xs mut">{trx('What was in it before the first transaction you add here. Do not add money that {0} already counts.', s.main.name)}</p></>}
    </Modal>
  );
}

/** Which wallets "All wallets" adds up. Nothing about the wallets themselves changes. */
export function ChooseWindow() {
  const s = useStore(), [out, setOut] = useState<ReadonlySet<string>>(s.skipped), left = s.data.wallets.length - out.size;
  const turn = (id: string) => setOut((o) => { const n = new Set(o); if (!n.delete(id)) n.add(id); return n; });
  const save = () => { if (!left) return; s.setView('all'); if ([...out].join() !== [...s.skipped].join()) s.setSkip([...out]); s.close(); };
  return <Modal title={tr('Wallets in this view')} sub={tr('Only for you. Budgets and wallets stay as they are.')} onClose={s.close} onSubmit={save} width={440} foot={<><Button look="sm q" onClick={s.close}>{tr('Cancel')}</Button><Button look="sm o" disabled={!left} onClick={() => s.open({ kind: 'view', accounts: s.data.wallets.filter((w) => !out.has(w.id)).map(account) })}>{tr('Save as a new view')}</Button><Button look="sm" submit disabled={!left}>{trx('Show {0}', left === s.data.wallets.length ? tr('all') : left || tr('none'))}</Button></>}>
    <div>{s.data.wallets.map((w) => <label key={w.id} className="li" style={{ cursor: 'pointer', paddingLeft: 0, paddingRight: 0 }}><Box n={currencyIcon(w.currency)} /><span className="tx"><b>{w.name}</b><span className="xs mut">{currencyName(w.currency)}</span></span><Switch label={w.name} on={!out.has(w.id)} onChange={() => turn(w.id)} /></label>)}</div>
    {!left && <p className="err" role="alert">{tr('Leave at least one wallet on.')}</p>}
    <p className="xs mut">{trx('A new wallet counts from the start. {0}', s.skipShared ? tr('Your phones will follow this choice too, after their next update.') : tr('In a family group this choice stays on this computer.'))}</p>
  </Modal>;
}

/** The main wallet does not match the bank: the difference goes into its start. */
export function AdjustWindow() {
  const s = useStore(), main = s.main, now = ledger(s.data, main.id, s.today).filter((t) => t.date <= s.today).at(-1)?.after ?? main.opening;
  const [value, setValue] = useState(''), [side, setSide] = useState<'have' | 'owe'>('have'), [tried, setTried] = useState(false);
  const cents = /^[0.,\s]+$/.test(value) ? 0 : parseMoney(value, decimalsOf(main.currency)), real = cents == null ? null : side === 'owe' ? -cents : cents, by = real == null ? 0 : real - now;
  const save = () => { setTried(true); if (real == null) return; s.adjustBalance(by); s.close(); };
  return (
    <Modal width={440} title={tr('Adjust balance')} sub={tr('For when {0} does not match your bank.', main.name)} onClose={s.close} onSubmit={save} foot={<><Button look="sm q" onClick={s.close}>{tr('Cancel')}</Button><Button look="sm" submit>{tr('Adjust')}</Button></>}>
      <div><div className="mut xs">{tr('Balance in Nituva today')}</div><div className="t-lg"><Money c={now} cur={main.currency} sign /></div></div>
      <Field label={tr('Your real balance')} error={tried && real == null ? tr('Write an amount') : ''} lead={<span className="mut">{sign(main.currency)}</span>}>{(p) => <input {...p} inputMode="decimal" placeholder={plain(0, main.currency)} value={value} onChange={(e) => setValue(e.target.value)} autoComplete="off" />}</Field>
      <Seg label={tr('Above or below zero')} value={side} onChange={setSide} options={[['have', tr('I have this')], ['owe', tr('I am below zero')]]} />
      <p className="xs mut" role="status">{by ? trx('Every day moves by {0}. Your transactions stay as they are.', <b className="v n">{by < 0 ? '−' : '+'}{cash(by, main.currency)}</b>) : tr('Your transactions stay as they are.')}</p>
    </Modal>
  );
}

/** What the bank really paid for money in another currency. */
export function FinalWindow({ id }: { id: string }) {
  const s = useStore(), t = s.data.txs.find((x) => x.id === id), paid = (t?.sent && s.ask((g) => stayed(g, id))) || t?.fx?.cents || 0, part = !!t?.fx && paid < t.fx.cents, now = (t?.cents ?? 0) - (part ? t!.sent! : 0);
  const [value, setValue] = useState(t?.fx?.typed ? inputMoney(now) : ''), [tried, setTried] = useState(false), cents = parseMoney(value);
  if (!t?.fx) return null;
  const rate = cents ? (cents / 10 ** decimalsOf(s.main.currency)) / (paid / 10 ** decimalsOf(t.fx.cur)) : 0;
  const save = () => { setTried(true); if (!cents) return; s.setFinal(t, cents); s.close(); };
  return (
    <Modal width={440} title={tr('Final value')} sub={tr('How much do you get for {0}? The exchange rate will not change this value.', cash(paid, t.fx.cur))} onClose={s.close} onSubmit={save} foot={<>{t.fx.typed && <><Button look="sm q" icon="refresh-cw" onClick={() => { s.setFinal(t); s.close(); }}>{tr('Use the exchange rate')}</Button><span className="sp" /></>}<Button look="sm q" onClick={s.close}>{tr('Cancel')}</Button><Button look="sm" submit>{tr('Save')}</Button></>}>
      <Field label={tr('Final value')} error={tried && !cents ? tr('Write an amount above zero') : ''} lead={<span className="mut">{sign()}</span>}>{(p) => <input {...p} inputMode="decimal" placeholder={plain(now)} value={value} onChange={(e) => setValue(e.target.value)} autoComplete="off" />}</Field>
      <p className="xs mut" role="status">{rate ? tr('That is {0}, with every fee in it.', rateText(t.fx.cur, rate)) : tr('Only this one changes.')}</p>
      {part && <p className="xs mut">{trx('This is for the part that stayed in {0}. What went to your other wallets follows the same rate.', s.main.name)}</p>}
    </Modal>
  );
}
