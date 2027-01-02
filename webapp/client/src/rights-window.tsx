// What one person of the group may see, do and spend: the choices of the phone's screen "What each person sees".
import { tr, trx } from './i18n';
import { useState, type ReactNode } from 'react';
import { ALERTS, PRESET, type Person } from './family';
import { monthOf, parseMoney } from './model';
import { inputMoney, look, usePeople } from './parts';
import { alertsOf, BASES, changePreset, choicesOf, isLimited, rightsOf, rightsText, seesEverything, shareOf, withShare, type Choice, type Edits, type Rights } from './rights';
import { useStore } from './store';
import { Box, Button, Empty, Field, Icon, Modal, Seg, Switch, cash, plain, sign } from './ui';

const KIND: Record<Choice['kind'], string> = { ownLimit: tr('Own limit'), progress: tr('Progress'), addOnly: tr('Can add'), full: tr('Full'), hidden: tr('Hidden') };
const KIND_SAYS: Record<Choice['kind'], string> = { ownLimit: tr('Sees this limit and their own expenses in it'), progress: tr('Sees about how much is used, no amounts'), addOnly: tr('Can add to it, sees no amounts'), full: tr('Sees all of it'), hidden: '' };
const ALERT_SAYS: Record<string, string> = { limit: tr('When 80% is used, and when it runs out.'), changes: tr('When you give, change or remove one.'), allocation: tr('When one is almost used up. No amounts.'), activity: tr('Only what they are allowed to see.'), balance: tr('When the month may end below zero.') };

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
    <section className="rts"><h3 className="cap">{tr('Quick choice')}</h3>
      <div className="row g8 wrap" role="group" aria-label={tr('Quick choice')}>{BASES.map((b) => <button key={b} type="button" className={`chip ${r.preset === b ? 'on' : ''}`} style={{ height: 36 }} aria-pressed={r.preset === b} onClick={() => { if (b !== r.preset) set(changePreset(r, b)); }}>{PRESET[b][0]}</button>)}</div>
      <p className="mut" style={{ marginTop: 10 }}>{inviting && whole ? tr('Sees the whole group: the balance, and everyone’s income and expenses. At first they can change only what they add.') : PRESET[r.preset][1]}</p></section>
    {!whole && <>
      <Part title={tr('Allocations')}>
        {r.preset === 'child' ? <div style={{ padding: '14px 20px' }}><Field label={tr('Monthly limit')} error={tried && d.wrong.includes('') ? tr('Write a limit above zero') : ''} lead={<span className="mut">{sign()}</span>}>{(p) => <input {...p} inputMode="decimal" placeholder={plain(0)} value={d.typed[''] ?? ''} onChange={(e) => d.type('', e.target.value)} autoComplete="off" />}</Field></div>
          : keys.length ? keys.map((key) => { const c = shareOf(r, key), cat = named.get(key) ?? key, bad = tried && d.wrong.includes(key); return <Line key={key} icon={<Box {...look(cat)} />} title={cat} sub={bad ? undefined : KIND_SAYS[c.kind] || (plans[cat] ? tr('{0} this month', cash(plans[cat])) : undefined)}>
            <span className="rtc">{c.kind === 'ownLimit' && <label className={`in ${bad ? 'bad' : ''}`}><span className="mut">{sign()}</span><span className="sr">{trx('Limit in {0}', cat)}</span><input inputMode="decimal" aria-invalid={bad} placeholder={plain(0)} value={d.typed[key] ?? ''} onChange={(e) => d.type(key, e.target.value)} autoComplete="off" /></label>}
              <label className="in sel"><span className="sr">{trx('{0}: what {1} sees', cat, name)}</span><select value={c.kind} onChange={(e) => pick(key, e.target.value as Choice['kind'])}>{kinds.map((k) => <option key={k} value={k}>{KIND[k]}</option>)}</select><Icon n="chevron-down" s={16} /></label></span></Line>; })
            : <Empty>{tr('This group has no allocations this month. Create one in Budgets and it shows here.')}</Empty>}
      </Part>
      {tried && d.wrong.some(Boolean) && <p className="err" role="alert">{tr('Write a limit above zero, or choose Hidden.')}</p>}
      {cards.length > 0 && <Part title={tr('Shared cards')}>{cards.map((c) => <Line key={c.id} icon={<Box n="credit-card" />} title={c.name} sub={tr('Sees their own purchases, not the bill')}><Switch label={c.name} on={!!r.cards?.includes(c.id)} onChange={(on) => { const next = [...(r.cards ?? []).filter((x) => x !== c.id), ...(on ? [c.id] : [])]; set({ ...r, cards: next.length ? next : undefined }); }} /></Line>)}</Part>}
    </>}
    {!(inviting && whole && r.preset === 'partner') && <>
      <Part title={tr('Can see')}>
        <Line title={tr('Balance and forecast')}><Switch label={tr('Balance and forecast')} on={r.balance} onChange={(on) => turn('balance', on)} /></Line>
        <Line title={tr('Income')}><Switch label={tr('Income')} on={r.income} onChange={(on) => turn('income', on)} /></Line>
        <Line title={tr('Other people’s expenses')} sub={whole ? undefined : tr('Only in the allocations shared with them.')}><Switch label={tr('Other people’s expenses')} on={r.others} onChange={(on) => turn('others', on)} /></Line>
      </Part>
      {!r.balance && r.income && r.others && <div className="bn lines a"><span className="am"><Icon n="info" /></span><span className="sp">{trx('With income and everyone’s expenses, {0} can work out most of the balance.', name)}</span></div>}
      <Part title={tr('Can do')}>
        <Line title={tr('Add expenses')}><Switch label={tr('Add expenses')} on={r.add} onChange={(on) => turn('add', on)} /></Line>
        <Line title={tr('Edit and delete')}><Seg label={tr('Edit and delete')} value={r.edits} onChange={(edits: Edits) => set({ ...r, edits })} options={[['none', tr('None')], ['own', tr('Their own')], ['all', tr('All')]]} /></Line>
        {whole && <Line title={tr('Invite people')}><Switch label={tr('Invite people')} on={r.invite} onChange={(on) => turn('invite', on)} /></Line>}
      </Part></>}
    {!whole && <Part title={tr('Alerts on their phone')}>{alerts.fits.length ? alerts.fits.map((a) => <Line key={a} title={ALERTS[a]} sub={ALERT_SAYS[a]}><Switch label={ALERTS[a]} on={alerts.on.includes(a)} onChange={(on) => set({ ...r, alerts: [...alerts.on.filter((x) => x !== a), ...(on ? [a] : [])] })} /></Line>) : <Empty>{trx('Nothing to alert {0} about with these choices.', name)}</Empty>}</Part>}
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
  if (step === 'leave') return <Modal key="leave" title={tr('Leave without saving?')} onClose={() => setStep('')} onSubmit={next} foot={<><Button look="sm q" onClick={() => setStep('')}>{tr('Keep editing')}</Button><Button look="sm r" submit>{tr('Leave')}</Button></>}><p>{trx('What you changed for {0} is not saved.', p.first)}</p></Modal>;
  if (step === 'sure') return <Modal key="sure" title={tr('Change what {0} sees?', p.first)} onClose={() => setStep('')} onSubmit={next} foot={<><Button look="sm q" onClick={() => setStep('')}>{tr('Keep editing')}</Button><Button look="sm" submit>{tr('Save')}</Button></>}>
    <p>{trx('{0}Until {1} opens the newest Nituva, they still see the whole group. After that they see only their part. What they already saw can not be taken back.', p.icloud ? tr('{0} is in this group through iCloud, so your iPhone finishes this at its next sync. ', p.first) : '', p.first)}</p></Modal>;
  return <Modal key="edit" title={tr('What {0} sees', p.first)} sub={p.access || p.limited ? undefined : tr('{0} sees everything in the group today.', p.first)} width={620} onClose={close} onSubmit={next} foot={<><Button look="sm q" onClick={close}>{tr('Cancel')}</Button><Button look="sm" submit>{tr('Save')}</Button></>}><RightsForm d={d} name={p.first} tried={tried} /></Modal>;
}
