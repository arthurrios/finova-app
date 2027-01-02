// Inviting into a family group that is in Google Drive, and joining one. The same link and the same steps as the phone
// apps (DriveGroupInvite, DriveGroupCloud.swift, GroupDriveService.swift). The link holds the group's key: it stays in this
// tab's memory and is never logged or sent to our server.
import { API, DriveError, get, listFiles, type DriveFile, type Fetch } from './drive';
import { bytes, readGroup, type GroupCopy, type GroupRecord } from './group';
import { groupBox, lastSeq } from './groupsave';
import { isPart, folderOf, readPart } from './private';
import { isLimited, readRights, sorted, switchesOf } from './rights';
import { Saver, upload } from './save';
import { derived, type Change } from './write';

const FETCH: Fetch = (u, i) => fetch(u, i), ID = /^[\w-]+$/, MOST = 6;
const str = (v: unknown) => (typeof v === 'string' ? v : '');
const url64 = (text: string) => btoa(String.fromCharCode(...new TextEncoder().encode(text))).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');
const plain64 = (s: string) => { const b = s.replace(/-/g, '+').replace(/_/g, '/'); return b + '='.repeat((4 - (b.length % 4)) % 4); };

export interface Invite { record: GroupRecord; from: string; /** Only for someone who sees a part: what the owner chose. */ access?: string; /** Not a link: the owner moved someone who is in the group already. */ move?: boolean }

/** The part after "#". No server ever gets it. */
export const fragmentOf = (r: GroupRecord, from: string, access?: string) => `d2.${url64(JSON.stringify({ g: r.group, f: r.place, o: r.owner, e: r.current, k: r.keys[r.current].replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, ''), n: r.name, on: from, ...(access ? { a: access } : {}) }))}`;

/** Reads a whole link, or only its last part. null: not an invite that this page can open. */
export function readInvite(text: string): Invite | null {
  const code = /(?:^|#)d2\.([\w-]+)\s*$/.exec(text.trim())?.[1];
  if (!code) return null;
  try {
    const p = JSON.parse(new TextDecoder().decode(bytes(plain64(code)))) as Record<string, unknown>, key = plain64(str(p.k)), ids = str(p.f).startsWith('slots:') ? str(p.f).slice(6).split(',') : [];
    if (!str(p.g) || !str(p.o) || !Number.isInteger(p.e) || bytes(key).length !== 32 || ids.length < 2 || !ids.every((x) => ID.test(x))) return null;
    return { record: { group: str(p.g), name: str(p.n).slice(0, 60), place: str(p.f), owner: str(p.o), keys: { [String(p.e)]: key }, current: p.e as number }, from: str(p.on).slice(0, 60), ...(ids.length === 3 && str(p.a) ? { access: str(p.a) } : {}) };
  } catch { return null; }
}

export async function send(method: string, path: string, body: unknown, token: string, fetcher: Fetch): Promise<Record<string, unknown>> {
  let r: Response;
  try { r = await fetcher(`https://www.googleapis.com/${path}`, { method, headers: { authorization: `Bearer ${token}`, 'content-type': 'application/json' }, ...(body == null ? {} : { body: typeof body === 'string' ? body : JSON.stringify(body) }) }); } catch { throw new DriveError('network', 'no answer'); }
  const text = await r.text();
  if (r.ok) return text ? (JSON.parse(text) as Record<string, unknown>) : {};
  const why = /"reason":\s*"(\w+)"/.exec(text)?.[1] ?? '', detail = `${r.status} ${why}`.trim();
  if (r.status === 401) throw new DriveError('sign_in', detail);
  // Google does not know this address, or does not let this account share.
  if (r.status === 400 || (r.status === 403 && !/rateLimit/i.test(why))) throw new DriveError('share', detail);
  throw new DriveError('network', detail);
}
export const whoAmI = async (token: string, fetcher: Fetch) => str((JSON.parse(await get(`${API.replace('/files', '/about')}?fields=user(permissionId)`, token, fetcher)) as { user?: { permissionId?: string } }).user?.permissionId);
const props = async (id: string, token: string, fetcher: Fetch) => (JSON.parse(await get(`${API}/${encodeURIComponent(id)}?fields=id,appProperties`, token, fetcher)) as DriveFile).appProperties ?? {};
const slotsOf = (r: GroupRecord) => r.place.slice(6).split(',').slice(1);

/**
 * The owner gives one Google account the group's files, and a file of its own to write in. Gives back the link.
 * Google sends no e-mail: the owner sends the link.
 */
export async function invite(record: GroupRecord, copy: GroupCopy, email: string, from: string, token: string, fetcher: Fetch = FETCH, /** Google's id of who got in. */ seen?: (cloud: string) => void): Promise<string> {
  if ((await whoAmI(token, fetcher)) !== record.owner) throw new DriveError('owner');
  const folder = record.place.slice(6).split(',')[0], first = slotsOf(record)[0], base = `drive/v3/files/${folder}/permissions`;
  const people = async () => ((await send('GET', `${base}?fields=permissions(id)&pageSize=100`, null, token, fetcher)).permissions as { id: string }[] | undefined) ?? [];
  const before = new Set((await people()).map((p) => p.id));
  const person = str((await send('POST', `${base}?sendNotificationEmail=false&fields=id`, { type: 'user', role: 'writer', emailAddress: email }, token, fetcher)).id);
  if (!person) throw new DriveError('share', 'no id');
  const ids = async () => { const p = await props(first, token, fetcher), more = Object.keys(p).filter((k) => /^more\d+$/.test(k)).sort((a, b) => Number(a.slice(4)) - Number(b.slice(4))).map((k) => p[k]); return [...new Set([...slotsOf(record), ...more.filter((x) => ID.test(x))])]; };
  try {
    if ((await people()).length > MOST) throw new DriveError('crowd');
    const all = await ids(), held = await Promise.all(all.map(async (id) => ({ id, person: (await props(id, token, fetcher)).person ?? '' })));
    if (!held.some((s) => s.person === person)) {
      const free = held.find((s) => !s.person);
      if (free) await send('PATCH', `drive/v3/files/${free.id}`, { appProperties: { person } }, token, fetcher);
      else {
        const n = all.length + 1, made = str((await send('POST', 'drive/v3/files?fields=id', { name: `Nituva ${n}`, mimeType: 'application/json', parents: [folder], appProperties: { kind: 'later', person } }, token, fetcher)).id);
        await send('PATCH', `upload/drive/v3/files/${made}?uploadType=media&fields=id`, '', token, fetcher);
        await send('PATCH', `drive/v3/files/${first}`, { appProperties: { [`more${n}`]: made } }, token, fetcher);
      }
    }
  } catch (e) {
    // Without a file of their own they must not keep the others. Someone who was already in stays in.
    if (!before.has(person)) await send('DELETE', `${base}/${person}`, null, token, fetcher).catch(() => {});
    throw e;
  }
  seen?.(person);
  const current = Math.max(...copy.keys.keys()), key = btoa(String.fromCharCode(...copy.keys.get(current)!));
  return fragmentOf({ ...record, name: str(copy.tables.groups?.get(record.group)?.name) || record.name, place: `slots:${[folder, ...(await ids())].join(',')}`, keys: { [current]: key }, current }, from);
}

const records = async (group: string, account: string, token: string, fetcher: Fetch) => (await listFiles(token, fetcher)).filter((f) => f.appProperties?.kind === 'group-access' && f.appProperties.group === group && f.appProperties.space === account);
/** This person is not in the group any more: their Drive keeps no key of it. */
export async function forgetGroup(group: string, account: string, token: string, fetcher: Fetch = FETCH) { for (const f of await records(group, account, token, fetcher)) await send('DELETE', `drive/v3/files/${f.id}`, null, token, fetcher); }

/** The files of the group that Google does not open for this person yet. They must choose them once in Google's list. */
export async function closedFiles(record: GroupRecord, token: string, fetcher: Fetch = FETCH): Promise<string[]> {
  const found = await Promise.all(slotsOf(record).map(async (id) => {
    try {
      const f = JSON.parse(await get(`${API}/${encodeURIComponent(id)}?fields=id,trashed,owners(permissionId)`, token, fetcher)) as { trashed?: boolean; owners?: { permissionId?: string }[] };
      // A link can say anything. Google says whose files these really are.
      if (!f.trashed && f.owners?.[0]?.permissionId !== record.owner) throw new DriveError('stranger');
      return f.trashed ? id : '';
    } catch (e) {
      if (e instanceof DriveError && (e.why === 'permission' || (e.why === 'file' && e.detail.startsWith('404')))) return id;
      throw e;
    }
  }));
  return found.filter(Boolean);
}

/** What a phone gives someone new: their own transactions, budgets and allocations. Only the owner can change it. */
export const START = Object.fromEntries(['budgets', 'cards', 'transactions'].flatMap((k) => ['create', 'deleteAll', 'deleteOwn', 'editAll', 'editOwn'].map((a) => [`${k}.${a}`, k !== 'cards' && !a.endsWith('All')])).concat([['members.invite', false], ['members.remove', false], ['publishesPersonalLedger', false]]));

/** Puts this person in the group and remembers the group in their own hidden folder. Safe to do again. */
export async function join(inv: Invite, me: { id: string; name: string }, device: string, token: string, fetcher: Fetch = FETCH, now = Date.now()): Promise<GroupRecord> {
  const { record } = inv, part = isPart(record), cloud = await whoAmI(token, fetcher), copy = part ? await readPart(record, token, fetcher) : await readGroup(record, token, () => {}, fetcher), group = copy.tables.groups?.get(record.group);
  if (!group) throw new DriveError('waiting');
  const row = [...(copy.tables.group_members?.values() ?? [])].find((r) => str(r.uid) === me.id), rights = part ? readRights(inv.access) : undefined, changes: Change[] = [];
  if (row?.is_removed === true || row?.is_removed === 1) throw new DriveError('removed');
  // The others check each change against the account in this row, and in iCloud that is another one. So they can look, and change things on their iPhone.
  const looks = !!row && cloud !== record.owner && str(row.cloud_id).startsWith('_');
  if (looks && (part || isLimited(row!.access))) throw new DriveError('icloud');
  if (!row) {
    if (cloud === record.owner) throw new DriveError('login');
    // A part never counts as the whole group, so without the owner's choice there is nothing to show.
    if (part && !rights) throw new DriveError('waiting');
    changes.push({ t: 'group_members', id: derived(`groupmember|${record.group}|${me.id}`), v: { uid: me.id, name: me.name, role: 'member', permissions: rights ? switchesOf(rights, false) : JSON.stringify(START), publishes: false, device_ids: JSON.stringify([device]), cloud_id: cloud, is_removed: false, joined_at: Math.floor(now / 1000), _deleted: false, ...(rights ? { access: inv.access!, family_notes: sorted({ at: folderOf(record) }) } : {}) } });
  } else if (!looks && cloud !== record.owner && (part || str(row.place))) {
    // The owner's page waits for this word before it closes the place they come from.
    const notes = (() => { try { return (JSON.parse(str(row.family_notes)) as Record<string, unknown>) ?? {}; } catch { return {}; } })(), phones = (() => { try { return JSON.parse(str(row.device_ids)) as string[]; } catch { return []; } })();
    if (notes.at !== folderOf(record) || !phones.includes(device)) changes.push({ t: 'group_members', id: derived(`groupmember|${record.group}|${me.id}`), v: { family_notes: sorted({ ...notes, at: folderOf(record) }), device_ids: JSON.stringify([...new Set([...phones, device])].sort()) } });
  }
  if (changes.length) {
    const saver = new Saver(copy.tables, me.id, groupBox(record, copy, fetcher), token, undefined, device, 1e9, lastSeq(copy, device));
    saver.apply(changes);
    await saver.send();
    if (saver.status.state === 'stopped') throw new DriveError(saver.status.why as DriveError['why']);
  }
  const keys = Object.fromEntries([...copy.keys].map(([n, k]) => [String(n), btoa(String.fromCharCode(...k))])), full: GroupRecord = { ...record, name: str(group.name) || record.name, keys, current: Math.max(...copy.keys.keys()) };
  await remember(full, me.id, token, fetcher);
  return full;
}

/** The same small record that an iPhone leaves there, so the next visit and another browser find the group. */
export async function remember(r: GroupRecord, account: string, token: string, fetcher: Fetch) {
  const text = JSON.stringify({ current: r.current, group: r.group, keys: r.keys, name: r.name, owner: r.owner, place: r.place, v: 1 });
  const rev = [...new Uint8Array(await crypto.subtle.digest('SHA-256', new TextEncoder().encode(text)))].slice(0, 8).map((b) => b.toString(16).padStart(2, '0')).join('');
  const old = await records(r.group, account, token, fetcher);
  if (!old.some((f) => f.appProperties?.rev === rev)) await upload(`${account}.group.${r.group}.json`, { space: account, kind: 'group-access', group: r.group, rev }, text, 'application/json', token, fetcher);
  // Who sees only a part keeps no key of the whole group.
  if (isPart(r)) for (const f of old.filter((x) => x.appProperties?.rev !== rev)) await send('DELETE', `drive/v3/files/${f.id}`, null, token, fetcher);
}
