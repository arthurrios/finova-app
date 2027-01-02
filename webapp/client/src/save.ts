// Saves what a person does on the web into the hidden Nituva folder of their own Google Drive, in the
// files the phone apps read (docs/sync-wire-format.md). It only ever adds: nothing is changed or deleted.
// So everything the web ever did can be taken back: see webChanges. What is not sent yet lives in this tab's memory.
import { CLOCK, clocksOf, goneOf, setClocks, DriveError, generationOf, listFiles, merge, mergeAll, readTexts, spacesOf, type DriveFile, type Fetch, type Row, type Tables } from './drive';
import { ALL_HISTORY, reverse, type Change } from './write';

const UPLOAD = 'https://www.googleapis.com/upload/drive/v3/files?uploadType=multipart&fields=id';
/** The phones put at most this many changes in one file. */
const MOST = 500;
const DAY = 86_400_000;
const hex = (n: number, size: number) => n.toString(16).padStart(size, '0');
/** This tab counts as one device. A new one each time, so its files always start at number 1. */
export const newDevice = () => hex(crypto.getRandomValues(new Uint32Array(1))[0], 8);

/** Gives times that are later than every time seen before, also when a clock is behind. */
export class Clock {
  private ms = 0;
  private count = 0;
  constructor(readonly device: string, private readonly now: () => number = Date.now) {}
  see(clock: string) {
    if (!CLOCK.test(clock)) return;
    const ms = Number(clock.slice(0, 16)), count = parseInt(clock.slice(17, 21), 16);
    // A time far in the future comes from a wrong clock. It is not followed.
    if (ms > this.now() + DAY) return;
    if (ms > this.ms || (ms === this.ms && count > this.count)) { this.ms = ms; this.count = count; }
  }
  next() {
    const now = this.now();
    if (now > this.ms) { this.ms = now; this.count = 0; } else if (++this.count > 0xffff) { this.ms++; this.count = 0; }
    return `${String(this.ms).padStart(16, '0')}-${hex(this.count, 4)}-${this.device}`;
  }
}

/** One change with the time of each field. */
export interface Line { t: string; id: string; v: Row; c: Record<string, string> }
export const textOf = (l: Line) => JSON.stringify({ t: l.t, id: l.id, v: l.v, c: l.c, s: 1 })
  // The smallest number of 64 bits has more digits than JavaScript writes, and a phone can not read the rounded one.
  .replaceAll(String(ALL_HISTORY), '-9223372036854775808');
const stamped = (c: Change, clock: string): Line => ({ t: c.t, id: c.id, v: c.v, c: Object.fromEntries(Object.keys(c.v).map((f) => [f, clock])) });
const line = (c: Change, clock: string) => textOf(stamped(c, clock));

export async function upload(name: string, props: Record<string, string>, body: string, type: string, token: string, fetcher: Fetch): Promise<string> {
  const edge = `nituva-${newDevice()}${newDevice()}`;
  const meta = JSON.stringify({ name, parents: ['appDataFolder'], appProperties: props });
  let r: Response;
  try {
    r = await fetcher(UPLOAD, { method: 'POST', headers: { authorization: `Bearer ${token}`, 'content-type': `multipart/related; boundary=${edge}` },
      body: `--${edge}\r\nContent-Type: application/json; charset=UTF-8\r\n\r\n${meta}\r\n--${edge}\r\nContent-Type: ${type}\r\n\r\n${body}\r\n--${edge}--` });
  } catch { throw new DriveError('network', 'no answer'); }
  if (r.ok) return ((await r.json()) as { id?: string }).id ?? '';
  const text = await r.text(), why = /"reason":\s*"(\w+)"/.exec(text)?.[1] ?? '', detail = `${r.status} ${why}`.trim();
  if (r.status === 401) throw new DriveError('sign_in', detail);
  if (/storageQuota/i.test(why)) throw new DriveError('full', detail);
  if (r.status === 403 && !/rateLimit/i.test(why)) throw new DriveError('permission', detail);
  throw new DriveError('network', detail);
}

/** True when nobody saved Nituva data in this Drive yet. A start on the web that stopped half way does not count. */
/** A family group that the person joined is not data of their own. */
const own = (files: DriveFile[]) => files.filter((f) => f.appProperties?.kind !== 'group-access' && f.appProperties?.kind !== 'group-part');
export const isEmpty = (files: DriveFile[], space: string) => own(files).every((f) => f.appProperties?.space === space && f.appProperties.kind === 'owner' && f.appProperties.from === 'web');

/**
 * Makes the space of someone who has no data. It looks at the Drive again right before, so a phone that
 * connected in the meantime is never mixed up with a second start.
 */
export async function begin(space: string, first: Change[], token: string, fetcher: Fetch = fetch): Promise<DriveFile[]> {
  const files = await listFiles(token, fetcher);
  if (!isEmpty(files, space)) throw new DriveError('exists');
  if (!own(files).length) await upload(`${space}.owner.json`, { space, kind: 'owner', account: space, from: 'web' }, JSON.stringify({ account: space }), 'application/json', token, fetcher);
  const device = newDevice(), clock = new Clock(device).next();
  await upload(fileName(space, device, 1), { space, kind: 'changes', device, seq: '1', from: 'web' }, first.map((c) => line(c, clock)).join('\n'), 'application/x-ndjson', token, fetcher);
  return listFiles(token, fetcher);
}
const fileName = (space: string, device: string, seq: number) => `${space}.${device}.changes.${String(seq).padStart(10, '0')}.jsonl`;

/** Where the changes of one place go. Only these two exist: the person's hidden folder, and their own file of a family group. */
export interface Box {
  /** Saves one numbered part. Safe to call again with the same one when the answer was lost. */
  put(device: string, seq: number, body: string, token: string): Promise<void>;
  /** Everything that was ever saved there. `web`: this person wrote it on the web. */
  texts(token: string): Promise<{ text: string; web: boolean; /** Of the browser or phone that wrote it. */ device?: string }[]>;
}
export const personalBox = (space: string, generation: string, fetcher: Fetch = (u, i) => fetch(u, i)): Box => ({
  async put(device, seq, body, token) {
    const files = (await listFiles(token, fetcher)).filter((x) => x.appProperties?.space === space), name = fileName(space, device, seq);
    // A phone replaced the whole copy while this tab was open. These changes belong to the old one.
    if (generationOf(files) !== generation) throw new DriveError('restarted');
    if (!files.some((x) => x.name === name)) await upload(name, { space, kind: 'changes', device, seq: String(seq), from: 'web' }, body, 'application/x-ndjson', token, fetcher);
  },
  async texts(token) {
    const mine = spacesOf(await listFiles(token, fetcher)).find((s) => s.id === space);
    return mine ? (await readTexts(mine, token, () => {}, fetcher)).map((text, k) => ({ text, web: mine.files[k].appProperties?.from === 'web' })) : [];
  },
});

/**
 * What puts every row back as the phones have it. A field that a phone changed after the web keeps what the phone
 * wrote. Rows that began on the web are deleted, with the later months that a phone added to them.
 */
export function webChanges(texts: { text: string; web: boolean; device?: string }[]): Change[] {
  type Line = { t: string; id: string; c: Record<string, string> };
  const lines = (text: string) => text.split('\n').filter((l) => l.trim()).map((l) => JSON.parse(l) as Line);
  const devices = new Set(texts.filter((x) => x.web).flatMap((x) => (x.device ? [x.device] : lines(x.text).flatMap((l) => Object.values(l.c).map((c) => c.slice(-8))))));
  // A phone sends whole rows, so its files repeat what the web wrote. A row is the phone's own when it was once there without the web.
  const own = new Set(texts.flatMap((x) => lines(x.text).filter((l) => !Object.values(l.c).some((c) => devices.has(c.slice(-8)))).map((l) => `${l.t}/${l.id}`)));
  const all = mergeAll(texts.map((x) => x.text)), phones = mergeAll(texts.map((x) => x.text), devices);
  const out: Change[] = [], made = (t: string, id: unknown) => typeof id === 'string' && !!all[t]?.has(id) && !own.has(`${t}/${id}`);
  for (const [t, rows] of Object.entries(all)) for (const [id, r] of rows) {
    // Who is in a group, and with which devices, is not a change to take back.
    if (t === 'groups' || t === 'group_members') continue;
    const old = made(t, id) ? undefined : phones[t]?.get(id);
    if (!old || made(t, r.v.parent_transaction_uuid) || made(t, r.v.parent_allocation_uuid)) { if (r.v._deleted !== true && (!old || t !== 'settings')) out.push({ t, id, v: { _deleted: true } }); continue; }
    const v = Object.fromEntries(Object.keys(r.v).filter((f) => devices.has(r.c[f].slice(-8))).map((f) => [f, old.v[f] ?? (f === '_deleted' ? false : null)]).filter(([f, x]) => (r.v[f as string] ?? null) !== x));
    if (Object.keys(v).length) out.push({ t, id, v });
  }
  return out;
}

/** The person may not do this in the group. */
export class Refused extends Error {}
/** What a family group adds: who writes, what they may do, and the first rows to send, so the phones know this device. */
export interface Member { group: string; may(table: string, action: 'create' | 'edit' | 'delete', by: string): boolean; hello: Change[] }

export type Saving = { state: 'saved' | 'saving' } | { state: 'stopped'; why: string };

/** Keeps the rows of one space, adds changes to them, and sends the changes in order. */
export class Saver {
  private readonly clock: Clock;
  private readonly bin: Map<string, Row>;
  private waiting: string[] = [];
  /** Sent as it is until Google has it, so a second try never holds something else. */
  private file: { seq: number; body: string; count: number } | null = null;
  private hello: Change[] = [];
  private timer: ReturnType<typeof setTimeout> | undefined;
  private running = false;
  /** Everything that was changed here, with its times, sent or not. */
  readonly lines: string[] = [];
  private heard = new Set<() => void>();
  status: Saving = { state: 'saved' };

  /** `space`: the login that saves. `seq`: the last part this device saved before. */
  constructor(readonly tables: Tables, readonly space: string, private readonly box: Box, private token: string, readonly member?: Member, readonly device = newDevice(), private readonly pause = 700, private seq = 0) {
    this.clock = new Clock(device);
    this.bin = goneOf(tables);
    this.hello = member?.hello ?? [];
    for (const rows of Object.values(tables)) for (const r of rows.values()) for (const c of Object.values(clocksOf(r))) this.clock.see(c);
  }

  /** Puts the changes in the rows and in the queue. Gives back what undoes them. */
  apply(changes: Change[], restoring = false): Change[] {
    if (!changes.length) return [];
    const m = this.member;
    if (m && !restoring) changes = changes.map((c) => {
      const row = this.tables[c.t]?.get(c.id) ?? this.bin.get(`${c.t}/${c.id}`);
      if (!m.may(c.t, !row ? 'create' : '_deleted' in c.v ? 'delete' : 'edit', String(row?.created_by_uid ?? ''))) throw new Refused();
      return row ? c : { ...c, v: { ...c.v, created_by_uid: this.space } };
    });
    const back = reverse(this.tables, changes), clock = this.clock.next(), send = [...this.hello, ...changes];
    this.hello = [];
    for (const { t, id, v } of send) {
      const rows = (this.tables[t] ??= new Map()), key = `${t}/${id}`;
      const old = rows.get(id) ?? this.bin.get(key), { _deleted, ...fields } = v, row = { ...old, ...fields };
      setClocks(row, { ...(old && clocksOf(old)), ...Object.fromEntries(Object.keys(fields).map((f) => [f, clock])) });
      if (_deleted === true) { rows.delete(id); this.bin.set(key, row); } else if (_deleted === false || rows.has(id) || !old) rows.set(id, row); else this.bin.set(key, row);
    }
    this.queue(send.map((c) => line(c, clock)));
    return back;
  }
  private queue(lines: string[]) {
    this.waiting.push(...lines);
    this.lines.push(...lines);
    this.say({ state: 'saving' });
    clearTimeout(this.timer);
    this.timer = setTimeout(() => void this.send(), this.pause);
  }

  /** The time these changes will have, before they are made. */
  stamp(changes: Change[]): Line[] { const clock = this.clock.next(); return changes.map((c) => stamped(c, clock)); }
  /** Puts in changes that have their own times already, such as what a limited person wrote in their own place. */
  relay(lines: Line[]) {
    if (!lines.length) return;
    for (const { t, id, v, c } of lines) {
      const rows = (this.tables[t] ??= new Map()), key = `${t}/${id}`, old = rows.get(id) ?? this.bin.get(key), at = old ? clocksOf(old) : {}, newer = Object.keys(v).filter((f) => !(at[f] && at[f] >= c[f]));
      const { _deleted, ...fields } = Object.fromEntries(newer.map((f) => [f, v[f]])) as Row, row = { ...old, ...fields };
      setClocks(row, { ...at, ...Object.fromEntries(newer.map((f) => [f, c[f]])) });
      for (const x of Object.values(c)) this.clock.see(x);
      if (_deleted === true) { rows.delete(id); this.bin.set(key, row); } else if (_deleted === false || rows.has(id) || !old) rows.set(id, row); else this.bin.set(key, row);
    }
    this.queue([...this.hello.map((c) => line(c, this.clock.next())), ...lines.map(textOf)]);
    this.hello = [];
  }

  /** Everything the web changed here goes back to what the phones had. Gives back how many rows that is. */
  async takeBack(): Promise<number> {
    await this.send();
    if (this.unsent) throw new DriveError('network');
    const back = await webChanges(await this.box.texts(this.token));
    this.apply(back, true);
    await this.send();
    // Rows that were deleted on an earlier day are whole only in the files.
    if (back.length && !this.unsent) { const now = merge((await this.box.texts(this.token)).map((x) => x.text)); for (const t of Object.keys(this.tables)) delete this.tables[t]; Object.assign(this.tables, now); for (const [k, r] of goneOf(now)) this.bin.set(k, r); }
    return back.length;
  }

  get unsent() { return this.waiting.length > 0 || !!this.file; }
  /** With a new key from Google when the old one is over. */
  async send(token?: string): Promise<void> {
    if (token) this.token = token;
    clearTimeout(this.timer);
    if (this.running) return;
    this.running = true;
    try {
      while (this.unsent) {
        this.say({ state: 'saving' });
        if (!this.file) { const part = this.waiting.slice(0, MOST); this.file = { seq: this.seq + 1, body: part.join('\n'), count: part.length }; }
        const f = this.file;
        await this.box.put(this.device, f.seq, f.body, this.token);
        this.seq = f.seq;
        this.waiting.splice(0, f.count);
        this.file = null;
      }
      this.say({ state: 'saved' });
    } catch (e) { this.say({ state: 'stopped', why: e instanceof DriveError ? e.why : 'network' }); } finally { this.running = false; }
  }

  listen = (f: () => void) => { this.heard.add(f); return () => { this.heard.delete(f); }; };
  private say(s: Saving) { if (s.state === this.status.state && s.state !== 'stopped') return; this.status = s; this.heard.forEach((f) => f()); }
}
