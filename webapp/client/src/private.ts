// A limited person's own place in Google Drive (docs/sync-wire-format.md, "A limited person's part in Google Drive").
// The owner's page copies there only what that person may see, and takes their changes into the group. It is a folder with
// two files and a key of its own, shared with that person alone. The person never gets the group's own files or its key.
import { API, DriveError, get, merge, mergeAll, type DriveFile, type Fetch, type Row, type Tables, type Timed } from './drive';
import { bytes, readSlot, unpack, unseal, type Entry as SlotEntry, type GroupCopy, type GroupRecord, type Keys } from './group';
import { seal, type GroupBox } from './groupsave';
import { fragmentOf, invite, readInvite, send, whoAmI } from './invite';
import { addMonths, dailyBalance, budgetMonth, dayOf, ledger, monthOf, type Data, type Month } from './model';
import { monthFrom } from './real';
import { catKey, digestText, inbound, project, type Flat, type RowState } from './project';
import { isLimited, readPlace, readRights, switchesOf, rightsText, sorted, viewText, type Entry, type Ledger, type Rights } from './rights';
import { textOf, upload, type Line, type Saver } from './save';
import { derived } from './write';

const str = (v: unknown) => (typeof v === 'string' ? v : ''), yes = (v: unknown) => v === true || v === 1;
const json = <T>(v: unknown, none: T): T => { try { return (JSON.parse(str(v)) as T) ?? none; } catch { return none; } };
const ids = (r: GroupRecord) => r.place.replace(/^slots:/, '').split(',').filter(Boolean);
export const folderOf = (r: GroupRecord) => ids(r)[0];
/** Two files: the owner's and the person's. A whole group always has more. */
export const isPart = (r: GroupRecord) => r.place.startsWith('slots:') && ids(r).length === 3;
const hex = (b: Uint8Array) => [...b].map((x) => x.toString(16).padStart(2, '0')).join('');
const hash = async (text: string) => hex(new Uint8Array(await crypto.subtle.digest('SHA-256', new TextEncoder().encode(text))).slice(0, 12));
export const zoneOf = (group: string, uid: string) => `GroupPart-${group}-${derived(`grouppart|${group}|${uid}`).replace(/-/g, '')}`;
export const memberId = (group: string, uid: string) => derived(`groupmember|${group}|${uid}`);
const linkOf = (r: GroupRecord, from: string) => `https://nituva.com/join#${fragmentOf(r, from)}`;
/** A place as the group's row of a person says it. Nothing for one in iCloud. */
export const placeOf = (row: Row | undefined) => { const p = readPlace(row), inv = p && readInvite(p.url); return p && inv ? { zone: p.zone, record: inv.record, from: inv.from } : undefined; };

// MARK: Reading

interface Header { copy: string; at: number; view: string; viewClock: string }
export interface PartCopy extends GroupCopy { /** The owner's newest copy. */ header?: Header; held: Timed; /** What the person wrote, every row. */ theirs: Timed; /** Google's id of the person the place is shared with. */ person: string }
/** Only the owner's newest copy counts, and with it what the person wrote themself. A row that is in neither was hidden since. */
export async function readPart(record: GroupRecord, token: string, fetcher: Fetch = (u, i) => fetch(u, i)): Promise<PartCopy> {
  const slots = await Promise.all(ids(record).slice(1).map((id) => readSlot(id, token, fetcher))), space = `group-${record.group}`, keys: Keys = new Map(Object.entries(record.keys).map(([n, k]) => [Number(n), bytes(k)]));
  const good = slots.filter((s) => !!s && s !== 'skip') as Exclude<(typeof slots)[number], null | 'skip'>[], owner = good.find((s) => s.person === record.owner), other = good.find((s) => s.person !== record.owner);
  if (!owner) throw new DriveError('group', 'owner');
  const mine = (e: SlotEntry) => e.properties.space === space && e.properties.kind === 'changes', open = async (e: SlotEntry) => unpack(await unseal(bytes(e.data), record.group, 'changes', keys)), at = (e: SlotEntry) => Number(e.properties.at) || 0, bySeq = (a: SlotEntry, b: SlotEntry) => Number(a.properties.seq) - Number(b.properties.seq);
  const copies = owner.entries.filter((e) => mine(e) && e.properties.copy), newest = [...copies].sort((a, b) => at(b) - at(a))[0];
  const texts = await Promise.all(copies.filter((e) => e.properties.copy === newest?.properties.copy).sort(bySeq).map(open)), held = mergeAll(texts);
  const written = other?.entries.filter(mine).sort(bySeq) ?? [], own = await Promise.all(written.map(open)), theirs = mergeAll(own), me = [...(theirs.group_members?.values() ?? [])].map((r) => str(r.v.uid)).filter(Boolean), rows = [...(held.group_members?.values() ?? [])].map((r) => r.v);
  // Only the person's own row has a choice or a place in it.
  const uid = (rows.find((r) => !!other && str(r.cloud_id) === other.person) ?? rows.find((r) => str(r.place) || str(r.access)))?.uid ?? me[0];
  // Who they are is the owner's word, once the owner said it.
  const counts = (l: Line) => !!held[l.t]?.has(l.id) || (l.t === 'group_members' ? l.id === memberId(record.group, str(uid)) : str(theirs[l.t]?.get(l.id)?.v.created_by_uid) === str(uid));
  const OWNERS = ['access', 'permissions', 'place', 'cloud_id', 'role'];
  const kept = own.map((text) => text.split('\n').filter((x) => x.trim()).flatMap((x) => {
    const l = JSON.parse(x) as Line;
    if (!counts(l)) return [];
    if (l.t !== 'group_members' || !held.group_members?.has(l.id)) return [x];
    const f = Object.keys(l.v).filter((k) => !OWNERS.includes(k));
    return f.length ? [textOf({ ...l, v: Object.fromEntries(f.map((k) => [k, l.v[k]])) as Row, c: Object.fromEntries(f.map((k) => [k, l.c[k]])) })] : [];
  }).join('\n'));
  const all = [...texts.map((text) => ({ text, slot: owner.id, from: '', device: str(newest.properties.device), seq: 1 })), ...kept.map((text, k) => ({ text, slot: other!.id, from: written[k].properties.from ?? '', device: written[k].properties.device ?? '', seq: Number(written[k].properties.seq) }))];
  return {
    tables: merge(all.map((x) => x.text)), texts: all, keys, slots: good.map(({ id, person }) => ({ id, person })), last: good.map((s) => s.at).sort().at(-1) ?? '', missing: slots.filter((s) => s === 'skip').length,
    header: newest && { copy: newest.properties.copy, at: at(newest), view: newest.properties.view ?? '', viewClock: newest.properties.viewClock ?? '' }, held, theirs, person: other?.person ?? '',
  };
}

// MARK: The owner: making a place and filling it

/** A new place, shared with one Google account. Nothing of the group is in it yet. */
export async function makePlace(group: GroupRecord, name: string, email: string, token: string, fetcher: Fetch): Promise<{ part: GroupRecord; cloud: string }> {
  const make = async (body: object) => str((await send('POST', 'drive/v3/files?fields=id', body, token, fetcher)).id);
  const folder = await make({ name: `Nituva – ${name}`, mimeType: 'application/vnd.google-apps.folder', appProperties: { nituvaPart: '1', groupId: group.group } });
  try {
    const cloud = str((await send('POST', `drive/v3/files/${folder}/permissions?sendNotificationEmail=false&fields=id`, { type: 'user', role: 'writer', emailAddress: email }, token, fetcher)).id);
    if (!cloud) throw new DriveError('share', 'no id');
    const slot = async (n: number, person: string) => {
      const id = await make({ name: `Nituva ${n}`, mimeType: 'application/json', parents: [folder], appProperties: { kind: 'part', nituvaSlot: String(n), groupId: group.group, folder, person } });
      await send('PATCH', `upload/drive/v3/files/${id}?uploadType=media&fields=id`, '', token, fetcher);
      return id;
    };
    const files = [await slot(1, group.owner), await slot(2, cloud)], key = btoa(String.fromCharCode(...crypto.getRandomValues(new Uint8Array(32))));
    return { part: { group: group.group, name, place: `slots:${[folder, ...files].join(',')}`, owner: group.owner, keys: { 0: key }, current: 0 }, cloud };
  } catch (e) { await drop(folder, token, fetcher).catch(() => {}); throw e; }
}
/** To the trash, so the person can not open it any more. */
const drop = (folder: string, token: string, fetcher: Fetch) => send('PATCH', `drive/v3/files/${folder}`, { trashed: true }, token, fetcher);

const RECENT = 600_000, MOST = 500;
const same = (a: Flat, b: Flat) => digestText(a) === digestText(b);
/** Replaces the owner's file with one whole copy. Nothing is written when the same rows are there already. */
async function writeCopy(part: GroupRecord, rows: (clock: string) => Flat, view: string, clock: () => string, token: string, fetcher: Fetch): Promise<boolean> {
  const now = await readPart(part, token, fetcher), h = now.header, viewHash = await hash(view), viewClock = (h?.view === viewHash && h.viewClock) || clock(), wanted = rows(viewClock);
  const held: Flat = new Map(Object.entries(now.held).flatMap(([t, l]) => [...l].map(([id, r]) => [`${t}/${id}`, r] as [string, RowState])));
  if (h && same(wanted, held)) return false;
  if (h && Date.now() - h.at < RECENT && h.view === viewHash) {
    // A phone of the owner wrote a moment ago, and this page has nothing newer: leave it.
    const news = [...wanted].some(([k, r]) => Object.entries(r.c).some(([f, c]) => f !== 'part_view' && !((held.get(k)?.c[f] ?? '') >= c)));
    if (!news && wanted.size === held.size && [...wanted.keys()].every((k) => held.has(k))) return false;
  }
  const rank = (k: string) => (k.startsWith('groups/') ? 0 : k.startsWith('group_members/') ? 1 : 2), list = [...wanted].sort(([a], [b]) => rank(a) - rank(b) || (a < b ? -1 : 1)), copy = hex(crypto.getRandomValues(new Uint8Array(8))), space = `group-${part.group}`;
  const at = Math.max(Date.now(), (h?.at ?? 0) + 1), digest = await hash(digestText(wanted)), entries: SlotEntry[] = [], keys: Keys = new Map([[part.current, bytes(part.keys[part.current])]]);
  for (let k = 0; k < Math.max(1, list.length); k += MOST) {
    const seq = k / MOST + 1, text = list.slice(k, k + MOST).map(([key, r]) => { const cut = key.indexOf('/'), f = Object.keys(r.v).filter((x) => x in r.c); return textOf({ t: key.slice(0, cut), id: key.slice(cut + 1), v: Object.fromEntries(f.map((x) => [x, r.v[x]])) as Row, c: Object.fromEntries(f.map((x) => [x, r.c[x]])) }); }).join('\n');
    entries.push({ id: crypto.randomUUID(), name: `${space}.${copy}.changes.${String(seq).padStart(10, '0')}.jsonl`, properties: { space, kind: 'changes', device: copy, seq: String(seq), copy, at: String(at), digest, view: viewHash, viewClock }, data: await seal(text, part.group, keys) });
  }
  await send('PATCH', `upload/drive/v3/files/${ids(part)[1]}?uploadType=media&fields=id`, { version: 1, entries, gone: [] }, token, fetcher);
  return true;
}

/** The group's months as the owner's screens show them, for what each person gets of them. */
export function ledgersOf(tables: Tables, data: Data, group: string, today: string): Record<Month, Ledger> {
  const shown = json<Record<string, Record<string, boolean>>>(tables.groups?.get(group)?.family_visibility, {}), now = monthOf(today), byMonth = new Map<Month, Entry[]>(), plans = new Map<Month, { key: string; amount: number }[]>();
  for (const { m, e } of entriesOf(tables, data, shown)) { const l = byMonth.get(m); if (l) l.push(e); else byMonth.set(m, [e]); }
  for (const r of tables.budget_allocations?.values() ?? []) { const m = monthFrom(r.month_date), l = plans.get(m) ?? [], one = { key: catKey(r.category_key), amount: Number(r.allocated_amount) || 0 }, old = l.find((x) => x.key === one.key); if (old) old.amount += one.amount; else l.push(one); plans.set(m, l); }
  const main = data.wallets.find((w) => w.main)!, rows = ledger(data, main.id, today);
  return Object.fromEntries(Array.from({ length: 19 }, (_, k) => addMonths(now, k - 6)).map((m) => {
    const days = dailyBalance(rows, main.opening, m);
    return [m, { allocations: (plans.get(m) ?? []).sort((a, b) => (a.key < b.key ? -1 : 1)), entries: byMonth.get(m) ?? [], days, balance: (m === now ? days[dayOf(today) - 1] : days.at(-1)) ?? 0 }];
  }));
}
/** The rows that count as spending or income, with the month they count in. */
export const entriesOf = (tables: Tables, data: Data, shown: Record<string, Record<string, boolean>> = {}): { m: Month; e: Entry }[] => data.txs.flatMap((t) => {
  const r = tables.transactions?.get(t.id);
  return !r || t.transfer || (t.unlisted === 'head' && !t.cents) ? [] : [{ m: budgetMonth(t), e: { id: t.id, title: t.title, key: catKey(r.category), amount: Math.abs(t.cents), income: t.cents > 0, by: str(r.created_by_uid), date: t.date, shown: shown[t.id] } }];
});
/** This person's questions for money that someone who may decide said no to. */
function refusedFor(tables: Tables, group: string, row: Row): string[] {
  const asked = json<{ requests?: { id: string }[] }>(row.family_notes, {}).requests?.map((x) => x.id) ?? [], owner = str(tables.groups?.get(group)?.owner_uid);
  const no = new Set([...(tables.group_members?.values() ?? [])].filter((r) => !yes(r.is_removed) && (str(r.uid) === owner || (!!str(r.access) && !isLimited(r.access)))).flatMap((r) => json<{ refused?: string[] }>(r.family_notes, {}).refused ?? []));
  return asked.filter((x) => no.has(x));
}

// MARK: Invites that nobody used yet

/** Kept in the owner's own hidden folder: it holds the key of that place. */
export interface Pending { file: string; part: GroupRecord; cloud: string; email: string; access: string }
export async function readPending(files: DriveFile[], group: string, token: string, fetcher: Fetch = (u, i) => fetch(u, i)): Promise<Pending[]> {
  const mine = files.filter((f) => f.appProperties?.kind === 'group-part' && f.appProperties.group === group);
  return Promise.all(mine.map(async (f) => ({ ...(JSON.parse(await get(`${API}/${encodeURIComponent(f.id)}?alt=media`, token, fetcher)) as Omit<Pending, 'file'>), file: f.id })));
}
/** What a link to a limited place carries on top: the choice, so the person's page knows it is limited before the owner's page saw them. */
export const limitedLink = (p: Pending, from: string) => fragmentOf(p.part, from, p.access);

// MARK: The owner's page

export interface Owner { record: GroupRecord; copy: GroupCopy; saver: Saver; box: GroupBox; pending: Pending[]; me: { id: string; name: string }; today: string; /** What the screens show now. */ data: () => Data; token: () => Promise<string>; fetcher: Fetch }
type Member = { id: string; row: Row; uid: string; cloud: string };
const membersOf = (o: Owner): Member[] => [...(o.saver.tables.group_members ?? [])].map(([id, row]) => ({ id, row, uid: str(row.uid), cloud: str(row.cloud_id) })).filter((m) => m.uid && m.uid !== o.me.id && !yes(m.row.is_removed));
/** Their part, when it is one in Google Drive that this page can fill. */
const partOf = (m: Member) => { const p = placeOf(m.row); return p?.zone.startsWith('GroupPart-') ? p.record : undefined; };
const everything = (o: Owner) => mergeAll([...o.copy.texts.map((x) => x.text), ...o.saver.lines]);

/** Takes what limited people did into the group, and lets in who used an invite. Gives back how many changes came. */
export async function collect(o: Owner): Promise<number> {
  const token = await o.token();
  let n = 0;
  const into = (theirs: Timed, m: { id: string; uid: string }, r: Rights | undefined) => {
    const lines = inbound(theirs, everything(o), m, r);
    // The owner says which phones are theirs, so everyone else's phones know who wrote these rows.
    const own = lines.find((l) => l.t === 'group_members' && 'device_ids' in l.v);
    o.saver.relay(lines);
    if (own) o.saver.relay(o.saver.stamp([{ t: 'group_members', id: m.id, v: { device_ids: own.v.device_ids } }]));
    n += lines.length;
  };
  await Promise.all(membersOf(o).map(async (m) => {
    const part = partOf(m);
    if (!part) return;
    const p = await readPart(part, token, o.fetcher).catch((e: unknown) => { if (e instanceof DriveError && e.why === 'sign_in') throw e; return undefined; });
    if (p && p.person === m.cloud) into(p.theirs, m, readRights(m.row.access));
  }));
  for (const w of [...o.pending]) {
    const p = await readPart(w.part, token, o.fetcher).catch(() => undefined), found = p && p.person === w.cloud ? [...(p.theirs.group_members ?? [])].find(([id, r]) => str(r.v.uid) && id === memberId(o.record.group, str(r.v.uid))) : undefined;
    if (!p || !found) continue;
    const [id, r] = found, uid = str(r.v.uid), here = o.saver.tables.group_members?.get(id);
    // Someone else's login can not be taken with an invite.
    if (uid === o.me.id || (here && !yes(here.is_removed) && str(here.cloud_id) !== w.cloud)) continue;
    const rights = readRights(w.access);
    if (!rights) continue;
    o.saver.relay(o.saver.stamp([{ t: 'group_members', id, v: { uid, name: str(r.v.name).slice(0, 80), role: 'member', permissions: switchesOf(rights, false), publishes: false, device_ids: str(r.v.device_ids) || '[]', cloud_id: w.cloud, is_removed: false, joined_at: Number(r.v.joined_at) || Math.floor(Date.now() / 1000), _deleted: false, access: w.access, place: sorted({ url: linkOf(w.part, o.me.name), zone: zoneOf(o.record.group, uid) }) } }]));
    into(p.theirs, { id, uid }, rights);
    o.pending.splice(o.pending.indexOf(w), 1);
    n++;
    await o.saver.send(token);
    if (!o.saver.unsent) await send('DELETE', `drive/v3/files/${w.file}`, null, token, o.fetcher).catch(() => {});
  }
  return n;
}

/** Where someone who was limited stands. Said as it is: they look limited only when they are. */
export type Stand = /** The owner's iPhone has to make the place. */ 'phone' | /** The iPhone made it and keeps it. */ 'icloud' | 'making' | 'moving' | 'own';
export function standOf(row: Row): Stand {
  const p = readPlace(row), part = placeOf(row);
  if (str(row.cloud_id).startsWith('_') || (p && !part)) return p?.zone.startsWith('GroupPart-') ? 'icloud' : 'phone';
  return !part || !p?.zone.startsWith('GroupPart-') ? 'making' : json<{ at?: string }>(row.family_notes, {}).at === folderOf(part.record) ? 'own' : 'moving';
}

/** Nobody used the invite yet, so no row is theirs. Not "": old rows have no author. */
const NOBODY = '-';
/** Brings the place of every limited person up to date, moves people there and back, and closes the group's own files behind them. */
export async function fillParts(o: Owner): Promise<void> {
  const token = await o.token(), group = o.record.group, folder = folderOf(o.record), members = membersOf(o), name = str(o.saver.tables.groups?.get(group)?.name) || o.record.name;
  if (!o.pending.length && !members.some((m) => isLimited(m.row.access) || partOf(m))) return;
  const months = ledgersOf(o.saver.tables, o.data(), group, o.today), clock = () => o.saver.stamp([{ t: 'groups', id: group, v: { x: 0 } }])[0].c.x;
  let people: { id: string; emailAddress?: string }[] | undefined;
  const shared = async (f: string) => ((await send('GET', `drive/v3/files/${f}/permissions?fields=permissions(id,emailAddress)&pageSize=100`, null, token, o.fetcher)).permissions as { id: string; emailAddress?: string }[] | undefined) ?? [];
  const problems: unknown[] = [];
  const copyTo = (part: GroupRecord, uid: string, r: Rights, row: Row, rows = everything(o)) => { const view = viewText(r, months, refusedFor(o.saver.tables, group, row)); return writeCopy(part, (c) => project(rows, group, uid, r, view, c), view, clock, token, o.fetcher); };
  for (const m of members) try {
    const limited = isLimited(m.row.access), r = readRights(m.row.access), part = partOf(m);
    // iCloud people are moved by the owner's iPhone. A choice from a newer app is not guessed at.
    if (m.cloud.startsWith('_') || !m.cloud || (limited && !r)) continue;
    if (limited && part) {
      await copyTo(part, m.uid, r!, m.row);
      if (json<{ at?: string }>(m.row.family_notes, {}).at !== folderOf(part)) continue;
      people ??= await shared(folder);
      if (!people.some((p) => p.id === m.cloud)) continue;
      await send('DELETE', `drive/v3/files/${folder}/permissions/${m.cloud}`, null, token, o.fetcher);
      people = people.filter((p) => p.id !== m.cloud);
      // What is saved from now on is closed to who just left.
      await o.box.rotate(token);
    } else if (limited) {
      people ??= await shared(folder);
      const email = people.find((p) => p.id === m.cloud)?.emailAddress;
      if (!email) throw new DriveError('share', 'no address');
      const made = (await makePlace(o.record, name, email, token, o.fetcher)).part;
      // First the whole copy, then the word that it is there. No alerts go out to them from the group: those say too much.
      const lines = o.saver.stamp([{ t: 'group_members', id: m.id, v: { place: sorted({ url: linkOf(made, o.me.name), zone: zoneOf(group, m.uid) }), ...(str(m.row.push_tokens) ? { push_tokens: null } : {}) } }]);
      try { await copyTo(made, m.uid, r!, m.row, mergeAll([...o.copy.texts.map((x) => x.text), ...o.saver.lines, ...lines.map(textOf)])); } catch (e) { await drop(folderOf(made), token, o.fetcher).catch(() => {}); throw e; }
      o.saver.relay(lines);
    } else if (part) {
      const email = (await shared(folderOf(part))).find((p) => p.id === m.cloud)?.emailAddress;
      if (!email) throw new DriveError('share', 'no address');
      const url = `https://nituva.com/join#${await invite(o.record, o.copy, email, o.me.name, token, o.fetcher)}`, lines = o.saver.stamp([{ t: 'group_members', id: m.id, v: { place: sorted({ url, zone: `Group-${group}` }) } }]);
      // Their place says where to go. Only then does the group, so a stop in between starts again.
      const old = await readPart(part, token, o.fetcher), rows: Flat = new Map(Object.entries(old.held).flatMap(([t, l]) => [...l].map(([id, x]) => [`${t}/${id}`, x] as [string, RowState]))), full = mergeAll([...o.copy.texts.map((x) => x.text), ...o.saver.lines, ...lines.map(textOf)]), own = full.group_members?.get(m.id);
      if (own) rows.set(`group_members/${m.id}`, own);
      await writeCopy(part, () => rows, str(old.held.groups?.get(group)?.v.part_view), () => old.header?.viewClock || clock(), token, o.fetcher);
      o.saver.relay(lines);
    }
  } catch (e) { problems.push(e); }
  for (const w of o.pending) try { const r = readRights(w.access); if (r) await copyTo(w.part, NOBODY, r, {}); } catch (e) { problems.push(e); }
  if (problems.length) throw problems[0];
}

/** An invite for someone who sees only a part: they never get the group's own files. */
export async function inviteLimited(o: Owner, email: string, r: Rights): Promise<Pending> {
  const token = await o.token(), group = o.record.group, name = str(o.saver.tables.groups?.get(group)?.name) || o.record.name, clean = email.trim().toLowerCase();
  if ((await whoAmI(token, o.fetcher)) !== o.record.owner) throw new DriveError('owner');
  const there = ((await send('GET', `drive/v3/files/${folderOf(o.record)}/permissions?fields=permissions(id,emailAddress)&pageSize=100`, null, token, o.fetcher)).permissions as { emailAddress?: string }[] | undefined) ?? [];
  // They have the group's files already, so a link could not take anything away.
  if (there.some((p) => p.emailAddress?.toLowerCase() === clean)) throw new DriveError('already');
  if (membersOf(o).length + o.pending.filter((p) => p.email !== clean).length + 1 >= 6) throw new DriveError('crowd');
  for (const old of o.pending.filter((p) => p.email === clean)) await cancel(o, old);
  const { part, cloud } = await makePlace(o.record, name, email.trim(), token, o.fetcher);
  try {
    if (membersOf(o).some((m) => m.cloud === cloud)) throw new DriveError('already');
    const access = rightsText(r), view = viewText(r, ledgersOf(o.saver.tables, o.data(), group, o.today)), clock = () => o.saver.stamp([{ t: 'groups', id: group, v: { x: 0 } }])[0].c.x;
    await writeCopy(part, (c) => project(everything(o), group, NOBODY, r, view, c), view, clock, token, o.fetcher);
    const p = { part, cloud, email: clean, access };
    const file = await upload(`${o.me.id}.part.${folderOf(part)}.json`, { space: o.me.id, kind: 'group-part', group }, sorted({ ...p, v: 1 }), 'application/json', token, o.fetcher), full = { ...p, file };
    o.pending.push(full);
    return full;
  } catch (e) { await drop(folderOf(part), token, o.fetcher).catch(() => {}); throw e; }
}
export async function cancel(o: Owner, p: Pending): Promise<void> {
  const token = await o.token();
  await drop(folderOf(p.part), token, o.fetcher);
  await send('DELETE', `drive/v3/files/${p.file}`, null, token, o.fetcher);
  o.pending.splice(0, o.pending.length, ...o.pending.filter((x) => x !== p));
}
