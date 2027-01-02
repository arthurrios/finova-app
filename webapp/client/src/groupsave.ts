// Saves into a family group that is in Google Drive. Each person has one file there and only writes that one. A phone
// of the same person may write it at the same moment, so this follows SlotDriveFolder.swift: read the newest version,
// add to it, write it, then look for a version that came in between and put that in too. Nothing is ever taken out.
import { API, DriveError, get, type Fetch, type Row } from './drive';
import { readGroup, type Entry, type GroupCopy, type GroupRecord, type Keys, type Slot } from './group';
import { sorted } from './rights';
import { newDevice, type Box, type Member } from './save';

const UPLOAD = 'https://www.googleapis.com/upload/drive/v3/files';
const str = (v: unknown) => (typeof v === 'string' ? v : '');
export const text64 = (b: Uint8Array) => { let s = ''; for (let i = 0; i < b.length; i += 8192) s += String.fromCharCode(...b.subarray(i, i + 8192)); return btoa(s); };

/** Small first, then closed with the newest key of the group: NVG1, the key's number, 12 bytes of nonce, the text with its proof. */
export async function seal(text: string, group: string, keys: Keys): Promise<string> {
  const small = new Uint8Array(await new Response(new Blob([text]).stream().pipeThrough(new CompressionStream('deflate-raw'))).arrayBuffer()), plain = new Uint8Array(small.length + 1);
  plain[0] = 1; plain.set(small, 1);
  return close(plain, group, 'changes', Math.max(...keys.keys()), keys);
}
async function close(plain: Uint8Array<ArrayBuffer>, group: string, purpose: string, epoch: number, keys: Keys): Promise<string> {
  const key = await crypto.subtle.importKey('raw', keys.get(epoch)!, 'AES-GCM', false, ['encrypt']), iv = crypto.getRandomValues(new Uint8Array(12));
  const body = new Uint8Array(await crypto.subtle.encrypt({ name: 'AES-GCM', iv, additionalData: new TextEncoder().encode(`nituva-group|${group}|${epoch}|${purpose}`) }, key, plain));
  const out = new Uint8Array(20 + body.length);
  out.set(new TextEncoder().encode('NVG1')); new DataView(out.buffer).setUint32(4, epoch); out.set(iv, 8); out.set(body, 20);
  return text64(out);
}

const merged = (a: Slot, b: Slot): Slot => {
  const gone = [...new Set([...(a.gone ?? []), ...(b.gone ?? [])])], all = new Map([...(a.entries ?? []), ...(b.entries ?? [])].map((e) => [e.id, e]));
  return { version: 1, entries: [...all.values()].filter((e) => !gone.includes(e.id)), gone };
};

/** `rotate`: gives the group a new key, for after someone lost the group's files. Only the owner. */
export type GroupBox = Box & { rotate(token: string): Promise<void> };
export function groupBox(record: GroupRecord, copy: GroupCopy, fetcher: Fetch = (u, i) => fetch(u, i)): GroupBox {
  const space = `group-${record.group}`, sent: Entry[] = [];
  let next: Entry | undefined, who = '';
  const mine = async (token: string) => {
    who ||= (JSON.parse(await get(`${API.replace('/files', '/about')}?fields=user(permissionId)`, token, fetcher)) as { user?: { permissionId?: string } }).user?.permissionId ?? '';
    const own = copy.slots.filter((s) => who && s.person === who).sort((a, b) => (a.id < b.id ? -1 : 1))[0];
    if (!own) throw new DriveError('group', 'no file');
    return own.id;
  };
  /** The versions this person wrote, oldest first. What someone else wrote in this file does not count. */
  const versions = async (url: string, token: string) => {
    type Version = { id: string; modifiedTime?: string; lastModifyingUser?: { permissionId?: string } };
    const all: Version[] = [];
    let page = '';
    do {
      const r = JSON.parse(await get(`${url}/revisions?pageSize=1000&fields=nextPageToken,revisions(id,modifiedTime,lastModifyingUser(permissionId))${page && `&pageToken=${encodeURIComponent(page)}`}`, token, fetcher)) as { revisions?: Version[]; nextPageToken?: string };
      all.push(...(r.revisions ?? []));
      page = r.nextPageToken ?? '';
    } while (page);
    return all.filter((v) => v.lastModifyingUser?.permissionId === who).sort((a, b) => (a.modifiedTime ?? '').localeCompare(b.modifiedTime ?? '')).map((v) => v.id);
  };
  const read = async (url: string, version: string, token: string): Promise<Slot> => {
    const text = await get(`${url}/revisions/${encodeURIComponent(version)}?alt=media`, token, fetcher);
    if (!text.trim()) return { version: 1 };
    let slot: Slot;
    try { slot = JSON.parse(text) as Slot; } catch { throw new DriveError('file'); }
    // A newer app may have changed the format. Never write over what this page can not read.
    if (slot.version !== 1) throw new DriveError('update');
    return slot;
  };
  const write = async (id: string, slot: Slot, token: string): Promise<string> => {
    let r: Response;
    try { r = await fetcher(`${UPLOAD}/${encodeURIComponent(id)}?uploadType=media&fields=id,headRevisionId`, { method: 'PATCH', headers: { authorization: `Bearer ${token}`, 'content-type': 'application/json' }, body: JSON.stringify(slot) }); } catch { throw new DriveError('network', 'no answer'); }
    const text = await r.text(), why = /"reason":\s*"(\w+)"/.exec(text)?.[1] ?? '', detail = `${r.status} ${why}`.trim();
    if (r.ok) { const head = (JSON.parse(text) as { headRevisionId?: string }).headRevisionId; if (head) return head; }
    if (r.status === 401) throw new DriveError('sign_in', detail);
    if (/storageQuota/i.test(why)) throw new DriveError('full', detail);
    if (r.status === 404 || (r.status === 403 && !/rateLimit/i.test(why))) throw new DriveError('group', detail);
    throw new DriveError('network', detail);
  };
  /** Adds one entry to this person's file. */
  const add = async (entry: Entry, token: string) => {
    const id = await mine(token), url = `${API}/${encodeURIComponent(id)}`;
    const before = await versions(url, token), seen = new Set(before), last = before.at(-1);
    let slot: Slot = last ? await read(url, last, token) : { version: 1 };
    // The answer of an earlier try may have been lost while the change did arrive.
    if (slot.entries?.some((e) => e.id === entry.id)) { sent.push(entry); return; }
    for (let tries = 0; tries < 5; tries++) {
      slot = merged(slot, { version: 1, entries: [...sent, entry] });
      seen.add(await write(id, slot, token));
      const missed = (await versions(url, token)).filter((v) => !seen.has(v));
      if (!missed.length) { sent.push(entry); return; }
      for (const v of missed) { slot = merged(slot, await read(url, v, token)); seen.add(v); }
    }
    throw new DriveError('network', 'busy');
  };
  return {
    async put(device, seq, body, token) {
      if (next?.properties.seq !== String(seq)) next = { id: crypto.randomUUID(), name: `${space}.${device}.changes.${String(seq).padStart(10, '0')}.jsonl`, properties: { space, kind: 'changes', device, seq: String(seq), from: 'web' }, data: await seal(body, record.group, copy.keys) };
      await add(next, token);
    },
    async rotate(token) {
      const old = Math.max(...copy.keys.keys()), e = old + 1, key = crypto.getRandomValues(new Uint8Array(32)), keys: Keys = new Map([...copy.keys, [e, key]]);
      const history = sorted(Object.fromEntries([...copy.keys].map(([n, k]) => [String(n), text64(k)])));
      const body = { e, next: await close(key, record.group, 'next-key', old, keys), history: await close(new TextEncoder().encode(history), record.group, 'history', e, keys) };
      await add({ id: crypto.randomUUID(), name: `${space}.key.${String(e).padStart(6, '0')}.json`, properties: { space, kind: 'key', epoch: String(e) }, data: text64(new TextEncoder().encode(sorted(body))) }, token);
      copy.keys.set(e, key);
    },
    async texts(token) {
      const id = await mine(token);
      return (await readGroup(record, token, () => {}, fetcher)).texts.map((x) => ({ text: x.text, web: x.slot === id && x.from === 'web', device: x.device }));
    },
  };
}

const KIND: Record<string, string> = { transactions: 'transactions', wallet_entries: 'transactions', categories: 'transactions', budgets: 'budgets', budget_allocations: 'budgets', credit_cards: 'cards', credit_card_statements: 'cards' };
/** GroupRules.swift: the owner may do everything, the others what their switches say. Undefined: this person only looks. */
export function memberOf(copy: GroupCopy, group: string, me: string, device: string): Member | undefined {
  const g = copy.tables.groups?.get(group), found = [...(copy.tables.group_members ?? [])].find(([, r]) => str(r.uid) === me), owner = str(g?.owner_uid) === me;
  if (!g || !found || str(g.moved_to) || found[1].is_removed === true || found[1].is_removed === 1) return undefined;
  const [id, row] = found, list = <T>(v: unknown, none: T): T => { try { return (JSON.parse(str(v)) as T) ?? none; } catch { return none; } };
  const can = list<Record<string, boolean>>(row.permissions, {}), known = list<string[]>(row.device_ids, []);
  // In the group through iCloud: the phones take nothing from a device that their Apple account did not bring.
  if (!owner && str(row.cloud_id).startsWith('_') && !known.includes(device)) return undefined;
  if (!owner && !Object.entries(can).some(([k, v]) => v === true && /^(transactions|budgets|cards)\./.test(k))) return undefined;
  return {
    group,
    may(table, action, by) {
      if (owner) return true;
      const kind = KIND[table];
      return !!kind && (action === 'create' ? can[`${kind}.create`] === true : can[`${kind}.${action}All`] === true || (by === me && can[`${kind}.${action}Own`] === true));
    },
    // The phones only take changes from devices in their person's row.
    hello: known.includes(device) ? [] : [{ t: 'group_members', id, v: { device_ids: JSON.stringify([...known, device].sort()) } as Row }],
  };
}
/** The last part this device saved in the group before. */
export const lastSeq = (copy: GroupCopy, device: string) => Math.max(0, ...copy.texts.filter((x) => x.device === device).map((x) => x.seq));

let held = '';
/**
 * A group remembers every device that ever wrote, so this browser keeps one name instead of a new one each time.
 * A second tab at the same time gets another one: two tabs with one name would number their parts the same.
 */
export async function browserDevice(me: string): Promise<string> {
  if (held.startsWith(`${me} `)) return held.slice(me.length + 1);
  for (let n = 1; n <= 5 && navigator.locks; n++) {
    const key = `nituva-device-${me}-${n}`;
    const free = await new Promise<boolean>((done) => { void navigator.locks.request(key, { ifAvailable: true }, (lock) => { done(!!lock); return lock ? new Promise<void>(() => {}) : undefined; }).catch(() => done(false)); });
    if (!free) continue;
    try {
      const old = localStorage.getItem(key), id = /^[0-9a-f]{8}$/.test(old ?? '') ? old! : newDevice();
      localStorage.setItem(key, id);
      held = `${me} ${id}`;
      return id;
    } catch { break; }
  }
  return newDevice();
}
