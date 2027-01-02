// Inviting someone into the family group, and the page a person sees who opens such an invite.
import { useEffect, useState, type ReactNode } from 'react';
import { DriveError } from './drive';
import { browserDevice } from './groupsave';
import { isPart } from './private';
import { closedFiles, join, readInvite, type Invite } from './invite';
import { askKey, dropKey, kept, quietKey } from './key';
import { RightsForm, useDraft } from './rights-window';
import { isLimited, rightsOf, rightsText } from './rights';
import { useStore, type Me } from './store';
import { Button, Field, Icon, Mark, Modal, Seg } from './ui';

const SAY: Record<string, string> = {
  sign_in: 'Google closed the connection. Connect again, then try once more.',
  network: 'Google Drive did not answer. Check your connection, then try again.',
  share: 'Google did not accept this address. Check that it is the e-mail of a Google account.',
  owner: 'The group’s files belong to another Google account. Connect with the one that the group uses.',
  crowd: 'This group is full in Google Drive: six people, with you. Remove someone on the phone first.',
  already: 'This person is in the group already. Choose what they see on the People page.',
  popup: 'The browser blocked the Google window. Allow pop-ups for this page, then try again.',
  closed: 'The Google window was closed before it finished.',
  stranger: 'These files do not belong to the person in the link, so nothing was opened. Ask for a new link.',
  removed: 'The owner removed you from this group. Only the owner can let you in again.',
  icloud: 'You are already in this group through iCloud. Keep using it on your iPhone. The website can not open it for you yet.',
  login: 'This is the Google account that owns the group, but you are signed in to Nituva with another one.',
  waiting: 'The group is not complete in Google Drive yet. The owner’s iPhone has to sync first. Try again later.',
  group: 'Google did not open your file of this group. Ask the owner to invite this e-mail again.',
  update: 'This group was saved by a newer Nituva than this page can read. Reload the page, then try again.',
  full: 'This Google Drive is full, so nothing could be saved. Free some space, then try again.',
  other: 'Something went wrong. Please try again.',
};
const kind = (e: unknown): [string, string] => {
  if (e instanceof DriveError) return [e.why in SAY ? e.why : 'other', e.detail];
  const code = (e as { code?: string } | null)?.code ?? '';
  return [/popup-blocked/.test(code) ? 'popup' : /closed|cancelled/.test(code) ? 'closed' : /network/.test(code) ? 'network' : 'other', code];
};
const Problem = ({ at: [why, detail] }: { at: [string, string] }) => (why ? <div className="bn lines a" role="alert"><span className="am"><Icon n="info" /></span><span className="sp">{SAY[why]}{detail && <span className="xs mut" style={{ display: 'block' }}>Code: {detail}</span>}</span></div> : null);

/** The owner writes one Google address, and gets the link for that person. */
export function InviteWindow() {
  const s = useStore(), [email, setEmail] = useState(''), [where, setWhere] = useState<'web' | 'android'>('web');
  const [tried, setTried] = useState(false), [busy, setBusy] = useState(false), [code, setCode] = useState(''), d = useDraft(rightsOf('partner')), limited = isLimited(rightsText(d.r)), [copied, setCopied] = useState(false), [error, setError] = useState<[string, string]>(['', '']);
  const clean = email.trim(), bad = !/^\S+@\S+\.\S+$/.test(clean) ? 'Write the e-mail of their Google account' : clean.toLowerCase() === s.me.email.toLowerCase() ? 'This is your own e-mail' : '';
  const link = code && (where === 'web' ? `${location.origin}/#${code}` : `https://nituva.com/join#${code}`);
  const save = async () => {
    if (code) return s.close();
    setTried(true);
    if (bad || busy || (limited && d.wrong.length)) return;
    setBusy(true); setError(['', '']);
    try {
      const key = (await quietKey(s.me)) || await askKey(s.me);
      setCode(limited ? await s.inviteLimited(clean, d.r) : await s.real!.invite!(clean, key));
    } catch (e) { const k = kind(e); if (k[0] === 'sign_in') dropKey(); setError(k); }
    setBusy(false);
  };
  const copy = async () => { try { await navigator.clipboard.writeText(link); setCopied(true); } catch { document.querySelector<HTMLInputElement>('[data-link]')?.select(); } };
  return <Modal title="Invite someone" sub={s.real?.place.name} width={620} onClose={s.close} onSubmit={() => void save()} foot={code ? <Button look="sm" submit>Done</Button> : <><Button look="sm q" onClick={s.close}>Cancel</Button><Button look="sm" submit disabled={busy}>{busy ? 'Giving access…' : 'Make the link'}</Button></>}>
    <Problem at={error} />
    {!code ? <>
      <Field label="Their Google e-mail" error={tried ? bad : ''}>{(p) => <input {...p} type="email" inputMode="email" maxLength={200} placeholder="name@gmail.com" value={email} onChange={(e) => setEmail(e.target.value)} autoComplete="off" />}</Field>
      <RightsForm d={d} name="this person" tried={tried} inviting />
      <p className="xs mut">You can change this later on the People page. For someone with an iPhone, invite them on your iPhone.</p></>
      : <>
        <p><b>{clean}</b> {limited ? 'can open their part of the group now. It never holds more than you chose.' : 'can open the group now.'} Send this link to that person only. It holds {limited ? 'the key of their part' : 'the key of the group'}, and Google does not send it for you.</p>
        <Seg label="Where they will use it" value={where} onChange={(v) => { setWhere(v); setCopied(false); }} options={[['web', 'On the website'], ['android', 'On Android']]} />
        <div className="row" style={{ alignItems: 'flex-end' }}><Field label="Invite link">{(p) => <input {...p} data-link readOnly value={link} onFocus={(e) => e.target.select()} />}</Field><Button look="sm" icon={copied ? 'check' : 'copy'} onClick={() => void copy()}>{copied ? 'Copied' : 'Copy'}</Button></div>
        {limited && <p className="xs mut">{where === 'web' ? 'After they join, open this group here again. Then you see them, and what they add.' : 'For Android they need the newest Nituva. First they open the website link once. Then you open this group here, and after that the Android link works too.'}</p>}
        {where === 'web' && <p className="xs mut">The website is a private test. Their e-mail must also be on its list, or the door stays closed.</p>}
      </>}
  </Modal>;
}

/** For someone who got a link in a message and is already here. */
export function LinkField({ onInvite }: { onInvite: (i: Invite) => void }) {
  const [text, setText] = useState(''), [tried, setTried] = useState(false);
  const go = () => { const i = readInvite(text); setTried(true); if (i) onInvite(i); };
  return <form className="row" style={{ alignItems: 'flex-start' }} noValidate onSubmit={(e) => { e.preventDefault(); go(); }}><Field label="Invite link" error={tried && !readInvite(text) ? 'This is not a whole invite link. Copy it again from the message.' : ''}>{(p) => <input {...p} placeholder="https://…" value={text} onChange={(e) => { setText(e.target.value); setTried(false); }} autoComplete="off" />}</Field><span style={{ paddingTop: 22 }}><Button look="sm o" submit>Open</Button></span></form>;
}

/** From the link to the open group: connect, tick the files once, and in. */
export function Join({ me, invite, onDone, onBack }: { me: Me; invite: Invite; onDone: (group: string, key: string) => void; onBack: () => void }) {
  const [key, setKey] = useState(() => (me.id ? kept(me.id) : '')), [closed, setClosed] = useState<string[] | null>(null);
  const [busy, setBusy] = useState(''), [error, setError] = useState<[string, string]>(['', '']), [stuck, setStuck] = useState(false);
  const { record, from, move, access } = invite, name = record.name || 'a family group', part = isPart(record);
  useEffect(() => { void import('./google').then((g) => g.prepare()).catch(() => {}); }, []);
  const run = async (say: string, work: () => Promise<void>) => { setBusy(say); setError(['', '']); setStuck(false); try { await work(); } catch (e) { const k = kind(e); if (k[0] === 'sign_in') { dropKey(); setKey(''); setClosed(null); } setError(k); } setBusy(''); };
  const check = async (token: string, before: number) => {
    const left = await closedFiles(record, token);
    setClosed(left);
    if (left.length) { setStuck(left.length === before); return; }
    setBusy(move ? 'Opening the group…' : 'Joining the group…');
    onDone((await join(invite, { id: me.id!, name: me.name }, await browserDevice(me.id!), token)).group, token);
  };
  const connect = () => run('Waiting for Google…', async () => { const k = key || (await quietKey(me)) || await askKey(me); setKey(k); setBusy('Looking for the group…'); await check(k, 0); });
  const pick = () => run('Waiting for Google…', async () => { const g = await import('./google'); await g.prepare(); await g.pickFiles(me.email, closed!); setBusy('Opening the files…'); await check(key, closed!.length); });
  const n = closed?.length ?? 0, facts = (rows: [string, ReactNode][]) => <ul className="facts">{rows.map(([i, t]) => <li key={i}><Icon n={i} /><span>{t}</span></li>)}</ul>;
  return <main className="door"><div className="doorbox">
    <div className="row"><Mark s={40} /><span className="t-lg">Nituva</span></div>
    {n === 0 ? <><div><h1 className="t-lg">{move ? `${from || 'The owner'} changed what you see in ${name}` : from ? `${from} invited you to ${name}` : `You are invited to ${name}`}</h1><p className="mut">{move ? 'The group now opens from another place in Google Drive. Open it once, and everything goes on there.' : 'A family group is shared money: one balance and one list for everyone in it.'}</p></div>
      {facts([['eye', part || access ? `You see a part of the group: what ${from || 'the owner'} chose. The owner sees what you add.` : 'You see the whole group, and everyone sees what you add to it.'], ['shield-check', 'Your Personal data stays yours. Nobody in the group sees it.'], ['user', <>Use the Google account that was invited. You are signed in as <b style={{ overflowWrap: 'anywhere' }}>{me.email}</b>.</>]])}</>
      : <><div><h1 className="t-lg">{stuck ? 'These files are still closed' : 'Choose the group’s files'}</h1><p className="mut">Google asks this once. It shows {n === 1 ? 'one small file' : `${n} small files`} named Nituva. Tick {n === 1 ? 'it' : 'all of them'}, then confirm.</p></div>
        {facts([['cloud', 'Nituva can open only the files you tick, not the rest of your Drive.'], ['user', stuck ? 'Google shows no files? Then the invite was for another e-mail. Ask the owner.' : 'Google has no button for “all”, so tick them one by one. If one is missed, this page asks again.']])}</>}
    <Problem at={error} />
    {busy ? <div role="status"><span className="b">{busy}</span><div className="bar idle" style={{ marginTop: 10 }}><i style={{ width: '35%' }} /></div></div>
      : <>{n ? <Button look="w" icon="cloud" onClick={() => void pick()}>{stuck ? 'Open Google’s list again' : 'Open Google’s list'}</Button> : <Button look="w" icon="cloud" onClick={() => void connect()}>{move ? 'Open the group' : key ? 'Join the group' : 'Connect Google Drive and join'}</Button>}<Button look="w q" onClick={onBack}>Not now</Button></>}
  </div></main>;
}
