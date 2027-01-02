// The life of a family group in Google Drive: making one, leaving it, removing someone and deleting it. The same steps and
// the same files as the phones (GroupDriveService, DriveGroupRestBackend), so a phone can go on where the web stopped.
import { clocksOf, DriveError, type Fetch, type Row, type Tables } from './drive';
import type { GroupCopy, GroupRecord } from './group';
import { groupBox } from './groupsave';
import { forgetGroup, fragmentOf, remember, send, whoAmI } from './invite';
import { folderOf, memberId, placeOf, type Owner } from './private';
import { rightsOf, rightsText, switchesOf } from './rights';
import { Saver } from './save';
import { make, seconds, type Change } from './write';

const FETCH: Fetch = (u, i) => fetch(u, i), str = (v: unknown) => (typeof v === 'string' ? v : ''), yes = (v: unknown) => v === true || v === 1;
/** The owner and five people, as in the Family plan. */
const SLOTS = 6;
export const NAME_MOST = 40;
/** Already gone is fine. */
const quiet = (e: unknown) => { if (!(e instanceof DriveError && e.detail.startsWith('404'))) throw e; };
const trash = (folder: string, token: string, fetcher: Fetch) => send('PATCH', `drive/v3/files/${folder}`, { trashed: true }, token, fetcher).catch(quiet);
const shut = (folder: string, person: string, token: string, fetcher: Fetch) => send('DELETE', `drive/v3/files/${folder}/permissions/${person}`, null, token, fetcher).catch(quiet);

/** A new group that belongs to this login, in its own Google Drive: a folder with six files, a key, and the owner in it. */
export async function makeGroup(name: string, currency: string, me: { id: string; name: string }, device: string, token: string, fetcher: Fetch = FETCH): Promise<GroupRecord> {
  const cloud = await whoAmI(token, fetcher), group = crypto.randomUUID().toUpperCase(), title = name.trim().slice(0, NAME_MOST);
  if (!cloud) throw new DriveError('sign_in');
  const file = async (body: object) => { const id = str((await send('POST', 'drive/v3/files?fields=id', body, token, fetcher)).id); if (!id) throw new DriveError('network', 'no file'); return id; };
  const folder = await file({ name: `Nituva – ${title}`, mimeType: 'application/vnd.google-apps.folder', appProperties: { nituvaGroup: '1', groupId: group } });
  try {
    const slots = await Promise.all(Array.from({ length: SLOTS }, async (_, k) => {
      const id = await file({ name: `Nituva ${k + 1}`, mimeType: 'application/json', parents: [folder], appProperties: { kind: 'slot', nituvaSlot: String(k + 1), groupId: group, folder, person: k ? '' : cloud } });
      // A file always has a first version, written by the owner.
      await send('PATCH', `upload/drive/v3/files/${id}?uploadType=media&fields=id`, '', token, fetcher);
      return id;
    }));
    const key = crypto.getRandomValues(new Uint8Array(32)), record: GroupRecord = { group, name: title, place: `slots:${[folder, ...slots].join(',')}`, owner: cloud, keys: { 0: btoa(String.fromCharCode(...key)) }, current: 0 };
    const copy: GroupCopy = { tables: {}, texts: [], keys: new Map([[0, key]]), slots: [{ id: slots[0], person: cloud }], last: '', missing: 0 };
    const saver = new Saver(copy.tables, me.id, groupBox(record, copy, fetcher), token, undefined, device, 1e9), now = seconds();
    saver.apply([
      make('groups', group, { name: title, currency, owner_uid: me.id, created_at: now }),
      make('group_members', memberId(group, me.id), { uid: me.id, name: me.name, role: 'owner', permissions: switchesOf(rightsOf('partner'), false).replace('"members.remove":false', '"members.remove":true'), publishes: false, device_ids: JSON.stringify([device]), cloud_id: cloud, is_removed: false, joined_at: now }),
    ]);
    await saver.send();
    if (saver.status.state === 'stopped') throw new DriveError(saver.status.why as DriveError['why']);
    await remember(record, me.id, token, fetcher);
    return record;
  } catch (e) {
    // Half a group is of no use.
    await trash(folder, token, fetcher).catch(() => {});
    await forgetGroup(group, me.id, token, fetcher).catch(() => {});
    throw e;
  }
}

/** For the owner's own Android phone: the phone has no key of a group that was made here. */
export const ownLink = (r: GroupRecord, copy: GroupCopy, name: string) => { const current = Math.max(...copy.keys.keys()); return `https://nituva.com/join#${fragmentOf({ ...r, keys: { [current]: btoa(String.fromCharCode(...copy.keys.get(current)!)) }, current }, name)}`; };

/** Marks someone as out. What they added stays. */
export const outRow = (group: string, uid: string): Change[] => [{ t: 'group_members', id: memberId(group, uid), v: { is_removed: true, photo: null } }];
/** The saver sends it with the rights of the group's own rules, which the caller checked. */
export async function sendOut(saver: Saver, rows: Change[], token: string) {
  saver.relay(saver.stamp(rows));
  await saver.send(token);
  if (saver.status.state === 'stopped') throw new DriveError(saver.status.why as DriveError['why']);
}

/** The owner gives a new link for the whole group to someone who was out: they are in again, and see what the owner chose now. */
export function letBack(saver: Saver, cloud: string) {
  for (const [id, r] of saver.tables.group_members ?? []) if (yes(r.is_removed) && str(r.cloud_id) === cloud) saver.relay(saver.stamp([{ t: 'group_members', id, v: { is_removed: false, place: null, ...(str(r.access) ? { access: rightsText(rightsOf('partner')), permissions: switchesOf(rightsOf('partner'), false) } : {}) } }]));
}

/** This person leaves: the group knows it, Google closes the files for them, and their Drive forgets the key. `saver`: missing for someone who only looks. */
export async function leaveGroup(record: GroupRecord, me: string, saver: Saver | undefined, token: string, fetcher: Fetch = FETCH) {
  const cloud = await whoAmI(token, fetcher);
  if (!cloud || cloud === record.owner) throw new DriveError('owner');
  const row = saver?.tables.group_members?.get(memberId(record.group, me));
  if (saver && row && !yes(row.is_removed)) await sendOut(saver, outRow(record.group, me), token);
  await shut(folderOf(record), cloud, token, fetcher);
  await forgetGroup(record.group, me, token, fetcher);
}

interface Kept { get(k: string): string | null; set(k: string, v: string): void }
const browser: Kept = { get: (k) => { try { return localStorage.getItem(k); } catch { return null; } }, set: (k, v) => { try { localStorage.setItem(k, v); } catch { /* it looks again next time */ } } };
/** The owner's page: whoever was removed loses the group's files, and what is saved from then on has a new key. */
export async function closeOut(o: Owner, kept = browser): Promise<void> {
  const group = o.record.group, mark = `nituva-out-${group}`, folder = folderOf(o.record), rows = [...(o.saver.tables.group_members?.values() ?? [])];
  // People in iCloud are taken out by the owner's iPhone.
  const out = rows.filter((r) => yes(r.is_removed) && str(r.cloud_id) && !str(r.cloud_id).startsWith('_')), known = new Set((kept.get(mark) ?? '').split(',').filter(Boolean)),
    // With the moment of the removal: someone who came back and was removed again is looked at again, also when this page missed it.
    once = (r: Row) => `${str(r.cloud_id)}@${clocksOf(r)?.is_removed ?? ''}`, open = out.filter((r) => !known.has(once(r)));
  if (open.length) {
    const token = await o.token(), people = ((await send('GET', `drive/v3/files/${folder}/permissions?fields=permissions(id)&pageSize=100`, null, token, o.fetcher)).permissions as { id: string }[] | undefined) ?? [];
    let closed = false;
    for (const r of open) {
      const cloud = str(r.cloud_id), part = placeOf(r);
      if (people.some((p) => p.id === cloud)) { await shut(folder, cloud, token, o.fetcher); closed = true; }
      if (part?.zone.startsWith('GroupPart-')) await trash(folderOf(part.record), token, o.fetcher);
    }
    if (closed) await o.box.rotate(token);
  }
  const now = out.map(once).sort().join(',');
  if (now !== [...known].sort().join(',')) kept.set(mark, now);
}

/** A group whose main place is iCloud: only an iPhone can delete it. */
export const fromICloud = (tables: Tables, group: string) => { const g = tables.groups?.get(group), owner = tables.group_members?.get(memberId(group, str(g?.owner_uid))); return !!str(g?.also_in) || str(owner?.cloud_id).startsWith('_'); };
/** The owner deletes the group for everyone. The files wait in the owner's Drive trash for 30 days. */
export async function deleteGroup(o: Owner): Promise<void> {
  const token = await o.token(), group = o.record.group;
  if (fromICloud(o.saver.tables, group)) throw new DriveError('owner');
  const parts = [...(o.saver.tables.group_members?.values() ?? [])].map((r: Row) => placeOf(r)).filter((p) => p?.zone.startsWith('GroupPart-')).map((p) => folderOf(p!.record));
  await trash(folderOf(o.record), token, o.fetcher);
  for (const f of [...parts, ...o.pending.map((p) => folderOf(p.part))]) await trash(f, token, o.fetcher).catch(() => {});
  for (const p of o.pending) await send('DELETE', `drive/v3/files/${p.file}`, null, token, o.fetcher).catch(() => {});
  await forgetGroup(group, o.me.id, token, o.fetcher);
}
