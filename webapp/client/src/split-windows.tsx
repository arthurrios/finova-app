// The windows for a total over all wallets and the part of each one (split.ts has the sums).
import { useMemo, useRef, useState } from 'react';
import { partsOf } from './all';
import { addMonths, monthName, monthOf, parseMoney, type Data, type Month } from './model';
import { CategorySelect, look } from './parts';
import { go } from './router';
import { CATEGORIES } from './sample';
import { MAIN, makeRoom, mostOf, open, setTotal, slide, slotsOf, stepOf, sumOf, typePart, type PlanEdit, type Slot, type Split } from './split';
import { useStore } from './store';
import { Bar, Box, Button, cash, decimalsOf, Empty, Field, Icon, Modal, Money, Panel, plain, Seg, Select, sign } from './ui';

const money = (c: number, cur?: string) => (c ? plain(c, cur) : '');
const Dot = ({ color }: { color: string }) => <span className="dot" style={{ background: color }} />;
function useSlots(m: Month, cat: string) { const { data } = useStore(); return useMemo(() => slotsOf(data, m, cat, sign), [data, m, cat]); }
const useFree = (taken: string[]) => Object.keys(CATEGORIES).filter((c) => !taken.includes(c) && c !== 'Salary' && c !== 'Credit Card');
const Repeat = ({ m, on, set }: { m: Month; on: boolean; set: (v: boolean) => void }) => <Select label="Repeat" value={on ? 'on' : 'once'} onChange={(v) => set(v === 'on')} options={[['on', 'Every month'], ['once', `Only ${monthName(m)}`]]} />;
/** Any plan that has an amount here and also in the next month goes on. */
const goesOn = (data: Data, m: Month, cat: string, key?: string) => { const n = slotsOf(data, addMonths(m, 1), cat, sign); return key ? n.slots.some((x) => x.key === key && x.cents > 0) : n.typed > 0 || n.slots.some((x) => x.cents > 0); };

/** The total for all wallets, and its parts. `cat` "" is the limit of the month, and none is a new allocation. */
export function SplitWindow({ cat: given, month }: { cat?: string; month?: Month }) {
  const s = useStore(), free = useFree(Object.keys(s.seen.allocations[month ?? s.month] ?? {})), [cat, setCat] = useState(given ?? free[0] ?? '');
  return <SplitForm key={cat} cat={cat} m={month ?? s.month} pick={given == null ? <CategorySelect value={cat} onChange={setCat} skip={Object.keys(CATEGORIES).filter((c) => !free.includes(c))} /> : null} />;
}
function SplitForm({ cat, m, pick }: { cat: string; m: Month; pick: React.ReactNode }) {
  const s = useStore(), { slots, fixed, typed } = useSlots(m, cat), [first] = useState(() => open(typed, slots, fixed));
  const [now, setNow] = useState<Split>(first), [text, setText] = useState<{ i: number; v: string } | null>(null), [over, setOver] = useState<{ i: number; cents: number } | null>(null);
  const had = typed > 0 || slots.some((x) => x.cents), [split, setSplit] = useState(slots.some((x) => x.cents)), [later, setLater] = useState(() => !had || goesOn(s.data, m, cat)), [tried, setTried] = useState(false), told = useRef(0);
  const sum = sumOf(now, slots, fixed), T = now.total, rest = Math.max(0, (T ?? sum) - sum), unit = 10 ** decimalsOf(s.main.currency), none = !T && !sum;

  /** What is being typed becomes an amount when the person leaves the field. -1 is the total. */
  const settle = (): { next: Split; cut: boolean } => {
    if (!text) return { next: now, cut: false };
    setText(null);
    if (text.i < 0) { const next = setTotal(now, slots, fixed, parseMoney(text.v)); setNow(next); setOver(null); return { next, cut: false }; }
    const r = typePart(now, slots, fixed, text.i, parseMoney(text.v, decimalsOf(slots[text.i].currency)) ?? 0);
    setNow(r.split); setOver(r.over == null ? null : { i: text.i, cents: r.over });
    if (r.over != null) told.current = Date.now();
    return { next: r.split, cut: r.over != null };
  };
  const save = () => {
    const { next, cut } = settle();
    setTried(true);
    // An amount that was just cut is shown first, and saved only on the next press.
    if (cut || Date.now() - told.current < 600) return;
    if (!had && !next.total && !sumOf(next, slots, fixed)) return;
    const edits: PlanEdit[] = slots.flatMap((x, i) => (next.parts[i] === x.cents ? [] : [{ key: x.key, cents: next.parts[i] }]));
    if ((next.total ?? 0) !== typed && (edits.length || next.total !== first.total)) edits.unshift({ key: 'all', cents: next.total ?? 0 });
    s.setPlans(m, cat, edits, later); s.close();
  };
  const clear = () => { s.setPlans(m, cat, [...(typed ? [{ key: 'all', cents: 0 }] : []), ...slots.filter((x) => x.cents).map((x) => ({ key: x.key, cents: 0 }))], later); s.close(); };
  const field = (i: number, value: number, cur?: string) => ({ inputMode: 'decimal' as const, autoComplete: 'off', value: text?.i === i ? text.v : money(value, cur), onChange: (e: React.ChangeEvent<HTMLInputElement>) => setText({ i, v: e.target.value }), onFocus: (e: React.FocusEvent<HTMLInputElement>) => e.currentTarget.select(), onBlur: () => { settle(); } });
  return (
    <Modal title={`${pick ? 'New allocation' : cat || `${monthName(m)} budget`} · All wallets`} onClose={s.close} onSubmit={save} foot={<>{had && cat && <><Button look="sm r" icon="trash-2" onClick={clear}>Delete</Button><span className="sp" /></>}<Button look="sm q" onClick={s.close}>Cancel</Button><Button look="sm" submit>Save</Button></>}>
      {pick}
      <Field label="Total for all wallets" error={tried && !had && none && !text ? 'Write an amount above zero' : ''} lead={<span className="mut">{sign()}</span>}>{(p) => <input {...p} {...field(-1, T ?? 0)} placeholder={sum ? plain(sum) : '0.00'} />}</Field>
      {T == null && sum > 0 && <p className="xs mut">No total of its own, so it is the sum of the parts.</p>}
      {!split ? <button type="button" className="card li" style={{ background: 'var(--surface)' }} onClick={() => { settle(); setSplit(true); }}><span className="tx"><b>Split between wallets</b><span className="xs mut">Optional. You can do it later.</span></span><Icon n="chevron-down" s={18} /></button> : <div className="spl">
        <div className="spl-line" aria-hidden>{slots.map((x, i) => now.parts[i] * x.rate > 0 && <i key={x.key} style={{ flexGrow: now.parts[i] * x.rate, background: x.color }} />)}{fixed > 0 && <i style={{ flexGrow: fixed, background: 'var(--g400)' }} />}{(rest > 0.5 || !sum) && <i style={{ flexGrow: rest || 1 }} />}</div>
        <div className="row b" style={{ margin: '8px 0 4px' }}><span className="sp">Not in a wallet yet</span><span aria-live="polite"><Money c={rest} /></span></div>
        {fixed > 0 && <p className="xs mut">{cash(fixed)} belongs to archived wallets.</p>}
        {slots.map((x, i) => {
          const most = mostOf(now, slots, fixed, i), v = now.parts[i] * x.rate, at = (c: number) => (T ? Math.min(1, c / T) : 0), pos = (p: number) => `calc(13px + (100% - 26px) * ${p})`, full = v >= most - 0.5, cur = x.currency;
          const move = (c: number) => { setOver(null); setText(null); setNow((o) => slide(o, slots, fixed, i, c, unit)); };
          const own = (c: number) => cash(x.rate ? Math.floor(c / x.rate + 1e-6) : c, cur);
          return <div className="spl-w" key={x.key}><div className="row g8"><Dot color={x.color} /><span className="sp"><b>{x.name}</b>{x.wallets.every((w) => s.skipped.has(w)) && <span className="xs mut" style={{ display: 'block' }}>Not in this view</span>}</span><span className="in" style={{ width: 148, height: 40, flex: 'none' }}><span className="mut">{sign(cur)}</span><input {...field(i, now.parts[i], cur)} className="v" aria-label={`Part of ${x.name}`} placeholder="No part" /></span></div>
            {T != null && x.rate > 0 && <input type="range" className="spl-r" aria-label={x.name} aria-valuetext={`${cash(now.parts[i], cur)}, ${full ? 'all that was left' : `up to ${own(most)}`}`} min={0} max={T} step="any" value={v} style={{ '--c': x.color, '--p': v ? pos(at(v)) : '0px', '--m': most >= T - 0.5 ? '100%' : pos(at(most)) } as React.CSSProperties}
              onChange={(e) => move(Number(e.target.value))} onKeyDown={(e) => { const d = { ArrowRight: 1, ArrowUp: 1, ArrowLeft: -1, ArrowDown: -1, PageUp: 10, PageDown: -10 }[e.key]; if (d) { e.preventDefault(); move(v + d * stepOf(T, unit)); } }} />}
            <div className="row xs mut v n"><span className="sp">{cat ? 'Spent' : 'Used'} {cash(x.used, cur)}</span>{T != null && x.rate > 0 ? <span>{full ? (most > 0.5 ? 'All that was left' : 'Nothing left') : `Up to ${own(most)}`}</span> : T != null && !x.rate && <span>No rate yet, so it is not in the sum</span>}</div>
            {over?.i === i && <p className="xs" role="alert" style={{ marginTop: 6 }}>Only {own(most)} fits. <button type="button" className="lk" onClick={() => { setNow(makeRoom(now, slots, fixed, i, over.cents)); setOver(null); }}>Make the total {cash(makeRoom(now, slots, fixed, i, over.cents).total!)}</button></p>}</div>;
        })}
        {T == null && <p className="xs mut">Write a total to use sliders.</p>}
      </div>}
      <Repeat m={m} on={later} set={setLater} />
      {!cat && later && <p className="xs mut">The part of {s.main.name} is for {monthName(m)} only. The total and the other wallets go on.</p>}
    </Modal>
  );
}

const Line = ({ x }: { x: Slot }) => <div className="bar"><i style={{ width: `${x.cents ? Math.min(100, (x.used / x.cents) * 100) : x.used ? 100 : 0}%`, background: x.cents && x.used > x.cents ? 'var(--red)' : x.color }} /></div>;
/** How each wallet does in one category, below the sum of all of them. */
export function Shares({ cat }: { cat: string }) {
  const s = useStore(), { slots } = useSlots(s.month, cat), loose = s.loose[s.month]?.get(cat) ?? 0;
  const list = slots.filter((x) => !x.wallets.every((w) => s.skipped.has(w)) && (x.cents || x.used));
  const to = (x: Slot) => (x.key === MAIN ? (x.cents ? () => s.setView('main') : undefined) : x.wallets.length === 1 ? () => { s.close(); go(`/wallets/${x.wallets[0]}`); } : undefined);
  return <div style={{ flex: 'none' }}><Panel title="Split between wallets">{list.map((x) => { const f = to(x), inner = <><Dot color={x.color} /><span className="tx"><span className="spl-h"><b>{x.name}</b><span className="xs v n">{cash(x.used, x.currency)}<span className="mut">{x.cents ? ` / ${cash(x.cents, x.currency)}` : ' · no part'}</span></span></span><Line x={x} /></span></>; return f ? <button type="button" className="li" key={x.key} onClick={f}>{inner}</button> : <div className="li" key={x.key}>{inner}</div>; })}
    {loose > 0.5 && <div className="li"><Dot color="var(--g400)" /><span className="tx"><b>Not in a wallet yet</b></span><Money c={loose} /></div>}</Panel></div>;
}

/** What one wallet plans this month, next to what it spent. */
export function WalletPlan({ id }: { id: string }) {
  const s = useStore(), m = monthOf(s.today), w = s.data.wallets.find((x) => x.id === id)!, part = partsOf(s.data, m).find((p) => p.wallets.includes(id)), of = (cat: string) => slotsOf(s.data, m, cat, sign).slots.find((x) => x.wallets.includes(id))!;
  const limit = of(''), rows = [...(part?.cats.keys() ?? [])].map((cat) => ({ cat, x: of(cat) })).sort((a, b) => b.x.cents - a.x.cents), edit = (cat?: string) => s.open({ kind: 'part', wallet: id, cat });
  return <Panel title={`${monthName(m)} budget`} end={s.can && <button type="button" className="lk" onClick={() => edit()}>New allocation</button>}>
    {limit.wallets.length > 1 && <p className="xs mut pad" style={{ paddingBottom: 0 }}>{limit.name} share this budget.</p>}
    <div className="pad"><div className="row"><div><div className="mut xs">Used</div><Money roll c={limit.used} cur={w.currency} /></div><span className="sp" /><div style={{ textAlign: 'right' }}><div className="mut xs">Limit</div>{limit.cents ? <Money c={limit.cents} cur={w.currency} /> : <span className="mut">None</span>}</div>{s.can && <Button look="sm o" onClick={() => edit('')}>{limit.cents ? 'Change' : 'Set a limit'}</Button>}</div>{limit.cents > 0 && <div style={{ marginTop: 12 }}><Bar part={limit.used / limit.cents} /></div>}</div>
    {rows.map(({ cat, x }) => { const inner = <><Box {...look(cat)} /><span className="tx"><b>{cat}</b><span className="xs mut v n">{cash(x.used, w.currency)} / {cash(x.cents, w.currency)}</span><Bar part={x.used / x.cents} /></span><Money c={x.cents - x.used} cur={w.currency} sign /></>; return s.can ? <button type="button" className="li" key={cat} onClick={() => edit(cat)}>{inner}</button> : <div className="li" key={cat}>{inner}</div>; })}
    {!rows.length && <Empty>No allocations in this wallet yet.</Empty>}</Panel>;
}

/** An amount of one wallet: its limit (`cat` ""), or a category. */
export function PartWindow({ wallet, cat: given }: { wallet: string; cat?: string }) {
  const s = useStore(), m = monthOf(s.today), w = s.data.wallets.find((x) => x.id === wallet)!, free = useFree([...(partsOf(s.data, m).find((p) => p.wallets.includes(wallet))?.cats.keys() ?? [])]);
  const [cat, setCat] = useState(given ?? free[0] ?? ''), slot = useSlots(m, cat).slots.find((x) => x.wallets.includes(wallet))!, many = slot.wallets.length > 1, cur = w.currency;
  const [who, setWho] = useState<'all' | 'one'>(given != null && slot.cents ? 'all' : 'one'), [value, setValue] = useState(given != null ? money(slot.cents, cur) : ''), [tried, setTried] = useState(false), cents = parseMoney(value, decimalsOf(cur)), had = given != null && slot.cents > 0, [later, setLater] = useState(() => !had || goesOn(s.data, m, cat, slot.key));
  const write = (c: number) => { s.setPlans(m, cat, [{ key: many && who === 'one' ? `wallet:${wallet}` : slot.key, cents: c }], later); s.close(); };
  return <Modal title={`${given == null ? 'New allocation' : cat || `${monthName(m)} limit`} · ${w.name}`} width={440} onClose={s.close} onSubmit={() => { setTried(true); if (cents) write(cents); }} foot={<>{had && (!many || who === 'all') && <><Button look="sm r" icon="trash-2" onClick={() => write(0)}>Delete</Button><span className="sp" /></>}<Button look="sm q" onClick={s.close}>Cancel</Button><Button look="sm" submit>Save</Button></>}>
    {given == null && <CategorySelect value={cat} onChange={setCat} skip={Object.keys(CATEGORIES).filter((c) => !free.includes(c))} />}
    {many && <><Seg label="Who it is for" value={who} onChange={setWho} options={[['one', `Only ${w.name}`], ['all', slot.name]]} />{who === 'one' && <p className="xs mut">{w.name} then has its own budget, and leaves the one of {slot.name}.</p>}</>}
    <Field label="Amount" error={tried && !cents ? 'Write an amount above zero' : ''} lead={<span className="mut">{sign(cur)}</span>}>{(p) => <input {...p} inputMode="decimal" placeholder="0.00" value={value} onChange={(e) => setValue(e.target.value)} autoComplete="off" />}</Field>
    <Repeat m={m} on={later} set={setLater} />
    <p className="xs mut">Spent this month: <span className="v n">{cash(many && who === 'one' ? slotsOf({ ...s.data, purses: [] }, m, cat, sign).slots.find((x) => x.wallets.includes(wallet))!.used : slot.used, cur)}</span>. In “All wallets” this is a part of the total.</p>
  </Modal>;
}
