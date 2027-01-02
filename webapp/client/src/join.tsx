// Inviting someone into the family group, and the page a person sees who opens such an invite.
import { tr, trx } from './i18n';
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
  sign_in: tr('Google closed the connection. Connect again, then try once more.'),
  network: tr('Google Drive did not answer. Check your connection, then try again.'),
  share: tr('Google did not accept this address. Check that it is the e-mail of a Google account.'),
  owner: tr('The group’s files belong to another Google account. Connect with the one that the group uses.'),
  crowd: tr('This group is full in Google Drive: six people, with you. Remove someone first.'),
  already: tr('This person is in the group already. Choose what they see on the People page.'),
  popup: tr('The browser blocked the Google window. Allow pop-ups for this page, then try again.'),
  closed: tr('The Google window was closed before it finished.'),
  stranger: tr('These files do not belong to the person in the link, so nothing was opened. Ask for a new link.'),
  removed: tr('The owner removed you from this group. Only the owner can let you in again.'),
  icloud: tr('You see a part of this group through iCloud. Keep using it on your iPhone. The website can not open a part from iCloud.'),
  login: tr('This is the Google account that owns the group, but you are signed in to Nituva with another one.'),
  waiting: tr('The group is not complete in Google Drive yet. The owner’s iPhone has to sync first. Try again later.'),
  group: tr('Google did not open your file of this group. Ask the owner to invite this e-mail again.'),
  update: tr('This group was saved by a newer Nituva than this page can read. Reload the page, then try again.'),
  full: tr('This Google Drive is full, so nothing could be saved. Free some space, then try again.'),
  other: tr('Something went wrong. Please try again.'),
};
export const kind = (e: unknown): [string, string] => {
  if (e instanceof DriveError) return [e.why in SAY ? e.why : 'other', e.detail];
  const code = (e as { code?: string } | null)?.code ?? '';
  return [/popup-blocked/.test(code) ? 'popup' : /closed|cancelled/.test(code) ? 'closed' : /network/.test(code) ? 'network' : 'other', code];
};
export const Problem = ({ at: [why, detail] }: { at: [string, string] }) => (why ? <div className="bn lines a" role="alert"><span className="am"><Icon n="info" /></span><span className="sp">{SAY[why]}{detail && <span className="xs mut" style={{ display: 'block' }}>{trx('Code: {0}', detail)}</span>}</span></div> : null);

/** The owner writes one Google address, and gets the link for that person. */
export function InviteWindow() {
  const s = useStore(), [email, setEmail] = useState(''), [where, setWhere] = useState<'web' | 'android'>('web');
  const [tried, setTried] = useState(false), [busy, setBusy] = useState(false), [code, setCode] = useState(''), d = useDraft(rightsOf('partner')), limited = isLimited(rightsText(d.r)), [copied, setCopied] = useState(false), [error, setError] = useState<[string, string]>(['', '']);
  const clean = email.trim(), bad = !/^\S+@\S+\.\S+$/.test(clean) ? tr('Write the e-mail of their Google account') : clean.toLowerCase() === s.me.email.toLowerCase() ? tr('This is your own e-mail') : '';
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
  return <Modal title={tr('Invite someone')} sub={s.real?.place.name} width={620} onClose={s.close} onSubmit={() => void save()} foot={code ? <Button look="sm" submit>{tr('Done')}</Button> : <><Button look="sm q" onClick={s.close}>{tr('Cancel')}</Button><Button look="sm" submit disabled={busy}>{busy ? tr('Giving access…') : tr('Make the link')}</Button></>}>
    <Problem at={error} />
    {!code ? <>
      <Field label={tr('Their Google e-mail')} error={tried ? bad : ''}>{(p) => <input {...p} type="email" inputMode="email" maxLength={200} placeholder="name@gmail.com" value={email} onChange={(e) => setEmail(e.target.value)} autoComplete="off" />}</Field>
      <RightsForm d={d} name={tr('this person')} tried={tried} inviting />
      <p className="xs mut">{tr('You can change this later on the People page. For someone with an iPhone, invite them on your iPhone.')}</p></>
      : <>
        <p><b>{clean}</b>{trx(' {0} Send this link to that person only. It holds {1}, and Google does not send it for you.', limited ? tr('can open their part of the group now. It never holds more than you chose.') : tr('can open the group now.'), limited ? tr('the key of their part') : tr('the key of the group'))}</p>
        <Seg label={tr('Where they will use it')} value={where} onChange={(v) => { setWhere(v); setCopied(false); }} options={[['web', tr('On the website')], ['android', tr('On Android')]]} />
        <div className="row" style={{ alignItems: 'flex-end' }}><Field label={tr('Invite link')}>{(p) => <input {...p} data-link readOnly value={link} onFocus={(e) => e.target.select()} />}</Field><Button look="sm" icon={copied ? 'check' : 'copy'} onClick={() => void copy()}>{copied ? tr('Copied') : tr('Copy')}</Button></div>
        {limited && <p className="xs mut">{where === 'web' ? tr('After they join, open this group here again. Then you see them, and what they add.') : tr('For Android they need the newest Nituva. First they open the website link once. Then you open this group here, and after that the Android link works too.')}</p>}
        {where === 'web' && <p className="xs mut">{tr('The website is a private test. Their e-mail must also be on its list, or the door stays closed.')}</p>}
      </>}
  </Modal>;
}

/** For someone who got a link in a message and is already here. */
export function LinkField({ onInvite }: { onInvite: (i: Invite) => void }) {
  const [text, setText] = useState(''), [tried, setTried] = useState(false);
  const go = () => { const i = readInvite(text); setTried(true); if (i) onInvite(i); };
  return <form className="row" style={{ alignItems: 'flex-start' }} noValidate onSubmit={(e) => { e.preventDefault(); go(); }}><Field label={tr('Invite link')} error={tried && !readInvite(text) ? tr('This is not a whole invite link. Copy it again from the message.') : ''}>{(p) => <input {...p} placeholder="https://…" value={text} onChange={(e) => { setText(e.target.value); setTried(false); }} autoComplete="off" />}</Field><span style={{ paddingTop: 22 }}><Button look="sm o" submit>{tr('Open#do')}</Button></span></form>;
}

/** From the link to the open group: connect, tick the files once, and in. */
export function Join({ me, invite, onDone, onBack }: { me: Me; invite: Invite; onDone: (group: string, key: string) => void; onBack: () => void }) {
  const [key, setKey] = useState(() => (me.id ? kept(me.id) : '')), [closed, setClosed] = useState<string[] | null>(null);
  const [busy, setBusy] = useState(''), [error, setError] = useState<[string, string]>(['', '']), [stuck, setStuck] = useState(false);
  const { record, from, move, access } = invite, name = record.name || tr('a family group'), part = isPart(record);
  useEffect(() => { void import('./google').then((g) => g.prepare()).catch(() => {}); }, []);
  const run = async (say: string, work: () => Promise<void>) => { setBusy(say); setError(['', '']); setStuck(false); try { await work(); } catch (e) { const k = kind(e); if (k[0] === 'sign_in') { dropKey(); setKey(''); setClosed(null); } setError(k); } setBusy(''); };
  const check = async (token: string, before: number) => {
    const left = await closedFiles(record, token);
    setClosed(left);
    if (left.length) { setStuck(left.length === before); return; }
    setBusy(move ? tr('Opening the group…') : tr('Joining the group…'));
    onDone((await join(invite, { id: me.id!, name: me.name }, await browserDevice(me.id!), token)).group, token);
  };
  const connect = () => run(tr('Waiting for Google…'), async () => { const k = key || (await quietKey(me)) || await askKey(me); setKey(k); setBusy(tr('Looking for the group…')); await check(k, 0); });
  const pick = () => run(tr('Waiting for Google…'), async () => { const g = await import('./google'); await g.prepare(); await g.pickFiles(me.email, closed!); setBusy(tr('Opening the files…')); await check(key, closed!.length); });
  const n = closed?.length ?? 0, facts = (rows: [string, ReactNode][]) => <ul className="facts">{rows.map(([i, t]) => <li key={i}><Icon n={i} /><span>{t}</span></li>)}</ul>;
  return <main className="door"><div className="doorbox">
    <div className="row"><Mark s={40} /><span className="t-lg">Nituva</span></div>
    {n === 0 ? <><div><h1 className="t-lg">{move ? tr('{0} changed what you see in {1}', from || tr('The owner'), name) : from ? tr('{0} invited you to {1}', from, name) : tr('You are invited to {0}', name)}</h1><p className="mut">{move ? tr('The group now opens from another place in Google Drive. Open it once, and everything goes on there.') : tr('A family group is shared money: one balance and one list for everyone in it.')}</p></div>
      {facts([['eye', part || access ? tr('You see a part of the group: what {0} chose. The owner sees what you add.', from || tr('the owner')) : tr('You see the whole group, and everyone sees what you add to it.')], ['shield-check', tr('Your Personal data stays yours. Nobody in the group sees it.')], ['user', <>{tr('Use the Google account that was invited. You are signed in as ')}<b style={{ overflowWrap: 'anywhere' }}>{me.email}</b>.</>]])}</>
      : <><div><h1 className="t-lg">{stuck ? tr('These files are still closed') : tr('Choose the group’s files')}</h1><p className="mut">{trx('Google asks this once. It shows {0} named Nituva. Tick {1}, then confirm.', n === 1 ? tr('one small file') : tr('{0} small files', n), n === 1 ? tr('it') : tr('all of them'))}</p></div>
        {facts([['cloud', tr('Nituva can open only the files you tick, not the rest of your Drive.')], ['user', stuck ? tr('Google shows no files? Then the invite was for another e-mail. Ask the owner.') : tr('Google has no button for “all”, so tick them one by one. If one is missed, this page asks again.')]])}</>}
    <Problem at={error} />
    {busy ? <div role="status"><span className="b">{busy}</span><div className="bar idle" style={{ marginTop: 10 }}><i style={{ width: '35%' }} /></div></div>
      : <>{n ? <Button look="w" icon="cloud" onClick={() => void pick()}>{stuck ? tr('Open Google’s list again') : tr('Open Google’s list')}</Button> : <Button look="w" icon="cloud" onClick={() => void connect()}>{move ? tr('Open the group') : key ? tr('Join the group') : tr('Connect Google Drive and join')}</Button>}<Button look="w q" onClick={onBack}>{tr('Not now')}</Button></>}
  </div></main>;
}
