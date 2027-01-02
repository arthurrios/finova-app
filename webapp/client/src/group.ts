// Reads a family group that its owner keeps in Google Drive (docs/sync-wire-format.md, "A group on the website").
// The record with the group's keys stays in this tab's memory. It is never logged, stored or sent. Only reading: groupsave.ts saves.
import { API, DriveError, get, merge, spacesOf, type DriveFile, type Fetch, type Tables } from './drive';

export interface GroupRecord { group: string; name: string; place: string; owner: string; keys: Record<string, string>; current: number }
export interface GroupCopy { tables: Tables; /** When a phone last wrote one of its files. */ last: string; /** Files that could not be read or trusted, and entries that wait for an earlier one. */ missing: number; /** What saving needs: the same texts with where each one was, the keys, and whose file is whose. */ texts: { text: string; slot: string; from: string; device: string; seq: number }[]; keys: Keys; slots: { id: string; person: string }[] }
export interface Entry { id: string; name: string; properties: Record<string, string>; data: string }
export interface Slot { version: number; entries?: Entry[]; gone?: string[] }
export type Keys = Map<number, Uint8Array<ArrayBuffer>>;

export const bytes = (b64: string) => Uint8Array.from(atob(b64), (c) => c.charCodeAt(0));
const json = <T>(text: string): T => { try { return JSON.parse(text) as T; } catch { throw new DriveError('file'); } };
const ID = /^[\w-]+$/;

/** The groups this login can open: one small record each, in the hidden folder. */
export async function readRecords(files: DriveFile[], account: string | undefined, token: string, fetcher: Fetch = fetch): Promise<GroupRecord[]> {
  const mine = files.filter((f) => f.appProperties?.kind === 'group-access');
  const own = mine.filter((f) => f.appProperties?.space === account);
  const newest = [...(own.length ? own : mine)].sort((a, b) => (b.createdTime ?? '').localeCompare(a.createdTime ?? ''));
  const first = newest.filter((f, k) => newest.findIndex((x) => x.appProperties?.group === f.appProperties?.group) === k);
  const out = await Promise.all(first.map(async (f) => json<GroupRecord & { v: number }>(await get(`${API}/${encodeURIComponent(f.id)}?alt=media`, token, fetcher))));
  return out.filter((r) => r.v === 1 && r.group && r.keys && typeof r.place === 'string').sort((a, b) => a.name.localeCompare(b.name));
}

/** Opens what a phone sealed: NVG1, the key's number, 12 bytes of nonce, then the text with its proof. */
export async function unseal(data: Uint8Array<ArrayBuffer>, group: string, purpose: string, keys: Keys): Promise<Uint8Array<ArrayBuffer>> {
  if (data.length < 36 || String.fromCharCode(...data.subarray(0, 4)) !== 'NVG1') throw new DriveError('file');
  const epoch = new DataView(data.buffer, data.byteOffset).getUint32(4), raw = keys.get(epoch);
  if (!raw) throw new DriveError('group', 'no key');
  const key = await crypto.subtle.importKey('raw', raw, 'AES-GCM', false, ['decrypt']);
  try {
    return new Uint8Array(await crypto.subtle.decrypt({ name: 'AES-GCM', iv: data.subarray(8, 20), additionalData: new TextEncoder().encode(`nituva-group|${group}|${epoch}|${purpose}`) }, key, data.subarray(20)));
  } catch { throw new DriveError('file', 'seal'); }
}
export async function unpack(plain: Uint8Array<ArrayBuffer>): Promise<string> {
  if (plain[0] !== 1) return new TextDecoder().decode(plain);
  try { return await new Response(new Blob([plain.subarray(1)]).stream().pipeThrough(new DecompressionStream('deflate-raw'))).text(); } catch { throw new DriveError('file', 'packed'); }
}
/** Keys made after the record was written. Each one is sealed with the one before it. */
async function addKeys(entries: Entry[], group: string, keys: Keys) {
  const made = entries.filter((e) => e.properties.kind === 'key').map((e) => json<{ e: number; next?: string; history?: string }>(new TextDecoder().decode(bytes(e.data)))).sort((a, b) => a.e - b.e);
  for (const k of made) {
    if (!keys.has(k.e) && k.next && keys.has(k.e - 1)) keys.set(k.e, await unseal(bytes(k.next), group, 'next-key', keys));
    if (k.history && keys.has(k.e)) for (const [n, key] of Object.entries(json<Record<string, string>>(new TextDecoder().decode(await unseal(bytes(k.history), group, 'history', keys))))) if (!keys.has(Number(n))) keys.set(Number(n), bytes(key));
  }
}

export interface Read { id: string; person: string; entries: Entry[]; at: string; more: string[] }
/** One person's file. null: nobody has it yet. 'skip': its last writer is someone else, so nothing in it counts. */
export async function readSlot(id: string, token: string, fetcher: Fetch): Promise<Read | null | 'skip'> {
  const url = `${API}/${encodeURIComponent(id)}`;
  const about = json<DriveFile>(await get(`${url}?fields=id,appProperties`, token, fetcher)), props = about.appProperties ?? {};
  if (!props.person) return null;
  type Revision = { id: string; modifiedTime?: string; lastModifyingUser?: { permissionId?: string } };
  let newest: Revision | undefined, page = '', wrote = false;
  do {
    const r = json<{ revisions?: Revision[]; nextPageToken?: string }>(await get(`${url}/revisions?pageSize=1000&fields=nextPageToken,revisions(id,modifiedTime,lastModifyingUser(permissionId))${page && `&pageToken=${encodeURIComponent(page)}`}`, token, fetcher));
    for (const x of r.revisions ?? []) wrote ||= x.lastModifyingUser?.permissionId === props.person;
    for (const x of r.revisions ?? []) if (!newest || (x.modifiedTime ?? '') >= (newest.modifiedTime ?? '')) newest = x;
    page = r.nextPageToken ?? '';
  } while (page);
  if (!newest) return 'skip';
  const theirs = newest.lastModifyingUser?.permissionId === props.person;
  if (!theirs && wrote) return 'skip';
  const text = await get(`${url}/revisions/${encodeURIComponent(newest.id)}?alt=media`, token, fetcher);
  // The owner makes each file empty. Until the person writes in it there is nothing to miss.
  if (!theirs && text.trim()) return 'skip';
  const more = Object.keys(props).filter((k) => /^more\d+$/.test(k)).map((k) => props[k]).filter((x) => ID.test(x));
  if (!text.trim()) return { id, person: props.person, entries: [], at: '', more };
  const slot = json<Slot>(text);
  if (slot.version !== 1) throw new DriveError('update');
  const gone = new Set(slot.gone);
  return { id, person: props.person, entries: (slot.entries ?? []).filter((e) => !gone.has(e.id)), at: newest.modifiedTime ?? '', more };
}

export async function readGroup(record: GroupRecord, token: string, onProgress: (done: number, all: number) => void, fetcher: Fetch = fetch): Promise<GroupCopy> {
  if (!record.place.startsWith('slots:')) throw new DriveError('update');
  const ids = record.place.slice(6).split(',').slice(1).filter((x) => ID.test(x)), slots: Read[] = [];
  let missing = 0, done = 0, refused: DriveError | null = null;
  const take = async (id: string) => {
    try {
      const s = await readSlot(id, token, fetcher);
      if (s === 'skip') missing++; else if (s) slots.push(s);
    } catch (e) {
      // Not allowed to open one person's file: say so, and read the others.
      if (!(e instanceof DriveError) || !(e.why === 'permission' || (e.why === 'file' && e.detail.startsWith('404')))) throw e;
      missing++;
      refused = e;
    }
    onProgress(++done, ids.length + 1);
  };
  await Promise.all(ids.map(take));
  const owner = () => slots.filter((s) => s.person === record.owner);
  const later = [...new Set(owner().flatMap((s) => s.more))].filter((x) => !ids.includes(x));
  await Promise.all(later.map(take));
  // Without the owner's file most of the group would be missing, and wrong numbers are worse than none.
  if (!owner().length) throw new DriveError('group', (refused as DriveError | null)?.detail ?? 'owner');

  const space = `group-${record.group}`, keys: Keys = new Map(Object.entries(record.keys).map(([n, k]) => [Number(n), bytes(k)]));
  await addKeys(owner().flatMap((s) => s.entries).filter((e) => e.properties.space === space), record.group, keys);
  const data = new Map<string, string>();
  const files = slots.flatMap((s) => s.entries.map((e) => { const id = `${s.id}/${e.id}`; data.set(id, e.data); return { id, name: e.name, createdTime: s.at, appProperties: e.properties }; }));
  const found = spacesOf(files).find((x) => x.id === space);
  if (found?.waiting) throw new DriveError('waiting');
  const texts = await Promise.all((found?.files ?? []).map(async (f) => unpack(await unseal(bytes(data.get(f.id)!), record.group, 'changes', keys))));
  onProgress(1, 1);
  const about = (k: number) => { const f = found!.files[k], p = f.appProperties ?? {}; return { slot: f.id.split('/')[0], from: p.from ?? '', device: p.device ?? '', seq: Number(p.seq) }; };
  return { texts: texts.map((text, k) => ({ text, ...about(k) })), keys, slots: slots.map(({ id, person }) => ({ id, person })), tables: merge(texts), last: slots.map((s) => s.at).sort().at(-1) ?? '', missing: missing + (found?.missing ?? 0) };
}
