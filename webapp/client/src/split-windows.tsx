// The windows for a total over all wallets and the part of each one (split.ts has the sums).
import { tr, trx } from './i18n';
import { useMemo, useRef, useState } from 'react';
import { partsOf } from './all';
import { addMonths, monthName, monthOf, parseMoney, type Data, type Month, type View } from './model';
import { CategorySelect, look } from './parts';
import { go } from './router';
import { CATEGORIES } from './sample';
import { MAIN, makeRoom, mostOf, open, setTotal, slide, slotsOf, stepOf, sumOf, typePart, type PlanEdit, type PlanSet, type Slot, type Split } from './split';
import { accounts, fill, follows, NONE, percentOf, percents, read, setPercent, text as asText, type Preset } from './presets';
import { useStore } from './store';
import { Bar, Box, Button, cash, decimalsOf, Empty, Field, Icon, Modal, Money, Panel, plain, Seg, Select, sign, Switch } from './ui';
import { planOfView } from './views';
import { AHEAD, planKey, type Later } from './write';

const money = (c: number, cur?: string) => (c ? plain(c, cur) : '');
const Dot = ({ color }: { color: string }) => <span className="dot" style={{ background: color }} />;
function useSlots(m: Month, cat: string) { const { data, view } = useStore(); return useMemo(() => slotsOf(data, m, cat, sign, view), [data, m, cat, view]); }
const useFree = (taken: string[]) => Object.keys(CATEGORIES).filter((c) => !taken.includes(c) && c !== tr('Salary') && c !== tr('Credit Card'));
/** `own`: a repeat that was made on a phone and that this page can only keep. */
const Repeat = ({ m, on, set, own }: { m: Month; on: Later; set: (v: Later) => void; own?: string }) => <Select label={tr('Repeat')} value={on === 'keep' ? 'keep' : on ? 'on' : 'once'} onChange={(v) => set(v === 'keep' || v === 'on' ? v === 'keep' ? 'keep' : true : false)} options={[...(own ? [['keep', own] as [string, string]] : []), ['on', tr('Every month')], ['once', tr('Only {0}', monthName(m))]]} />;
const ownRepeat = (d: Data, m: Month, cat: string, key?: string, view?: View | null) => d.purses?.filter((p) => (key ? planKey(p) === key : !p.view || p.view === view?.id)).flatMap((p) => p.plans).find((x) => x.month === m && x.cat === cat && x.every && x.every !== tr('Every month'))?.every ?? [!key || key === MAIN ? d.about?.[m]?.[cat]?.every : undefined].find((x) => x && x !== tr('Every month'));
/** Any plan that has an amount here and also in the next month goes on. */
const goesOn = (data: Data, m: Month, cat: string, key?: string, view?: View | null) => { const n = slotsOf(data, addMonths(m, 1), cat, sign, view); return key ? n.slots.some((x) => x.key === key && x.cents > 0) : n.typed > 0 || n.slots.some((x) => x.cents > 0); };

/** The total for all wallets, and its parts. `cat` "" is the limit of the month, and none is a new allocation. */
export function SplitWindow({ cat: given, month }: { cat?: string; month?: Month }) {
  const s = useStore(), free = useFree(Object.keys(s.seen.allocations[month ?? s.month] ?? {})), [cat, setCat] = useState(given ?? free[0] ?? '');
  return <SplitForm key={cat} cat={cat} m={month ?? s.month} pick={given == null ? <CategorySelect value={cat} onChange={setCat} skip={Object.keys(CATEGORIES).filter((c) => !free.includes(c))} /> : null} />;
}
const WAYS: [Preset['kind'], string][] = [['none', tr('Don’t split')], ['one', tr('All in one wallet')], ['equal', tr('Equal parts')], ['percent', tr('By percentage')]];
const wayName = (p: Preset) => WAYS.find(([k]) => k === p.kind)![1];

/** Amounts set earlier that are split as `old` says, from this month on, with the parts that `to` gives them. */
function followers(data: Data, now: Month, skip: string, old: Preset, to: Preset): PlanSet[] {
  const total = data.purses?.find((p) => p.total), cats = ['', ...new Set(total?.plans.map((x) => x.cat))];
  return cats.flatMap((cat) => {
    if (cat === skip) return [];
    const at = (m: Month) => slotsOf(data, m, cat, sign), { slots, fixed, typed } = at(now), like = (x: ReturnType<typeof at>) => x.typed > 0 && follows(old, x.slots, x.slots.map((y) => y.cents), x.typed - x.fixed);
    if (!typed || !like({ slots, fixed, typed })) return [];
    // Another total or another split later on: that one is left alone, and so this amount is too.
    const next = at(addMonths(now, 1)), later = next.typed > 0;
    if (later) for (let k = 1; k <= AHEAD; k++) { const x = at(addMonths(now, k)); if (x.typed !== typed || !like(x)) return []; }
    const parts = fill(to, slots, typed - fixed), edits = slots.flatMap((x, i) => (parts[i] === x.cents ? [] : [{ key: x.key, cents: parts[i] }]));
    return edits.length ? [{ m: now, cat, edits, later }] : [];
  });
}

function SplitForm({ cat, m, pick }: { cat: string; m: Month; pick: React.ReactNode }) {
  const s = useStore(), { slots, fixed, typed } = useSlots(m, cat), [first] = useState(() => open(typed, slots, fixed));
  // The ready-made split is about all wallets. In a view it only fills in the parts on the screen. A view in a group has no total:
  // the view is this person's, and the budgets are everyone's.
  const view = s.view, alone = !!view && !s.skipShared, whole = view ? planOfView(view.id) : 'all';
  const known = slots.flatMap(accounts), saved = view ? NONE : read(s.preset, known), savedText = asText(saved), parted = slots.some((x) => x.cents), had = typed > 0 || parted, mine = ownRepeat(s.data, m, cat, undefined, view);
  const [now, setNow] = useState<Split>(first), [text, setText] = useState<{ i: number; v: string } | null>(null), [over, setOver] = useState<{ i: number; cents: number } | null>(null);
  // How it is split. Null: somebody moved the parts.
  const [way, setWay] = useState<Preset | null>(() => (!had ? saved : !parted ? NONE : [saved, { kind: 'equal' } as Preset].find((p) => p.kind !== 'none' && follows(p, slots, first.parts, (first.total ?? 0) - fixed)) ?? null));
  const [every, setEvery] = useState<boolean | null>(null), always = every ?? (!!way && asText(way) === savedText);
  const [split, setSplit] = useState(parted || alone), [later, setLater] = useState<Later>(() => (mine ? 'keep' : !had || goesOn(s.data, m, cat, undefined, view))), [tried, setTried] = useState(false), [asking, setAsking] = useState<{ sets: PlanSet[]; more: PlanSet[]; preset: string } | null>(null), told = useRef(0);
  const sum = sumOf(now, slots, fixed), T = now.total, rest = Math.max(0, (T ?? sum) - sum), unit = 10 ** decimalsOf(s.main.currency), none = !T && !sum, percent = way?.kind === 'percent' ? way : null;

  const choose = (p: Preset, total = T ?? (sum || null)) => { setWay(p); setOver(null); setText(null); setNow({ total, parts: fill(p, slots, Math.max(0, (total ?? 0) - fixed)) }); };
  const start = (kind: Preset['kind']) => { setEvery(null); choose(kind === 'one' ? (saved.kind === 'one' ? saved : { kind, id: MAIN }) : kind === 'percent' ? (saved.kind === 'percent' ? saved : { kind, of: percents(slots, now.parts, T ?? sum) }) : { kind }); };
  const byHand = () => { setWay(null); setEvery(null); };
  const toPercent = (x: Slot, n: number) => { choose({ kind: 'percent', of: setPercent(percent!.of, x, n) }); };

  /** What is being typed becomes an amount when the person leaves the field. -1 is the total. */
  const settle = (): { next: Split; cut: boolean; way: Preset | null } => {
    if (!text) return { next: now, cut: false, way };
    setText(null);
    if (text.i < 0) {
      const cents = parseMoney(text.v), next = way ? { total: cents ? Math.max(cents, Math.round(fixed)) : null, parts: fill(way, slots, Math.max(0, (cents ?? 0) - fixed)) } : setTotal(now, slots, fixed, cents);
      setNow(next); setOver(null); return { next, cut: false, way };
    }
    const x = slots[text.i];
    if (percent) { const p: Preset = { kind: 'percent', of: setPercent(percent.of, x, Number(text.v.replace(/[^\d]/g, '')) || 0) }, next = { total: T, parts: fill(p, slots, Math.max(0, (T ?? 0) - fixed)) }; if (asText(p) !== asText(percent)) { setWay(p); setNow(next); } return { next, cut: false, way: p }; }
    const cents = parseMoney(text.v, decimalsOf(x.currency)) ?? 0;
    if (cents === now.parts[text.i]) return { next: now, cut: false, way };
    const q = typePart(now, slots, fixed, text.i, cents);
    byHand(); setNow(q.split); setOver(q.over == null ? null : { i: text.i, cents: q.over });
    if (q.over != null) told.current = Date.now();
    return { next: q.split, cut: q.over != null, way: null };
  };
  const save = () => {
    const { next, cut, way: how } = settle();
    setTried(true);
    // An amount that was just cut is shown first, and saved only on the next press.
    if (cut || Date.now() - told.current < 600) return;
    if (!had && !next.total && !sumOf(next, slots, fixed)) return;
    const edits: PlanEdit[] = slots.flatMap((x, i) => (next.parts[i] === x.cents ? [] : [{ key: x.key, cents: next.parts[i] }]));
    if ((next.total ?? 0) !== typed && (edits.length || next.total !== first.total)) edits.unshift({ key: whole, cents: next.total ?? 0 });
    const sets: PlanSet[] = [{ m, cat, edits, later }], mineText = how ? asText(how) : null, on = how !== way ? mineText === savedText : always;
    const preset = view || mineText == null ? undefined : on && mineText !== savedText ? mineText : !on && mineText === savedText && mineText ? '' : undefined;
    if (preset) { const more = followers(s.data, monthOf(s.today), cat, saved, how!); if (more.length) return setAsking({ sets, more, preset }); }
    s.setPlans(sets, preset); s.close();
  };
  const clear = () => { s.setPlans([{ m, cat, edits: [...(typed ? [{ key: whole, cents: 0 }] : []), ...slots.filter((x) => x.cents).map((x) => ({ key: x.key, cents: 0 }))], later }]); s.close(); };
  const field = (i: number, value: string) => ({ inputMode: 'decimal' as const, autoComplete: 'off', value: text?.i === i ? text.v : value, onChange: (e: React.ChangeEvent<HTMLInputElement>) => setText({ i, v: e.target.value }), onFocus: (e: React.FocusEvent<HTMLInputElement>) => e.currentTarget.select(), onBlur: () => { settle(); } });
  const title = `${pick ? tr('New allocation') : cat || tr('{0} budget', monthName(m))} · ${view?.name ?? tr('All wallets')}`;
  if (asking) {
    const n = asking.more.length, done = (all: boolean) => { s.setPlans([...asking.sets, ...(all ? asking.more : [])], asking.preset); s.close(); };
    return <Modal key="ask" title={n === 1 ? tr('Split the amount you already set too?') : tr('Split the {0} amounts you already set too?', n)} width={440} onClose={s.close} onSubmit={() => done(true)} foot={<><Button look="sm q" onClick={() => done(false)}>{tr('Only new amounts')}</Button><Button look="sm" submit>{trx('From {0} on', monthName(monthOf(s.today)))}</Button></>}><p>{trx('{0} the same split: {1}. Past months and splits that you made by hand stay as they are.', n === 1 ? tr('It gets') : tr('They get'), wayName(way!).toLowerCase())}</p></Modal>;
  }
  return (
    <Modal title={title} onClose={s.close} onSubmit={save} foot={<>{had && cat && <><Button look="sm r" icon="trash-2" onClick={clear}>{tr('Delete')}</Button><span className="sp" /></>}<Button look="sm q" onClick={s.close}>{tr('Cancel')}</Button><Button look="sm" submit>{tr('Save')}</Button></>}>
      {pick}
      {alone ? tried && !had && none && !text && <p className="err" role="alert">{tr('Write an amount above zero')}</p> : <Field label={view ? tr('Total for {0}', view.name) : tr('Total for all wallets')} error={tried && !had && none && !text ? tr('Write an amount above zero') : ''} lead={<span className="mut">{sign()}</span>}>{(p) => <input {...p} {...field(-1, money(T ?? 0))} placeholder={plain(sum)} />}</Field>}
      {T == null && sum > 0 && <p className="xs mut">{tr('No total of its own, so it is the sum of the parts.')}</p>}
      {!split ? <button type="button" className="card li" style={{ background: 'var(--surface)' }} onClick={() => { settle(); setSplit(true); }}><span className="tx"><b>{way && way.kind !== 'none' ? tr('Split: {0}', wayName(way).toLowerCase()) : tr('Split between wallets')}</b><span className="xs mut">{way && way.kind !== 'none' ? tr('Open to change it for this amount.') : tr('Optional. You can do it later.')}</span></span><Icon n="chevron-down" s={18} /></button> : <div className="spl">
        {alone ? <p className="xs mut">{tr('In a family group a view adds up the parts of its wallets. These parts are the group’s, for everyone.')}</p> : <div className="fld"><span>{tr('How to split it')}</span><div className="spl-ways" role="group" aria-label={tr('How to split it')}>{WAYS.map(([k, name]) => <button key={k} type="button" className={`chip ${way?.kind === k ? 'on' : ''}`} aria-pressed={way?.kind === k} onClick={() => start(k)}>{name}</button>)}</div></div>}
        {way?.kind === 'one' && <div className="row g8 wrap" role="group" aria-label={tr('Which wallet')} style={{ marginTop: 8 }}>{slots.map((x) => { const on = accounts(x).includes(way.id); return <button key={x.key} type="button" className={`chip ${on ? 'on' : ''}`} aria-pressed={on} disabled={!x.rate} onClick={() => { choose({ kind: 'one', id: accounts(x)[0] }); }}>{x.name}</button>; })}</div>}
        {!view && way && !(way.kind === 'none' && !savedText) && <div className="row" style={{ marginTop: 12 }}><div className="sp"><b>{tr('Split every amount like this')}</b><p className="xs mut">{always ? tr('New amounts start with this split.') : tr('Now: {0}.', wayName(saved).toLowerCase())}</p></div><Switch label={tr('Split every amount like this')} on={always} onChange={setEvery} /></div>}
        <div className="spl-line" aria-hidden style={{ marginTop: 16 }}>{slots.map((x, i) => now.parts[i] * x.rate > 0 && <i key={x.key} style={{ flexGrow: now.parts[i] * x.rate, background: x.color }} />)}{fixed > 0 && <i style={{ flexGrow: fixed, background: 'var(--g400)' }} />}{(rest > 0.5 || !sum) && <i style={{ flexGrow: rest || 1 }} />}</div>
        {!alone && <div className="row b" style={{ margin: '8px 0 4px' }}><span className="sp">{tr('Not in a wallet yet')}</span><span aria-live="polite"><Money c={rest} /></span></div>}
        {fixed > 0 && <p className="xs mut">{trx('{0} belongs to archived wallets.', cash(fixed))}</p>}
        {slots.map((x, i) => {
          const cur = x.currency, pc = percent ? percentOf(percent.of, x) : 0, free = percent ? 100 - Object.values(percent.of).reduce((a, b) => a + b, 0) + pc : 0;
          const most = percent ? free : mostOf(now, slots, fixed, i), v = percent ? pc : now.parts[i] * x.rate, max = percent ? 100 : T, full = v >= most - 0.5, slides = max != null && x.rate > 0;
          const at = (c: number) => (max ? Math.min(1, c / max) : 0), pos = (p: number) => `calc(13px + (100% - 26px) * ${p})`;
          const own = (c: number) => (percent ? `${c}%` : cash(x.rate ? Math.floor(c / x.rate + 1e-6) : c, cur));
          const move = (c: number) => { if (percent) return toPercent(x, c); byHand(); setOver(null); setText(null); setNow((o) => slide(o, slots, fixed, i, c, unit)); };
          return <div className="spl-w" key={x.key}><div className="row g8"><Dot color={x.color} /><span className="sp"><b>{x.name}</b>{x.wallets.every((w) => s.outside.has(w)) && <span className="xs mut" style={{ display: 'block' }}>{tr('Not in this view')}</span>}</span><span className="in" style={{ width: percent ? 88 : 148, height: 40, flex: 'none' }}>{!percent && <span className="mut">{sign(cur)}</span>}<input {...field(i, percent ? String(pc || '') : money(now.parts[i], cur))} className="v" aria-label={percent ? tr('Percent of {0}', x.name) : tr('Part of {0}', x.name)} placeholder={percent ? '0' : tr('No part')} />{percent && <span className="mut">%</span>}</span></div>
            {slides && <input type="range" className="spl-r" aria-label={x.name} aria-valuetext={`${own(percent ? pc : v)}, ${full ? tr('all that was left') : tr('up to {0}', own(most))}`} min={0} max={max} step="any" value={v} style={{ '--c': x.color, '--p': v ? pos(at(v)) : '0px', '--m': most >= max - 0.5 ? '100%' : pos(at(most)) } as React.CSSProperties}
              onChange={(e) => move(Number(e.target.value))} onKeyDown={(e) => { const d = { ArrowRight: 1, ArrowUp: 1, ArrowLeft: -1, ArrowDown: -1, PageUp: 10, PageDown: -10 }[e.key]; if (d) { e.preventDefault(); move(v + d * (percent ? 1 : stepOf(max, unit))); } }} />}
            <div className="row xs mut v n"><span className="sp">{percent && T ? `${cash(now.parts[i], cur)} · ` : ''}{cat ? tr('Spent') : tr('Used')} {cash(x.used, cur)}</span>{slides ? <span>{full ? (most > 0.5 ? tr('All that was left') : tr('Nothing left')) : tr('Up to {0}', own(most))}</span> : max != null && <span>{tr('No rate yet, so it is not in the sum')}</span>}</div>
            {over?.i === i && <p className="xs" role="alert" style={{ marginTop: 6 }}>{trx('Only {0} fits. ', own(most))}<button type="button" className="lk" onClick={() => { setNow(makeRoom(now, slots, fixed, i, over.cents)); setOver(null); }}>{trx('Make the total {0}', cash(makeRoom(now, slots, fixed, i, over.cents).total!))}</button></p>}</div>;
        })}
        {T == null && !percent && !alone && <p className="xs mut">{tr('Write a total to use sliders.')}</p>}
      </div>}
      <Repeat m={m} on={later} set={setLater} own={mine} />
    </Modal>
  );
}

const Line = ({ x }: { x: Slot }) => <div className="bar"><i style={{ width: `${x.cents ? Math.min(100, (x.used / x.cents) * 100) : x.used ? 100 : 0}%`, background: x.cents && x.used > x.cents ? 'var(--red)' : x.color }} /></div>;
/** How each wallet does in one category, below the sum of all of them. */
export function Shares({ cat }: { cat: string }) {
  const s = useStore(), { slots } = useSlots(s.month, cat), loose = s.loose[s.month]?.get(cat) ?? 0;
  const list = slots.filter((x) => !x.wallets.every((w) => s.outside.has(w)) && (x.cents || x.used));
  const to = (x: Slot) => (x.key === MAIN ? (x.cents ? () => s.setView('main') : undefined) : x.wallets.length === 1 ? () => { s.close(); go(`/wallets/${x.wallets[0]}`); } : undefined);
  return <div style={{ flex: 'none' }}><Panel title={tr('Split between wallets')}>{list.map((x) => { const f = to(x), inner = <><Dot color={x.color} /><span className="tx"><span className="spl-h"><b>{x.name}</b><span className="xs v n">{cash(x.used, x.currency)}<span className="mut">{x.cents ? ` / ${cash(x.cents, x.currency)}` : tr(' · no part')}</span></span></span><Line x={x} /></span></>; return f ? <button type="button" className="li" key={x.key} onClick={f}>{inner}</button> : <div className="li" key={x.key}>{inner}</div>; })}
    {loose > 0.5 && <div className="li"><Dot color="var(--g400)" /><span className="tx"><b>{tr('Not in a wallet yet')}</b></span><Money c={loose} /></div>}</Panel></div>;
}

/** What one wallet plans this month, next to what it spent. */
export function WalletPlan({ id }: { id: string }) {
  const s = useStore(), m = monthOf(s.today), w = s.data.wallets.find((x) => x.id === id)!, part = partsOf(s.data, m).find((p) => p.wallets.includes(id)), of = (cat: string) => slotsOf(s.data, m, cat, sign).slots.find((x) => x.wallets.includes(id))!;
  const limit = of(''), rows = [...(part?.cats.keys() ?? [])].map((cat) => ({ cat, x: of(cat) })).sort((a, b) => b.x.cents - a.x.cents), edit = (cat?: string) => s.open({ kind: 'part', wallet: id, cat });
  return <Panel title={tr('{0} budget', monthName(m))} end={s.can && <button type="button" className="lk" onClick={() => edit()}>{tr('New allocation')}</button>}>
    {limit.wallets.length > 1 && <p className="xs mut pad" style={{ paddingBottom: 0 }}>{trx('{0} share this budget.', limit.name)}</p>}
    <div className="pad"><div className="row"><div><div className="mut xs">{tr('Used')}</div><Money roll c={limit.used} cur={w.currency} /></div><span className="sp" /><div style={{ textAlign: 'right' }}><div className="mut xs">{tr('Limit')}</div>{limit.cents ? <Money c={limit.cents} cur={w.currency} /> : <span className="mut">{tr('None')}</span>}</div>{s.can && <Button look="sm o" onClick={() => edit('')}>{limit.cents ? tr('Change') : tr('Set a limit')}</Button>}</div>{limit.cents > 0 && <div style={{ marginTop: 12 }}><Bar part={limit.used / limit.cents} /></div>}</div>
    {rows.map(({ cat, x }) => { const inner = <><Box {...look(cat)} /><span className="tx"><b>{cat}</b><span className="xs mut v n">{cash(x.used, w.currency)} / {cash(x.cents, w.currency)}</span><Bar part={x.used / x.cents} /></span><Money c={x.cents - x.used} cur={w.currency} sign /></>; return s.can ? <button type="button" className="li" key={cat} onClick={() => edit(cat)}>{inner}</button> : <div className="li" key={cat}>{inner}</div>; })}
    {!rows.length && <Empty>{tr('No allocations in this wallet yet.')}</Empty>}</Panel>;
}

/** An amount of one wallet: its limit (`cat` ""), or a category. */
export function PartWindow({ wallet, cat: given }: { wallet: string; cat?: string }) {
  const s = useStore(), m = monthOf(s.today), w = s.data.wallets.find((x) => x.id === wallet)!, free = useFree([...(partsOf(s.data, m).find((p) => p.wallets.includes(wallet))?.cats.keys() ?? [])]);
  const [cat, setCat] = useState(given ?? free[0] ?? ''), slot = useSlots(m, cat).slots.find((x) => x.wallets.includes(wallet))!, many = slot.wallets.length > 1, cur = w.currency;
  const [who, setWho] = useState<'all' | 'one'>(given != null && slot.cents ? 'all' : 'one'), [value, setValue] = useState(given != null ? money(slot.cents, cur) : ''), [tried, setTried] = useState(false), cents = parseMoney(value, decimalsOf(cur)), had = given != null && slot.cents > 0, mine = had ? ownRepeat(s.data, m, cat, slot.key) : undefined, [later, setLater] = useState<Later>(() => (mine ? 'keep' : !had || goesOn(s.data, m, cat, slot.key)));
  const write = (c: number) => { s.setPlans([{ m, cat, edits: [{ key: many && who === 'one' ? `wallet:${wallet}` : slot.key, cents: c }], later }]); s.close(); };
  return <Modal title={`${given == null ? tr('New allocation') : cat || tr('{0} limit', monthName(m))} · ${w.name}`} width={440} onClose={s.close} onSubmit={() => { setTried(true); if (cents) write(cents); }} foot={<>{had && (!many || who === 'all') && <><Button look="sm r" icon="trash-2" onClick={() => write(0)}>{tr('Delete')}</Button><span className="sp" /></>}<Button look="sm q" onClick={s.close}>{tr('Cancel')}</Button><Button look="sm" submit>{tr('Save')}</Button></>}>
    {given == null && <CategorySelect value={cat} onChange={setCat} skip={Object.keys(CATEGORIES).filter((c) => !free.includes(c))} />}
    {many && <><Seg label={tr('Who it is for')} value={who} onChange={setWho} options={[['one', tr('Only {0}', w.name)], ['all', slot.name]]} />{who === 'one' && <p className="xs mut">{trx('{0} then has its own budget, and leaves the one of {1}.', w.name, slot.name)}</p>}</>}
    <Field label={tr('Amount')} error={tried && !cents ? tr('Write an amount above zero') : ''} lead={<span className="mut">{sign(cur)}</span>}>{(p) => <input {...p} inputMode="decimal" placeholder={plain(0, cur)} value={value} onChange={(e) => setValue(e.target.value)} autoComplete="off" />}</Field>
    <Repeat m={m} on={later} set={setLater} own={mine} />
    <p className="xs mut">{trx('Spent this month: {0}. In “All wallets” this is a part of the total.', <span className="v n">{cash(many && who === 'one' ? slotsOf({ ...s.data, purses: [] }, m, cat, sign).slots.find((x) => x.wallets.includes(wallet))!.used : slot.used, cur)}</span>)}</p>
  </Modal>;
}
