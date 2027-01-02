// The first page for people who may try their real data: connect Google Drive, or use the made-up data.
import { LOCALE, tr, trx } from './i18n';
import { useEffect, useRef, useState } from 'react';
import { DriveError, listFiles, readSpace, spacesOf, type Space } from './drive';
import { begin, isEmpty, personalBox, Saver } from './save';
import { browserDevice, groupBox, lastSeq, memberOf } from './groupsave';
import { Start } from './start';
import { startRows } from './write';
import { readGroup, readRecords, type GroupRecord } from './group';
import { realData, type Real } from './real';
import { HomeSkeleton, PlacesSkeleton } from './skeleton';
import { todayIso } from './sample';
import type { Me } from './store';
import { askKey, connected, dropKey, keepPlace, lastPlace, quietKey, renewing } from './key';
import { forgetGroup, invite as giveAccess, remember, type Invite } from './invite';
import { collect, folderOf, isPart, placeOf, readPart, readPending, type Owner } from './private';
import { isLimited, readRights, readView, type Rights, type View } from './rights';
import type { Tables } from './drive';
import { letBack } from './group-life';
import { Join, LinkField } from './join';
import { Button, Icon, Mark } from './ui';

const SAY: Record<string, string> = {
  popup: tr('The browser blocked the Google window. Allow pop-ups for this page, then try again.'),
  closed: tr('The Google window was closed before it finished.'),
  sign_in: tr('Google did not open your Drive. Please try again.'),
  ended: tr('The connection to your Google Drive ended. Connect it again.'),
  permission: tr('Nituva needs the Google Drive box ticked in the Google window. Try again and leave it on.'),
  off: tr('Google Drive is switched off for Nituva in Google Cloud.'),
  other: tr('Something went wrong while opening your data. Please try again.'),
  network: tr('Google Drive did not answer. Check your connection, then try again.'),
  file: tr('One of the files in your Drive could not be read. Nothing was changed.'),
  exists: tr('This Google Drive already has Nituva data, so nothing new was started. Connect again to open it.'),
  full: tr('This Google Drive is full, so nothing could be saved. Free some space, then try again.'),
  empty: tr('This Google Drive has no Nituva data yet. On your phone, open Settings, then Sync, and connect Google Drive with this same Google account. Then try again.'),
  group: tr('Google did not let this page open the files of your group. Your Personal data still opens. Nothing was changed.'),
  update: tr('This group was saved by a newer Nituva than this page can read. Reload the page, then try again.'),
  setup: tr('The owner of this group chose what you see, and your part is not ready yet. It comes when they open Nituva. Try again later.'),
  left: tr('You are not in this group any more. To come back, ask the owner for a new invite.'),
  waiting: tr('A phone is sending a fresh copy to Google Drive now. Try again when it finishes.'),
};
/** Nothing is broken: it only takes time. */
const CALM = ['empty', 'waiting', 'setup'];
const str = (v: unknown) => (typeof v === 'string' ? v : '');
/** What happened, and a short code to tell Claude. Error texts can hold data, so only their kind shows. */
const why = (e: unknown): [string, string] => {
  if (typeof e === 'string') return [e, ''];
  if (e instanceof DriveError) return [e.why, e.detail];
  const code = (e as { code?: string } | null)?.code ?? '';
  if (/popup-blocked/.test(code)) return ['popup', ''];
  if (/closed|cancelled/.test(code)) return ['closed', ''];
  return [code.includes('network') ? 'network' : 'other', code || (e instanceof Error ? e.name : 'unknown')];
};
/** Used only when no phone saved the currency. */
const guess = () => { try { return /-BR$/.test(navigator.language) || Intl.DateTimeFormat().resolvedOptions().timeZone === 'America/Sao_Paulo' ? 'BRL' : 'USD'; } catch { return 'USD'; } };
const when = (t: string) => (t ? new Date(t).toLocaleString(LOCALE, { month: 'short', day: 'numeric', hour: 'numeric', minute: '2-digit' }) : '');

/** Personal data of one login, or one family group. */
export type Place = { kind: 'personal'; name: string; space: Space } | { kind: 'group'; name: string; record: GroupRecord };
export const placeId = (p: Place) => (p.kind === 'group' ? p.record.group : p.space.id);
/** What the Google window gave. The places hold group keys, so they live in this tab's memory only. */
export interface Session { token: string; places: Place[]; /** This Drive has no Nituva data yet, so the person may start here. */ fresh?: boolean }
export interface Opened extends Real { place: Place; readAt: Date; sentAt: string; missing: number; /** For people who may save: this data can be changed here. */ saver?: Saver; /** For the owner of a group in Google Drive: lets one Google account in and gives back the secret part of its link. */ invite?: (email: string, key: string) => Promise<string>; /** The same person's page also fills the places of people who see only a part. */ owner?: Owner; /** This login sees only a part of the group. */ limited?: Limited }
export interface Limited { rights: Rights; /** What the owner's side worked out for each month. */ months: Record<string, View>; tables: Tables; /** The owner's name. */ from: string }

export function Door({ me, session, target, invited, onInvite, onOpen, onSample }: { me: Me; session?: Session | null; target?: Place; /** Someone opened an invite link. */ invited?: Invite | null; onInvite: (i: Invite | null) => void; onOpen: (r: Opened, s: Session) => void; onSample: () => void }) {
  const [ready, setReady] = useState(!!me.connect);
  const [busy, setBusy] = useState('');
  /** A place was chosen, so its screens are on the way. True from the first frame after a switch. */
  const [back] = useState(() => (!session && !invited && connected(me)));
  const [opening, setOpening] = useState(!!(session && target) || !!back);
  const [[error, detail], setError] = useState<[string, string]>(['', '']);
  const [looking, setLooking] = useState(false);
  const [part, setPart] = useState(0);
  const [choice, setChoice] = useState<Session | null>(session ?? null);
  const canSave = me.features.includes('save'), canJoin = !!me.id && me.features.includes('save-group');
  const [starting, setStarting] = useState(false), [pasting, setPasting] = useState(false);
  const load = () => import('./google');
  useEffect(() => { if (me.connect) return; load().then((g) => g.prepare()).then(() => setReady(true), (e) => setError(why(e))); }, []);

  const open = async (place: Place, from: Session) => {
    const progress = (done: number, all: number) => setPart(all ? done / all : 1);
    setOpening(true);
    if (me.id) keepPlace(me.id, placeId(place));
    setBusy(place.kind === 'group' ? tr('Opening {0}…', place.name) : tr('Reading your data…'));
    if (place.kind === 'group') {
      const part = isPart(place.record), copy = part ? await readPart(place.record, from.token) : await readGroup(place.record, from.token, progress), { tables, last, missing } = copy, id = place.record.group;
      const owner = str(tables.groups?.get(id)?.owner_uid), row = [...(tables.group_members?.values() ?? [])].find((r) => str(r.uid) === me.id), to = owner === me.id ? undefined : placeOf(row);
      // The owner moved this person: into a place of their own, or back to the whole group.
      if (to && folderOf(to.record) !== folderOf(place.record) && canJoin) { setOpening(false); setBusy(''); return onInvite({ record: to.record, from: to.from, move: true }); }
      // The group says this person is out. Google may still open the files until the owner's Nituva closes them.
      if (row && owner !== me.id && (row.is_removed === true || row.is_removed === 1)) { if (canJoin) void forgetGroup(id, me.id!, from.token).catch(() => {}); throw 'left'; }
      // The list of places shows the name that the group has now.
      const called = str(tables.groups?.get(id)?.name);
      if (!part && canJoin && called && called !== place.record.name) void remember({ ...place.record, name: called }, me.id!, from.token, (u, i) => fetch(u, i)).catch(() => {});
      // Never the whole group for someone who may not see it, and never a part as if it were the group.
      const rights = readRights(row?.access), view = part ? readView(tables.groups?.get(id)?.part_view) : undefined;
      if (owner !== me.id && (part || isLimited(row?.access)) && !(part && rights && view)) throw 'setup';
      const device = me.features.includes('save-group') && me.id ? await browserDevice(me.id) : '', member = device && !missing ? memberOf(copy, id, me.id!, device) : undefined;
      const box = groupBox(place.record, copy), saver = member && new Saver(tables, me.id!, renewing(box, me), from.token, member, device, 1500, lastSeq(copy, device));
      let mine: Owner | undefined;
      if (saver && owner === me.id) {
        mine = { record: place.record, copy, saver, box, pending: await readPending(await listFiles(from.token), id, from.token), me: { id: me.id, name: me.name }, today: todayIso(), data: () => realData(tables, guess(), id).data, token: async () => (await quietKey(me)) || from.token, fetcher: (u, i) => fetch(u, i) };
        // What people with a part of the group wrote. When it can not be read now, the open page tries again and says so.
        await collect(mine).catch(() => {});
      }
      return onOpen({ ...realData(tables, guess(), id), place, readAt: new Date(), sentAt: last, missing, saver, owner: mine, invite: mine && ((email, key) => giveAccess(place.record, copy, email, me.name, key, undefined, (cloud) => letBack(saver!, cloud))), limited: part && rights && view ? { rights, months: view.months, tables, from: str([...(tables.group_members?.values() ?? [])].find((r) => str(r.uid) === owner)?.name) } : undefined }, from);
    }
    if (place.space.waiting) throw 'waiting';
    const tables = await readSpace(place.space, from.token, progress);
    const saver = canSave && !place.space.missing ? new Saver(tables, place.space.id, renewing(personalBox(place.space.id, place.space.generation), me), from.token) : undefined;
    onOpen({ ...realData(tables, guess()), place, readAt: new Date(), sentAt: place.space.last, missing: place.space.missing, saver }, from);
  };
  const run = async (work: () => Promise<void>) => {
    setError(['', '']); setPart(0); setLooking(false);
    try { await work(); } catch (e) { const [w, d] = why(e); setError([w, d]); setBusy(''); setOpening(false); if (w === 'sign_in') dropKey(); if (w === 'sign_in' || w === 'exists') setChoice(null); }
  };
  /** `quiet`: with the connection from before. Google's window opens only from a click. */
  const connect = (key = '', quiet = false) => run(async () => {
    setBusy(key || quiet ? tr('Opening your data…') : tr('Waiting for Google…'));
    const token = key || (quiet ? await quietKey(me) : await askKey(me));
    if (!token) throw 'ended';
    setLooking(true);
    setBusy(tr('Looking for your data…'));
    const files = await listFiles(token), spaces = spacesOf(files), records = await readRecords(files, me.id, token);
    // The newest login comes first. Another one that is newer than this login may be the one the phone uses now, so ask.
    const mine = spaces.length === 1 || spaces[0]?.id === me.id ? [spaces[0]] : spaces;
    const places: Place[] = [...mine.filter(Boolean).map((space, k): Place => ({ kind: 'personal', space, name: mine.length === 1 ? tr('Personal') : tr('Personal, login {0}{1}', k + 1, space.id === me.id ? tr(' (this one)') : '') })), ...records.map((record): Place => ({ kind: 'group', record, name: record.name || tr('Family group') }))];
    const fresh = !spaces.length && !!me.id && canSave && isEmpty(files, me.id);
    if (!places.length && fresh) { setBusy(''); setOpening(false); setStarting(true); return setChoice({ token, places, fresh }); }
    if (!places.length) throw 'empty';
    const now = { token, places, fresh };
    const last = me.id ? lastPlace(me.id) : '', again = places.length === 1 && !fresh ? places[0] : places.find((p) => placeId(p) === last);
    // When it does not open, the person can still choose another one.
    if (places.length > 1 || fresh) setChoice(now);
    if (again) return open(again, now);
    setOpening(false);
    setBusy('');
    setChoice(now);
  });

  // One effect only, and once: with a key from before, or a place that was just chosen.
  const began = useRef(false);
  useEffect(() => { if (began.current) return; began.current = true; if (session && target) run(async () => open(target, { ...session, token: (await quietKey(me)) || session.token })); else if (back) connect('', true); }, []);

  const start = (currency: string, cents: number) => run(async () => {
    setOpening(true);
    setBusy(tr('Making your space in Google Drive…'));
    const now = { token: choice!.token, places: [...spacesOf(await begin(me.id!, startRows(currency, cents), choice!.token)).filter((s) => s.id === me.id).map((space): Place => ({ kind: 'personal', space, name: tr('Personal') })), ...choice!.places] };
    await open(now.places[0], now);
  });

  const progress = <><div className="row"><span className="b">{busy || tr('Opening…')}</span><span className="sp" />{part > 0 && <span className="mut">{Math.round(part * 100)}%</span>}</div><div className={`bar ${part ? '' : 'idle'}`} style={{ marginTop: 10 }}><i style={{ width: part ? `${part * 100}%` : '35%' }} /></div></>;
  if (opening) return <HomeSkeleton note={progress} />;
  if (invited && canJoin) return <Join me={me} invite={invited} onBack={() => onInvite(null)} onDone={(group, key) => { keepPlace(me.id!, group); onInvite(null); void connect(key); }} />;
  if (choice?.fresh && starting) return <Start guess={guess()} error={error && SAY[error]} onStart={start} onBack={() => { setError(['', '']); setStarting(false); if (!choice.places.length) setChoice(null); }} />;
  return (
    <main className="door"><div className="doorbox">
      <div className="row"><Mark s={40} /><span className="t-lg">Nituva</span></div>
      <div><h1 className="t-lg">{canSave ? tr('Use your own data') : tr('See your own data')}</h1><p className="mut">{canSave ? tr('Nituva opens the copy that your phone keeps in your Google Drive. New here? You can start on this page.') : tr('Nituva opens the copy that your phone keeps in your Google Drive.')}</p></div>
      <ul className="facts">
        <li><Icon n="eye" />{canSave ? tr('You can see it and change it. Changes go to your Drive, and your phone gets them at its next sync.') : tr('Only for viewing. Nothing changes on your phone or in your Drive.')}</li>
        <li><Icon n="shield-check" />{trx('It goes from Google straight to this tab. {0}', me.connect ? tr('This browser stays connected for up to 60 days, or until you log out. Our server only helps to renew the connection.') : tr('This browser stays connected for about an hour, or until you log out.'))}</li>
        <li><Icon n="cloud" />{tr('Nituva can open only its own files, not the rest of your Drive.')}</li>
      </ul>
      {error && <div className={`bn lines ${CALM.includes(error) ? 'm' : 'a'}`} role="alert"><span className={CALM.includes(error) ? 'acc' : 'am'}><Icon n="info" /></span><span className="sp">{SAY[error]}{detail && <span className="xs mut" style={{ display: 'block' }}>{trx('Code: {0}', detail)}</span>}</span></div>}
      {choice && !busy ? <><p className="b">{tr('What do you want to open?')}</p>{choice.places.map((p) => <button key={placeId(p)} type="button" className="opt" onClick={() => run(() => open(p, choice))}><span><b style={{ display: 'block' }}>{p.name}</b><span className="xs mut">{p.kind === 'group' ? tr('Family group') : p.space.last ? tr('Last change sent {0}', when(p.space.last)) : tr('Your own data')}</span></span></button>)}{choice.fresh && <button type="button" className="opt" onClick={() => setStarting(true)}><span><b style={{ display: 'block' }}>{tr('Start my own space')}</b><span className="xs mut">{tr('Personal, only for you')}</span></span></button>}</>
        : busy ? <><div role="status">{progress}</div>{looking && <PlacesSkeleton />}</>
          : <Button look="w" icon="cloud" onClick={() => connect()} disabled={!ready && !error}>{me.id && lastPlace(me.id) ? tr('Open my data again') : tr('Connect Google Drive')}</Button>}
      {!busy && canJoin && (pasting ? <LinkField onInvite={onInvite} /> : <Button look="w q" icon="users" onClick={() => setPasting(true)}>{tr('I have an invite link')}</Button>)}
      {invited && !canJoin && <div className="bn lines a" role="alert"><span className="am"><Icon n="info" /></span><span className="sp">{tr('You opened an invite to a family group. Joining on the website is not on for your account yet. Ask the person who invited you.')}</span></div>}
      {!busy && <Button look="w q" onClick={onSample}>{tr('Use made-up data')}</Button>}
    </div></main>
  );
}
