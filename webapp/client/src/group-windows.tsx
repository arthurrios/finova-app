// The family group itself: a new one, its name, leaving it and deleting it, taking someone out, and money between a
// person's Personal and the group. The rules are in group-life.ts and family-money.ts.
import { tr, trx } from './i18n';
import { useEffect, useState } from 'react';
import type { Tables } from './drive';
import type { Place } from './door';
import { answer, ask, clean, edit, move, moved, NOTE_MOST, refusals, refuse, remove, unask, type Money, type Sides } from './family-money';
import type { Link, Person } from './family';
import { NAME_MOST } from './group-life';
import { kind, Problem } from './join';
import { dropKey } from './key';
import { dateLabel, parseMoney } from './model';
import { Face, inputMoney, usePeople } from './parts';
import { realData } from './real';
import { go } from './router';
import type { Member } from './save';
import { useStore } from './store';
import { Button, CURRENCIES, Field, IconButton, Modal, Panel, Select, cash, currencyName, decimalsOf, plain, sign } from './ui';

type Group = Extract<Place, { kind: 'group' }>;
const uuid = () => crypto.randomUUID().toUpperCase();
const currencies = (first: string) => [first, ...CURRENCIES.filter((c) => c !== first)].map((c) => [c, `${currencyName(c)} (${c})`] as [string, string]);
/** Runs one step at a time, and says what went wrong. */
function useStep() {
  const [busy, setBusy] = useState(false), [error, setError] = useState<[string, string]>(['', '']);
  const run = async (work: () => Promise<void>) => {
    if (busy) return;
    setBusy(true); setError(['', '']);
    try { await work(); } catch (e) { const k = kind(e); if (k[0] === 'sign_in') dropKey(); setError(k); }
    setBusy(false);
  };
  return { busy, error, run };
}

/** A new group, a new name for it, or the end of it. */
export function GroupWindow({ act }: { act?: 'rename' | 'leave' | 'delete' }) {
  const s = useStore(), { people } = usePeople(), now = act ? s.real!.place.name : '', here = people.filter((p) => !p.gone).length - 1;
  const [name, setName] = useState(act === 'rename' ? now : ''), [currency, setCurrency] = useState(s.main.currency), [tried, setTried] = useState(false), { busy, error, run } = useStep();
  const typed = name.trim(), bad = act === 'leave' ? '' : act === 'delete' ? (typed.toLowerCase() === now.trim().toLowerCase() ? '' : tr('Type the name of the group')) : typed ? '' : tr('Write a name');
  const save = () => {
    setTried(true);
    if (bad) return;
    if (act === 'rename') { if (typed !== now) s.renameGroup(typed); return s.close(); }
    void run(async () => { await (act ? s.endGroup(act === 'delete') : s.makeGroup(typed, currency)); go(act ? '/' : '/people'); });
  };
  const title = act === 'rename' ? tr('Rename the group') : act === 'leave' ? tr('Leave {0}?', now) : act === 'delete' ? tr('Delete {0}?', now) : tr('New family group');
  return <Modal title={title} sub={act ? undefined : tr('Share a budget with the people you live with')} onClose={() => { if (!busy) s.close(); }} onSubmit={save} foot={<><Button look="sm q" onClick={s.close} disabled={busy}>{tr('Cancel')}</Button><Button look={`sm ${act === 'leave' || act === 'delete' ? 'r' : ''}`} submit disabled={busy}>{busy ? (act ? tr('One moment…') : tr('Making the group…')) : act === 'rename' ? tr('Save') : act === 'leave' ? tr('Leave') : act === 'delete' ? tr('Delete for everyone') : tr('Create group')}</Button></>}>
    <Problem at={error} />
    {act === 'leave' ? <p>{s.self?.icloud ? tr('The group closes on this website. Nothing changes on your iPhone. To open it here again, you need a new invite.') : tr('The group closes on this website and on your phones. What you added stays in the group. Your Personal data does not change.')}</p>
      : act === 'delete' ? <><p>{here ? tr('The group and everything in it goes away for you and for {0} more.', here === 1 ? tr('1 person') : tr('{0} people', here)) : tr('The group and everything in it goes away.')} {tr('Your Personal data does not change.')}</p>
        <p className="mut">{tr('The files go to the trash of your Google Drive. Google deletes them for good after 30 days.')}</p></>
        : !act && <p className="mut">{tr('A group is its own space: shared transactions, budgets, cards and wallets. Your personal data stays private.')}</p>}
    {act !== 'leave' && <Field label={act === 'delete' ? tr('To confirm, type {0}', now) : tr('Group name')} error={tried ? bad : ''}>{(p) => <input {...p} maxLength={NAME_MOST} placeholder={act ? '' : tr('Our home')} value={name} onChange={(e) => setName(e.target.value)} autoComplete="off" />}</Field>}
    {!act && <><Select label={tr('Currency of the group')} value={currency} onChange={setCurrency} options={currencies(s.main.currency)} /><p className="xs mut">{tr('The group lives in your Google Drive, for people on Android and on the website. Next you invite them. For someone with an iPhone, make the group on an iPhone instead.')}</p></>}
  </Modal>;
}

/** Takes someone out of the group. */
export function OutWindow({ id }: { id: string }) {
  const s = useStore(), { find } = usePeople(), p = find(id);
  if (!p) return null;
  return <Modal title={tr('Remove {0}?', p.first)} onClose={s.close} onSubmit={() => { s.removePerson(p.id, p.first); s.close(); }} foot={<><Button look="sm q" onClick={s.close}>{tr('Cancel')}</Button><Button look="sm r" submit>{tr('Remove')}</Button></>}>
    <p>{trx('{0} can not see or change the group any more. What they added stays. To let them in again, send a new invite.', p.name)}</p>
    {!s.self?.owner ? <p className="mut">{tr('The owner’s Nituva closes the files for them the next time it opens.')}</p> : p.icloud && <p className="mut">{trx('{0} uses iCloud, so your iPhone finishes this at its next sync.', p.first)}</p>}
  </Modal>;
}

/** What a window with money needs to know about one group, open or not. */
interface Info { id: string; name: string; currency: string; people: Person[]; tables: Tables; member?: Member; place: Group; mayAdd: boolean; mayTake: boolean }
function useGroup(id: string): { info?: Info; error: [string, string] } {
  const s = useStore(), place = s.places.find((p): p is Group => p.kind === 'group' && p.record.group === id), open = s.group === id, me = s.me.id!;
  const [far, setFar] = useState<{ tables: Tables; member?: Member } | null>(null), [error, setError] = useState<[string, string]>(['', '']);
  useEffect(() => { let on = true; setFar(null); setError(['', '']); if (!open && place) s.beside(place).then((b) => { if (on) setFar({ tables: b.tables, member: b.saver.member }); }, (e) => { if (on) setError(kind(e)); }); return () => { on = false; }; }, [id, open]);
  const at = open ? { tables: s.saver!.tables, member: s.saver!.member } : far;
  if (!at || !place) return { error };
  const r = realData(at.tables, s.main.currency, id), mayAdd = !!at.member?.may('transactions', 'create', me);
  return { error, info: { ...at, id, place, name: r.groupName || place.name, currency: r.currency, people: r.people, mayAdd, mayTake: mayAdd && !!r.people.find((p) => p.id === me)?.decides } };
}

/** Sends money from one place to the other, or asks for it. With `link`: changes or deletes one that is there. */
export function MoneyWindow({ person, ask: asks, link }: { person?: string; ask?: boolean; link?: Link }) {
  const s = useStore(), me = s.me.id!, groups = s.places.filter((p): p is Group => p.kind === 'group' && (!s.group || p.record.group === s.group));
  const [id] = useState(uuid), [gid, setGid] = useState(link?.groupId ?? s.group ?? groups[0]?.record.group ?? ''), { info, error: far } = useGroup(gid);
  // "me": this login's own Personal. Anything else is a person of the group.
  const [out, setOut] = useState(link ? link.from == null : !!person || !!asks), [to, setTo] = useState(link ? link.from ?? link.to ?? me : person ?? me);
  const [value, setValue] = useState(''), [date, setDate] = useState(s.today), [note, setNote] = useState(link?.note ?? ''), [tried, setTried] = useState(false), [sure, setSure] = useState(false), [wrong, setWrong] = useState(''), { busy, error, run } = useStep();
  const own = s.group ? s.personal : s.saver?.tables, held = link && info ? moved(info.tables, gid).find((m) => m.link.id === link.id) : undefined;
  // The amount and the day it has now, once the group is read.
  useEffect(() => { if (held) { setValue(inputMoney(held.cents, info!.currency)); setDate(held.date); setNote(held.link.note ?? ''); } }, [!!held]);
  const cur = info?.currency ?? s.main.currency, cents = parseMoney(value, decimalsOf(cur)), name = info?.name ?? groups.find((g) => g.record.group === gid)?.name ?? '', first = (uid: string) => info?.people.find((p) => p.id === uid)?.name ?? '', owner = info?.people.find((p) => p.owner)?.first ?? tr('The owner');
  const act = !out ? 'give' : to !== me ? 'send' : info && !info.mayTake && !link ? 'ask' : 'take', mine = act === 'give' || act === 'take';
  const gone = !!link && !!info && !held, mayEdit = !link || (!!held && !!info?.member?.may('transactions', 'edit', held.maker));
  /** Personal of this login, read now when it is not open. */
  const personal = async () => own ?? (s.ownPlace ? (await s.beside(s.ownPlace)).tables : undefined);
  const check = async (): Promise<boolean> => {
    const t = await personal();
    if (!t) { setWrong(tr('You have no Personal in this Google Drive yet, so there is no other side for this money.')); return false; }
    const c = realData(t, cur).currency;
    if (c !== cur) setWrong(tr('{0} uses {1} and your Personal uses {2}. Money can only move between the same currency.', name, cur, c));
    return c === cur;
  };
  const save = () => {
    setTried(true); setWrong('');
    if (!cents || !date || !info || !mayEdit) return;
    void run(async () => {
      const text = clean(note);
      if (link) await s.moveMoney(edit(held!.link, cents, date, text, (link.from ?? link.to) === me ? await personal() : undefined), info.place, tr('Saved'));
      else if (act === 'ask') await s.moveMoney({ group: ask(info.tables, gid, me, id, cents, date, text, refusals(info.tables, gid, info.people.filter((p) => p.decides).map((p) => p.id))), personal: [] }, info.place, tr('{0} sees your request at the next sync', owner));
      else { if (mine && !(await check())) return; await s.moveMoney(move(id, act === 'give' ? { give: true } : { uid: to }, me, { id: gid, name }, first(mine ? me : to) || s.me.name, cents, date, text), info.place, tr('Transfer saved')); }
      s.close();
    });
  };
  const drop = () => void run(async () => {
    const x = remove(link!, me, info?.tables, (by) => !!info?.member?.may('transactions', 'delete', by), (link!.from ?? link!.to) === me ? await personal() : undefined);
    if (!x) return setWrong(tr('Only someone who can delete it in {0} can delete this transfer.', name));
    await s.moveMoney(x, info!.place, tr('The transfer was deleted'));
    s.close();
  });
  const others = info?.mayTake ? info.people.filter((p) => !p.gone && p.id !== me) : [], personalName = tr('Personal');
  const places = groups.map((g): [string, string] => [g.record.group, g.record.group === gid ? name : g.name]), line = (on: boolean) => on ? places : [['me', personalName] as [string, string], ...(out ? others.map((p): [string, string] => [p.id, p.name]) : [])];
  const hint = link ? tr('The group and Personal change together.') : act === 'give' ? tr('Everyone in {0} who sees income will see the amount, date and note. Your Personal balance stays private.', name) : act === 'take' ? tr('It leaves {0} and goes into your Personal.', name) : act === 'send' ? tr('It leaves the balance of {0} now. {1} adds it to Personal, or sends it back. You don’t see their balance.', name, first(to)) : tr('{0} and the partners who see everything can say yes or no. Nothing moves until then.', owner);
  // One list with both kinds of places: choosing a group on one side puts a person on the other.
  const pick = (from: boolean) => (v: string) => { const isGroup = places.some(([k]) => k === v); if (isGroup) { setGid(v); setOut(from); if (v !== gid) setTo(me); if (!from) setTo(me); } else { setOut(!from); setTo(v === 'me' ? me : v); } setWrong(''); };
  const sideValue = (group: boolean) => (group ? gid : to === me ? 'me' : to);
  const title = link ? tr('Edit transfer') : act === 'ask' ? tr('Ask for money') : tr('Personal and family group');
  if (!groups.length && !link) return null;
  return <Modal title={title} width={600} onClose={() => { if (!busy) s.close(); }} onSubmit={save} foot={sure ? <><Button look="sm q" onClick={() => setSure(false)} disabled={busy}>{tr('Cancel')}</Button><Button look="sm r" onClick={drop} disabled={busy}>{tr('Delete on both sides')}</Button></> : <>{link && <Button look="sm r" icon="trash-2" onClick={() => setSure(true)} disabled={busy || !info}>{tr('Delete')}</Button>}{link && <span className="sp" />}<Button look="sm q" onClick={s.close} disabled={busy}>{tr('Cancel')}</Button><Button look="sm" submit disabled={busy || !info || !mayEdit}>{busy ? tr('Saving…') : link ? tr('Save') : act === 'ask' ? tr('Ask for money') : tr('Transfer#do')}</Button></>}>
    <Problem at={error} /><Problem at={far} />
    {link ? <p><b>{out ? name : to === me ? personalName : first(to)}</b>{' → '}<b>{out ? (to === me ? personalName : first(to)) : name}</b></p>
      : <div className="row" style={{ alignItems: 'flex-end' }}><Select label={tr('From')} value={sideValue(out)} onChange={pick(true)} options={out ? [['me', personalName], ...places] : [...line(false), ...places]} /><IconButton label={tr('Swap sides')} n="arrow-right-left" on onClick={() => { setOut(!out); setTo(me); setWrong(''); }} /><Select label={tr('To')} value={sideValue(!out)} onChange={pick(false)} options={out ? [...line(false), ...(groups.length ? [] : places)] : places} /></div>}
    {!info && !far[0] && <div role="status"><span className="mut">{trx('Opening {0}…', name)}</span><div className="bar idle" style={{ marginTop: 8 }}><i style={{ width: '35%' }} /></div></div>}
    {gone ? <p className="mut">{tr('The other side of this transfer is not in the group any more.')}</p> : <>
      <div className="row" style={{ alignItems: 'flex-start' }}><Field label={tr('Amount')} error={tried && !cents ? tr('Write an amount above zero') : ''} lead={<span className="mut">{sign(cur)}</span>}>{(p) => <input {...p} inputMode="decimal" placeholder={plain(0, cur)} value={value} onChange={(e) => setValue(e.target.value)} autoComplete="off" />}</Field><Field label={tr('Date')} error={tried && !date ? tr('Choose a date') : ''}>{(p) => <input {...p} type="date" value={date} onChange={(e) => setDate(e.target.value)} />}</Field></div>
      <Field label={tr('Note')}>{(p) => <input {...p} maxLength={NOTE_MOST} placeholder={tr('Optional')} value={note} onChange={(e) => setNote(e.target.value)} autoComplete="off" />}</Field></>}
    {sure ? <p role="alert">{trx('It is deleted here and on the other side too, in {0} or in Personal.', name)}</p> : mayEdit || !info ? <p className="xs mut">{hint}</p> : !gone && <p className="mut">{trx('Only someone who can edit it in {0} can change this transfer.', name)}</p>}
    {info && !info.mayAdd && <p className="rd">{trx('{0} did not give you the right to add transactions here.', owner)}</p>}
    {wrong && <p className="rd" role="alert">{wrong}</p>}
  </Modal>;
}

/** Money that the group sent this person, or someone's question for money. */
export function AnswerWindow({ id, asked }: { id: string; asked?: boolean }) {
  const s = useStore(), { find } = usePeople(), { busy, error, run } = useStep(), [wrong, setWrong] = useState('');
  const m: Money | undefined = asked ? undefined : s.money?.incoming.find((x) => x.link.id === id), q = asked ? s.money?.asked.find((x) => x.id === id) : undefined, me = s.me.id!, place = s.real!.place as Group;
  if (!m && !q) return null;
  const who = find(m?.maker ?? q!.by), name = who?.name ?? tr('Someone'), cents = m?.cents ?? q!.cents, date = m?.date ?? q!.date, note = m?.link.note ?? q?.note, group = { id: s.group!, name: place.name }, tables = s.saver!.tables;
  const say = (yes: boolean) => void run(async () => {
    setWrong('');
    let to: Sides;
    if (m) {
      const own = yes ? s.personal ?? (s.ownPlace && (await s.beside(s.ownPlace)).tables) : undefined;
      if (yes && !own) return setWrong(tr('You have no Personal in this Google Drive yet, so there is no other side for this money.'));
      const c = own && realData(own, s.main.currency).currency;
      if (c && c !== s.main.currency) return setWrong(tr('{0} uses {1} and your Personal uses {2}. Money can only move between the same currency.', group.name, s.main.currency, c));
      to = answer(tables, group, me, m, yes);
    } else to = yes ? move(uuid(), { uid: q!.by }, me, group, name, cents, date, note, q!.id) : { group: refuse(tables, group.id, me, q!.id), personal: [] };
    await s.moveMoney(to, place, m ? (yes ? tr('Added to your Personal') : tr('The money goes back to {0}', group.name)) : yes ? tr('The money was sent') : tr('You said no'));
    s.close();
  });
  return <Modal title={m ? tr('Money from {0}', group.name) : tr('Request from {0}', name)} onClose={() => { if (!busy) s.close(); }} onSubmit={() => say(true)} foot={<><Button look="sm q" onClick={() => say(false)} disabled={busy}>{m ? tr('No, send it back') : tr('Say no')}</Button><Button look="sm" submit disabled={busy || (!m && !s.mayTake)}>{busy ? tr('Saving…') : m ? tr('Add to Personal') : tr('Send {0}', cash(cents))}</Button></>}>
    <Problem at={error} />
    <div className="col" style={{ alignItems: 'center', gap: 8, textAlign: 'center' }}><Face p={who} s={72} /><span className="mut">{m ? tr('{0} sent you', name) : tr('{0} asks for', name)}</span><span className="t-lg v">{cash(cents)}</span><span className="mut">{note ? `${note} · ` : ''}{dateLabel(date)}</span></div>
    <p className="xs mut">{m ? tr('It becomes an income in your Personal. If you say no, the money goes back to {0}.', group.name) : tr('It leaves the balance of {0}. {1} then adds it to Personal.', group.name, name)}</p>
    {wrong && <p className="rd" role="alert">{wrong}</p>}
  </Modal>;
}

/** On the People page: the group itself. */
export function GroupPanel() {
  const s = useStore(), [copied, setCopied] = useState(false), owner = !!s.self?.owner;
  if (!s.group || !s.makes) return null;
  const copy = async () => { try { await navigator.clipboard.writeText(s.ownLink()); setCopied(true); } catch { setCopied(false); } };
  const line = (title: string, sub: string, button: React.ReactNode) => <div className="li rt"><span className="tx"><b>{title}</b><span className="xs mut">{sub}</span></span><span className="rtc">{button}</span></div>;
  return <Panel title={tr('This group')}>
    {s.self?.icloud && !owner && <p className="xs mut pad">{tr('You are in this group through iCloud, so here you can look. To change something, use your iPhone.')}</p>}
    {s.mayAdd && (s.mayTake ? line(tr('Money between Personal and the group'), tr('Put your own money in, take some out, or send it to someone’s Personal.'), <Button look="sm o" icon="arrow-right-left" onClick={() => s.open({ kind: 'money' })}>{tr('Transfer#do')}</Button>) : line(tr('Money between Personal and the group'), tr('Put your own money in, or ask for some.'), <><Button look="sm o" onClick={() => s.open({ kind: 'money', ask: true })}>{tr('Ask for money')}</Button><Button look="sm o" onClick={() => s.open({ kind: 'money' })}>{tr('Send#money')}</Button></>))}
    {owner && s.can && line(tr('Name'), s.real!.place.name, <Button look="sm o" icon="pencil" onClick={() => s.open({ kind: 'group', act: 'rename' })}>{tr('Rename')}</Button>)}
    {owner && s.can && s.real?.owner && !s.inICloud && line(tr('On your Android phone'), tr('A phone needs this link once to open the group. It holds the key, so keep it to yourself.'), <Button look="sm o" icon={copied ? 'check' : 'copy'} onClick={() => void copy()}>{copied ? tr('Copied') : tr('Copy link')}</Button>)}
    {!owner && !s.own && !s.self?.icloud ? null : !owner ? line(tr('Leave the group'), s.self?.icloud ? tr('Only on this website. Your iPhone keeps it.') : tr('What you added stays in the group.'), <Button look="sm r" onClick={() => s.open({ kind: 'group', act: 'leave' })}>{tr('Leave')}</Button>)
      : s.inICloud ? <p className="xs mut pad">{tr('This group lives in iCloud, so it can only be deleted on your iPhone.')}</p> : s.real?.owner && line(tr('Delete the group'), tr('For everyone in it.'), <Button look="sm r" icon="trash-2" onClick={() => s.open({ kind: 'group', act: 'delete' })}>{tr('Delete')}</Button>)}
  </Panel>;
}
/** This person's own question: taken back while nobody answered. */
export function useUnask() {
  const s = useStore();
  return (id: string) => void s.moveMoney({ group: unask(s.saver!.tables, s.group!, s.me.id!, id), personal: [] }, s.real!.place, tr('The request is gone')).catch(() => {});
}

