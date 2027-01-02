// What one person of the group may see, do and spend: the choices of the phone's screen "What each person sees".
import { useState, type ReactNode } from 'react';
import { ALERTS, PRESET, type Person } from './family';
import { monthOf, parseMoney } from './model';
import { inputMoney, look, usePeople } from './parts';
import { alertsOf, BASES, changePreset, choicesOf, isLimited, rightsOf, rightsText, seesEverything, shareOf, withShare, type Choice, type Edits, type Rights } from './rights';
import { useStore } from './store';
import { Box, Button, Empty, Field, Icon, Modal, Seg, Switch, cash, plain, sign } from './ui';

const KIND: Record<Choice['kind'], string> = { ownLimit: 'Own limit', progress: 'Progress', addOnly: 'Can add', full: 'Full', hidden: 'Hidden' };
const KIND_SAYS: Record<Choice['kind'], string> = { ownLimit: 'Sees this limit and their own expenses in it', progress: 'Sees about how much is used, no amounts', addOnly: 'Can add to it, sees no amounts', full: 'Sees all of it', hidden: '' };
const ALERT_SAYS: Record<string, string> = { limit: 'When 80% is used, and when it runs out.', changes: 'When you give, change or remove one.', allocation: 'When one is almost used up. No amounts.', activity: 'Only what they are allowed to see.', balance: 'When the month may end below zero.' };

export interface Draft { r: Rights; set: (r: Rights) => void; /** What is typed, by category key. "" is the one limit for everything. */ typed: Record<string, string>; type: (key: string, text: string) => void; /** What is missing. Empty: it can be saved. */ wrong: string[] }
export function useDraft(from: Rights): Draft {
  const [r, set] = useState(from), [typed, setTyped] = useState<Record<string, string>>(() => ({ '': inputMoney(from.simple), ...Object.fromEntries(Object.entries(from.shares).flatMap(([k, c]) => (c.kind === 'ownLimit' ? [[k, inputMoney(c.cents)]] : []))) }));
  const type = (key: string, text: string) => { setTyped((t) => ({ ...t, [key]: text })); const cents = parseMoney(text); set((x) => (key ? withShare(x, key, { kind: 'ownLimit', cents: cents ?? 0 }) : { ...x, simple: cents ?? undefined })); };
  return { r, set, typed, type, wrong: r.preset === 'child' ? (r.simple ? [] : ['']) : Object.entries(r.shares).filter(([, c]) => c.kind === 'ownLimit' && !c.cents).map(([k]) => k) };
}

const Line = ({ icon, title, sub, children }: { icon?: ReactNode; title: string; sub?: string; children: ReactNode }) => <div className="li rt">{icon}<span className="tx"><b>{title}</b>{sub && <span className="xs mut">{sub}</span>}</span>{children}</div>;
const Part = ({ title, children }: { title: string; children: ReactNode }) => <section className="rts"><h3 className="cap">{title}</h3><div className="card">{children}</div></section>;

/** Every choice, for an invite and for someone who is in already. `whole`: an invite to the whole group has no more to choose. */
export function RightsForm({ d, name, tried, inviting }: { d: Draft; name: string; tried: boolean; inviting?: boolean }) {
  const s = useStore(), { r, set } = d, whole = seesEverything(r), plans = s.data.allocations[monthOf(s.today)] ?? {};
  const known = new Map((s.real?.categories ?? []).map((c) => [c.name, c.key ?? ''])), named = new Map((s.real?.categories ?? []).map((c) => [c.key ?? '', c.name]));
  const keys = [...new Set([...Object.keys(plans).map((c) => known.get(c) ?? ''), ...Object.keys(r.shares)])].filter(Boolean), kinds = choicesOf(r.preset), alerts = alertsOf(r), cards = s.data.cards.filter((c) => !c.gone);
  const pick = (key: string, kind: Choice['kind']) => { if (kind !== 'ownLimit') return set(withShare(r, key, { kind })); const cents = plans[named.get(key) ?? ''] ?? 0; d.type(key, d.typed[key] || inputMoney(cents)); };
  const turn = (k: 'balance' | 'income' | 'others' | 'add' | 'invite', on: boolean) => set({ ...r, [k]: on, ...(k !== 'add' && k !== 'invite' && !on ? { invite: false } : {}) });
  return <>
    <section className="rts"><h3 className="cap">Quick choice</h3>
      <div className="row g8 wrap" role="group" aria-label="Quick choice">{BASES.map((b) => <button key={b} type="button" className={`chip ${r.preset === b ? 'on' : ''}`} style={{ height: 36 }} aria-pressed={r.preset === b} onClick={() => { if (b !== r.preset) set(changePreset(r, b)); }}>{PRESET[b][0]}</button>)}</div>
      <p className="mut" style={{ marginTop: 10 }}>{inviting && whole ? 'Sees the whole group: the balance, and everyone’s income and expenses. At first they can change only what they add.' : PRESET[r.preset][1]}</p></section>
    {!whole && <>
      <Part title="Allocations">
        {r.preset === 'child' ? <div style={{ padding: '14px 20px' }}><Field label="Monthly limit" error={tried && d.wrong.includes('') ? 'Write a limit above zero' : ''} lead={<span className="mut">{sign()}</span>}>{(p) => <input {...p} inputMode="decimal" placeholder={plain(0)} value={d.typed[''] ?? ''} onChange={(e) => d.type('', e.target.value)} autoComplete="off" />}</Field></div>
          : keys.length ? keys.map((key) => { const c = shareOf(r, key), cat = named.get(key) ?? key, bad = tried && d.wrong.includes(key); return <Line key={key} icon={<Box {...look(cat)} />} title={cat} sub={bad ? undefined : KIND_SAYS[c.kind] || (plans[cat] ? `${cash(plans[cat])} this month` : undefined)}>
            <span className="rtc">{c.kind === 'ownLimit' && <label className={`in ${bad ? 'bad' : ''}`}><span className="mut">{sign()}</span><span className="sr">Limit in {cat}</span><input inputMode="decimal" aria-invalid={bad} placeholder={plain(0)} value={d.typed[key] ?? ''} onChange={(e) => d.type(key, e.target.value)} autoComplete="off" /></label>}
              <label className="in sel"><span className="sr">{cat}: what {name} sees</span><select value={c.kind} onChange={(e) => pick(key, e.target.value as Choice['kind'])}>{kinds.map((k) => <option key={k} value={k}>{KIND[k]}</option>)}</select><Icon n="chevron-down" s={16} /></label></span></Line>; })
            : <Empty>This group has no allocations this month. Create one in Budgets and it shows here.</Empty>}
      </Part>
      {tried && d.wrong.some(Boolean) && <p className="err" role="alert">Write a limit above zero, or choose Hidden.</p>}
      {cards.length > 0 && <Part title="Shared cards">{cards.map((c) => <Line key={c.id} icon={<Box n="credit-card" />} title={c.name} sub="Sees their own purchases, not the bill"><Switch label={c.name} on={!!r.cards?.includes(c.id)} onChange={(on) => { const next = [...(r.cards ?? []).filter((x) => x !== c.id), ...(on ? [c.id] : [])]; set({ ...r, cards: next.length ? next : undefined }); }} /></Line>)}</Part>}
    </>}
    {!(inviting && whole && r.preset === 'partner') && <>
      <Part title="Can see">
        <Line title="Balance and forecast"><Switch label="Balance and forecast" on={r.balance} onChange={(on) => turn('balance', on)} /></Line>
        <Line title="Income"><Switch label="Income" on={r.income} onChange={(on) => turn('income', on)} /></Line>
        <Line title="Other people’s expenses" sub={whole ? undefined : 'Only in the allocations shared with them.'}><Switch label="Other people’s expenses" on={r.others} onChange={(on) => turn('others', on)} /></Line>
      </Part>
      {!r.balance && r.income && r.others && <div className="bn lines a"><span className="am"><Icon n="info" /></span><span className="sp">With income and everyone’s expenses, {name} can work out most of the balance.</span></div>}
      <Part title="Can do">
        <Line title="Add expenses"><Switch label="Add expenses" on={r.add} onChange={(on) => turn('add', on)} /></Line>
        <Line title="Edit and delete"><Seg label="Edit and delete" value={r.edits} onChange={(edits: Edits) => set({ ...r, edits })} options={[['none', 'None'], ['own', 'Their own'], ['all', 'All']]} /></Line>
        {whole && <Line title="Invite people"><Switch label="Invite people" on={r.invite} onChange={(on) => turn('invite', on)} /></Line>}
      </Part></>}
    {!whole && <Part title="Alerts on their phone">{alerts.fits.length ? alerts.fits.map((a) => <Line key={a} title={ALERTS[a]} sub={ALERT_SAYS[a]}><Switch label={ALERTS[a]} on={alerts.on.includes(a)} onChange={(on) => set({ ...r, alerts: [...alerts.on.filter((x) => x !== a), ...(on ? [a] : [])] })} /></Line>) : <Empty>Nothing to alert {name} about with these choices.</Empty>}</Part>}
  </>;
}

/** For the owner: changes what someone in the group sees. Nothing happens before Save. */
export function RightsWindow({ id }: { id: string }) {
  const { find } = usePeople(), p = find(id);
  return p ? <Edit p={p} /> : null;
}
function Edit({ p }: { p: Person }) {
  const s = useStore(), [from] = useState(() => p.rights ?? rightsOf('partner')), d = useDraft(from), [tried, setTried] = useState(false), [step, setStep] = useState<'' | 'sure' | 'leave'>('');
  const now = rightsText(d.r), touched = now !== rightsText(from), first = !p.limited && isLimited(now);
  const save = () => { s.setRights(p.id, d.r); s.close(); };
  const next = () => {
    if (step === 'leave') return s.close();
    if (step === 'sure') return save();
    setTried(true);
    // Nobody chose for this person yet: then "Partner" as it stands is a choice too.
    if (!touched && p.rights) return s.close();
    if (d.wrong.length) return;
    if (first) setStep('sure'); else save();
  };
  const close = () => { if (step) return setStep(''); if (touched) setStep('leave'); else s.close(); };
  if (step === 'leave') return <Modal key="leave" title="Leave without saving?" onClose={() => setStep('')} onSubmit={next} foot={<><Button look="sm q" onClick={() => setStep('')}>Keep editing</Button><Button look="sm r" submit>Leave</Button></>}><p>What you changed for {p.first} is not saved.</p></Modal>;
  if (step === 'sure') return <Modal key="sure" title={`Change what ${p.first} sees?`} onClose={() => setStep('')} onSubmit={next} foot={<><Button look="sm q" onClick={() => setStep('')}>Keep editing</Button><Button look="sm" submit>Save</Button></>}>
    <p>{p.icloud ? `${p.first} is in this group through iCloud, so your iPhone finishes this at its next sync. ` : ''}Until {p.first} opens the newest Nituva, they still see the whole group. After that they see only their part. What they already saw can not be taken back.</p></Modal>;
  return <Modal key="edit" title={`What ${p.first} sees`} sub={p.access || p.limited ? undefined : `${p.first} sees everything in the group today.`} width={620} onClose={close} onSubmit={next} foot={<><Button look="sm q" onClick={close}>Cancel</Button><Button look="sm" submit>Save</Button></>}><RightsForm d={d} name={p.first} tried={tried} /></Modal>;
}
