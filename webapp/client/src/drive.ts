// Reads the copy that the phone apps keep in the person's own Google Drive (docs/sync-wire-format.md).
// It only lists and downloads: what saves is in save.ts. Nothing is kept outside the memory of this tab.

export type Value = string | number | boolean | null;
export type Row = Record<string, Value>;
/** Table to row id to fields. Deleted rows are already out. */
export type Tables = Record<string, Map<string, Row>>;
interface Change { t: string; id: string; v: Record<string, Value>; c: Record<string, string> }
export interface DriveFile { id: string; name: string; createdTime?: string; appProperties?: Record<string, string> }
/** One Nituva login that saved data in this Drive. */
export interface Space { id: string; files: DriveFile[]; last: string; waiting: boolean; missing: number; /** It began here, on the web, not on a phone. */ web: boolean; /** Changes when a phone starts the whole copy again. */ generation: string }
export type Fetch = (url: string, init?: RequestInit) => Promise<Response>;

export type Trouble = 'sign_in' | 'permission' | 'off' | 'network' | 'file' | 'group' | 'update' | 'waiting' | 'exists' | 'full' | 'restarted' | 'share' | 'owner' | 'crowd' | 'stranger' | 'removed' | 'icloud' | 'already' | 'login';
/** `detail` is Google's short reason, such as "403 accessNotConfigured". It never holds data. */
export class DriveError extends Error { constructor(readonly why: Trouble, readonly detail = '') { super(why); } }
const reason = (body: string) => /"reason":\s*"(\w+)"/.exec(body)?.[1] ?? '';

export const API = 'https://www.googleapis.com/drive/v3/files';
export const CLOCK = /^(\d{16})-[0-9a-f]{4}-[0-9a-f]{8}$/;
const wait = (ms: number) => new Promise((r) => setTimeout(r, ms));

export async function get(url: string, token: string, fetcher: Fetch): Promise<string> {
  for (let tries = 0; ; tries++) {
    let detail = 'no answer';
    try {
      const r = await fetcher(url, { headers: { authorization: `Bearer ${token}` }, cache: 'no-store' });
      const body = await r.text();
      if (r.ok) return body;
      detail = `${r.status} ${reason(body)}`.trim();
      if (r.status === 401) throw new DriveError('sign_in', detail);
      if (/accessNotConfigured|SERVICE_DISABLED/.test(body)) throw new DriveError('off', detail);
      // Google also says 403 for "too fast", which is worth another try.
      if (r.status === 403 && !/rateLimit/i.test(body)) throw new DriveError('permission', detail);
      if (r.status === 404) throw new DriveError('file', detail);
    } catch (e) { if (e instanceof DriveError) throw e; }
    if (tries === 3) throw new DriveError('network', detail);
    await wait(400 * 2 ** tries);
  }
}

export const findSpaces = async (token: string, fetcher: Fetch = fetch): Promise<Space[]> => spacesOf(await listFiles(token, fetcher));

export async function listFiles(token: string, fetcher: Fetch = fetch): Promise<DriveFile[]> {
  const files: DriveFile[] = [];
  let page = '';
  do {
    const q = new URLSearchParams({ spaces: 'appDataFolder', pageSize: '1000', fields: 'nextPageToken,files(id,name,createdTime,appProperties)', ...(page ? { pageToken: page } : {}) });
    const r = JSON.parse(await get(`${API}?${q}`, token, fetcher)) as { files?: DriveFile[]; nextPageToken?: string };
    files.push(...(r.files ?? []));
    page = r.nextPageToken ?? '';
  } while (page);
  return files;
}

export const generationOf = (files: DriveFile[]) => files.filter((f) => f.appProperties?.kind === 'generation').map((f) => `${(f.appProperties?.at ?? '0').padStart(16, '0')} ${f.appProperties?.generation ?? ''}`).sort().at(-1) ?? '';
/** Groups the files by login, and keeps only what can be read: each device's files in order, with no gap. */
export function spacesOf(files: DriveFile[]): Space[] {
  const out: Space[] = [];
  const names = new Set(files.map((f) => f.appProperties?.space).filter((s): s is string => !!s));
  for (const id of names) {
    const mine = files.filter((f) => f.appProperties?.space === id);
    const kind = (k: string) => mine.filter((f) => f.appProperties?.kind === k);
    const at = (f: DriveFile) => Number(f.appProperties?.at ?? 0);
    const fresh = kind('generation').sort((a, b) => at(b) - at(a))[0];
    const changes = kind('changes').map((f) => ({ f, device: f.appProperties?.device ?? '', seq: Number(f.appProperties?.seq) })).filter((x) => x.device && x.seq > 0)
      .sort((a, b) => (a.device < b.device ? -1 : a.device > b.device ? 1 : a.seq - b.seq));
    const last: Record<string, number> = {};
    const good = changes.filter((x) => { const n = last[x.device] ?? 0; if (x.seq !== n + 1 && x.seq !== n) return false; last[x.device] = x.seq; return true; });
    const waiting = fresh?.appProperties?.ready === '0', web = kind('owner').some((f) => f.appProperties?.from === 'web');
    if (good.length || changes.length || waiting) out.push({ id, files: good.map((x) => x.f), last: changes.map((x) => x.f.createdTime ?? '').sort().at(-1) ?? '', waiting, missing: changes.length - good.length, web, generation: generationOf(mine) });
  }
  return out.sort((a, b) => b.last.localeCompare(a.last));
}

export const readSpace = async (space: Space, token: string, onProgress: (done: number, all: number) => void, fetcher: Fetch = fetch): Promise<Tables> => merge(await readTexts(space, token, onProgress, fetcher));
export async function readTexts(space: Space, token: string, onProgress: (done: number, all: number) => void, fetcher: Fetch = fetch): Promise<string[]> {
  const texts: string[] = new Array(space.files.length);
  let next = 0, done = 0;
  onProgress(0, texts.length);
  const worker = async () => {
    while (next < texts.length) {
      const k = next++;
      texts[k] = await get(`${API}/${encodeURIComponent(space.files[k].id)}?alt=media`, token, fetcher);
      onProgress(++done, texts.length);
    }
  };
  await Promise.all(Array.from({ length: 6 }, worker));
  return texts;
}

/** When, and on which phone, each field of a row was last written. Needed to say who changed what in a group. */
const clocks = new WeakMap<Row, Record<string, string>>();
export const clocksOf = (row: Row) => clocks.get(row) ?? {};

export const setClocks = (row: Row, c: Record<string, string>) => { clocks.set(row, c); };

/** Every row with its clocks, deleted ones too. */
export type Timed = Record<string, Map<string, { v: Row; c: Record<string, string> }>>;
/** Field by field, the newest clock wins. The same rule as SyncFieldMerge.swift. Deleted rows are still in. */
export function mergeAll(files: string[], without?: Set<string>): Timed {
  const tables: Timed = {};
  for (const text of files) {
    for (const line of text.split('\n')) {
      if (!line.trim()) continue;
      let ch: Change;
      try { ch = JSON.parse(line) as Change; } catch { throw new DriveError('file'); }
      if (!ch || typeof ch.t !== 'string' || typeof ch.id !== 'string' || !ch.v || !ch.c) throw new DriveError('file');
      const table = (tables[ch.t] ??= new Map());
      let row = table.get(ch.id);
      if (!row) table.set(ch.id, (row = { v: Object.create(null), c: Object.create(null) }));
      for (const [field, value] of Object.entries(ch.v)) {
        const clock = ch.c[field], old = row.c[field];
        if (!CLOCK.test(clock ?? '') || without?.has(clock.slice(-8))) continue;
        // Two values nobody edited (time zero) can not be ordered: the later file stays.
        const neither = old && Number(old.slice(0, 16)) === 0 && Number(clock.slice(0, 16)) === 0;
        if (!old || neither || clock > old) { row.v[field] = value; row.c[field] = clock; }
      }
    }
  }
  return tables;
}
export function merge(files: string[]): Tables {
  const out: Tables = {}, gone = goneOf(out);
  for (const [t, rows] of Object.entries(mergeAll(files))) out[t] = new Map([...rows].filter(([id, r]) => {
    // The statements of a deleted card stay, with its name and in its wallet. Money that moved between Personal and a group goes on both sides.
    if (r.v._deleted === true && (t === 'credit_cards' || (t === 'transactions' && r.v.family_transfer))) { clocks.set(r.v, r.c); gone.set(`${t}/${id}`, r.v); }
    return r.v._deleted !== true;
  }).map(([id, r]) => { clocks.set(r.v, r.c); return [id, r.v]; }));
  return out;
}
const bins = new WeakMap<Tables, Map<string, Row>>();
/** Deleted rows by "table/id": the cards, money that moved to or from a group, and what was deleted here. */
export function goneOf(tables: Tables): Map<string, Row> { let m = bins.get(tables); if (!m) bins.set(tables, m = new Map()); return m; }
