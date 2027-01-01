// Saves what a person does on the web into the hidden Nituva folder of their own Google Drive, in the
// files the phone apps read (docs/sync-wire-format.md). It only ever adds files: none is changed or deleted.
// So everything the web ever did can be taken back: see webChanges. What is not sent yet lives in this tab's memory.
import { CLOCK, clocksOf, DriveError, generationOf, listFiles, mergeAll, readTexts, spacesOf, type DriveFile, type Fetch, type Row, type Tables } from './drive';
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

const line = (c: Change, clock: string) => JSON.stringify({ t: c.t, id: c.id, v: c.v, c: Object.fromEntries(Object.keys(c.v).map((f) => [f, clock])), s: 1 })
  // The smallest number of 64 bits has more digits than JavaScript writes, and a phone can not read the rounded one.
  .replaceAll(String(ALL_HISTORY), '-9223372036854775808');

async function upload(name: string, props: Record<string, string>, body: string, type: string, token: string, fetcher: Fetch) {
  const edge = `nituva-${newDevice()}${newDevice()}`;
  const meta = JSON.stringify({ name, parents: ['appDataFolder'], appProperties: props });
  let r: Response;
  try {
    r = await fetcher(UPLOAD, { method: 'POST', headers: { authorization: `Bearer ${token}`, 'content-type': `multipart/related; boundary=${edge}` },
      body: `--${edge}\r\nContent-Type: application/json; charset=UTF-8\r\n\r\n${meta}\r\n--${edge}\r\nContent-Type: ${type}\r\n\r\n${body}\r\n--${edge}--` });
  } catch { throw new DriveError('network', 'no answer'); }
  if (r.ok) return;
  const text = await r.text(), why = /"reason":\s*"(\w+)"/.exec(text)?.[1] ?? '', detail = `${r.status} ${why}`.trim();
  if (r.status === 401) throw new DriveError('sign_in', detail);
  if (/storageQuota/i.test(why)) throw new DriveError('full', detail);
  if (r.status === 403 && !/rateLimit/i.test(why)) throw new DriveError('permission', detail);
  throw new DriveError('network', detail);
}

/** True when nobody saved Nituva data in this Drive yet. A start on the web that stopped half way does not count. */
export const isEmpty = (files: DriveFile[], space: string) => files.every((f) => f.appProperties?.space === space && f.appProperties.kind === 'owner' && f.appProperties.from === 'web');

/**
 * Makes the space of someone who has no data. It looks at the Drive again right before, so a phone that
 * connected in the meantime is never mixed up with a second start.
 */
export async function begin(space: string, first: Change[], token: string, fetcher: Fetch = fetch): Promise<DriveFile[]> {
  const files = await listFiles(token, fetcher);
  if (!isEmpty(files, space)) throw new DriveError('exists');
  if (!files.length) await upload(`${space}.owner.json`, { space, kind: 'owner', account: space, from: 'web' }, JSON.stringify({ account: space }), 'application/json', token, fetcher);
  const device = newDevice(), clock = new Clock(device).next();
  await upload(fileName(space, device, 1), { space, kind: 'changes', device, seq: '1', from: 'web' }, first.map((c) => line(c, clock)).join('\n'), 'application/x-ndjson', token, fetcher);
  return listFiles(token, fetcher);
}
const fileName = (space: string, device: string, seq: number) => `${space}.${device}.changes.${String(seq).padStart(10, '0')}.jsonl`;

/**
 * What puts every row back as the phones have it: it reads the folder without the files of the web, and with them.
 * A field that a phone changed after the web keeps what the phone wrote. Rows that began on the web are deleted,
 * with the later months that a phone added to them.
 */
export async function webChanges(space: string, token: string, fetcher: Fetch = fetch): Promise<Change[]> {
  const mine = spacesOf(await listFiles(token, fetcher)).find((s) => s.id === space);
  if (!mine) return [];
  const texts = await readTexts(mine, token, () => {}, fetcher), web = (k: number) => mine.files[k].appProperties?.from === 'web';
  const devices = new Set(mine.files.filter((_, k) => web(k)).map((f) => f.appProperties?.device)), all = mergeAll(texts), phones = mergeAll(texts.filter((_, k) => !web(k)));
  const out: Change[] = [], made = (t: string, id: unknown) => typeof id === 'string' && !!all[t]?.has(id) && !phones[t]?.has(id);
  for (const [t, rows] of Object.entries(all)) for (const [id, r] of rows) {
    const old = phones[t]?.get(id);
    if (!old || made(t, r.v.parent_transaction_uuid) || made(t, r.v.parent_allocation_uuid)) { if (r.v._deleted !== true && (!old || t !== 'settings')) out.push({ t, id, v: { _deleted: true } }); continue; }
    const v = Object.fromEntries(Object.keys(r.v).filter((f) => devices.has(r.c[f].slice(-8))).map((f) => [f, old.v[f] ?? (f === '_deleted' ? false : null)]).filter(([f, x]) => (r.v[f as string] ?? null) !== x));
    if (Object.keys(v).length) out.push({ t, id, v });
  }
  return out;
}

export type Saving = { state: 'saved' | 'saving' } | { state: 'stopped'; why: string };

/** Keeps the rows of one space, adds changes to them, and sends the changes in order. */
export class Saver {
  private readonly clock: Clock;
  private readonly bin = new Map<string, Row>();
  private waiting: string[] = [];
  /** Sent as it is until Google has it, so a second try never holds something else. */
  private file: { seq: number; body: string; count: number } | null = null;
  private seq = 0;
  private timer: ReturnType<typeof setTimeout> | undefined;
  private running = false;
  private heard = new Set<() => void>();
  status: Saving = { state: 'saved' };

  constructor(readonly tables: Tables, readonly space: string, private readonly generation: string, private token: string, private readonly fetcher: Fetch = (u, i) => fetch(u, i), readonly device = newDevice(), private readonly pause = 700) {
    this.clock = new Clock(device);
    for (const rows of Object.values(tables)) for (const r of rows.values()) for (const c of Object.values(clocksOf(r))) this.clock.see(c);
  }

  /** Puts the changes in the rows and in the queue. Gives back what undoes them. */
  apply(changes: Change[]): Change[] {
    if (!changes.length) return [];
    const back = reverse(this.tables, changes), clock = this.clock.next();
    for (const { t, id, v } of changes) {
      const rows = (this.tables[t] ??= new Map()), key = `${t}/${id}`;
      const { _deleted, ...fields } = v, row = { ...(rows.get(id) ?? this.bin.get(key)), ...fields };
      if (_deleted === true) { rows.delete(id); this.bin.set(key, row); } else rows.set(id, row);
    }
    this.waiting.push(...changes.map((c) => line(c, clock)));
    this.say({ state: 'saving' });
    clearTimeout(this.timer);
    this.timer = setTimeout(() => void this.send(), this.pause);
    return back;
  }

  /** Everything the web changed here goes back to what the phones had. Gives back how many rows that is. */
  async takeBack(): Promise<number> {
    await this.send();
    if (this.unsent) throw new DriveError('network');
    const back = await webChanges(this.space, this.token, this.fetcher);
    this.apply(back);
    await this.send();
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
        const f = this.file, name = fileName(this.space, this.device, f.seq);
        const files = (await listFiles(this.token, this.fetcher)).filter((x) => x.appProperties?.space === this.space);
        // A phone replaced the whole copy while this tab was open. These changes belong to the old one.
        if (generationOf(files) !== this.generation) throw new DriveError('restarted');
        // The answer of an earlier try may have been lost while the file did arrive.
        if (!files.some((x) => x.name === name)) await upload(name, { space: this.space, kind: 'changes', device: this.device, seq: String(f.seq), from: 'web' }, f.body, 'application/x-ndjson', this.token, this.fetcher);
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
