// A backup of Personal: one file on this computer with every row, and the changes that bring the rows back to how they were.
// A phone's own backup is a whole database and only opens on the phone.
import { goneOf, type Row, type Tables } from './drive';
import { dayFrom, type Change } from './write';

const VERSION = 1;
export interface Backup { at: number; currency: string; tables: Tables; transactions: number }
/** other: of another account. newer: made by a newer Nituva. */
export class BadBackup extends Error { constructor(readonly why: 'file' | 'newer' | 'other') { super(why); } }

export const backupText = (tables: Tables, space: string, currency: string, now = Date.now()) =>
  JSON.stringify({ nituva: 'backup', version: VERSION, space, at: now, currency, tables: Object.fromEntries(Object.entries(tables).filter(([, rows]) => rows.size).map(([t, rows]) => [t, Object.fromEntries(rows)])) });
export const backupName = (today: string, before = false) => `nituva-${before ? 'before-restore' : 'backup'}-${today}.json`;

const plain = (v: unknown): v is Record<string, unknown> => !!v && typeof v === 'object' && !Array.isArray(v);
export function readBackup(text: string, space: string): Backup {
  let x: unknown;
  try { x = JSON.parse(text); } catch { throw new BadBackup('file'); }
  if (!plain(x) || x.nituva !== 'backup' || typeof x.version !== 'number' || !plain(x.tables)) throw new BadBackup('file');
  if (x.version > VERSION) throw new BadBackup('newer');
  if (x.space !== space) throw new BadBackup('other');
  const tables: Tables = {};
  for (const [t, rows] of Object.entries(x.tables)) {
    if (!/^[a-z_]+$/.test(t) || !plain(rows) || !Object.values(rows).every((r) => plain(r) && Object.values(r).every((v) => v === null || typeof v !== 'object'))) throw new BadBackup('file');
    tables[t] = new Map(Object.entries(rows) as [string, Row][]);
  }
  // Without these it is not a backup of anyone's money, and bringing it back would empty everything.
  if (!Object.keys(tables).length) throw new BadBackup('file');
  return { at: Number(x.at) || 0, currency: String(x.currency ?? ''), tables, transactions: tables.transactions?.size ?? 0 };
}

export interface Plan { changes: Change[]; /** Rows that come back, change and go away. */ back: number; changed: number; gone: number }
export function planRestore(now: Tables, old: Tables): Plan {
  const out: Plan = { changes: [], back: 0, changed: 0, gone: 0 }, bin = goneOf(now);
  for (const [t, rows] of Object.entries(old)) for (const [id, { _deleted: _, ...was }] of rows) {
    const is = now[t]?.get(id), base = is ?? bin.get(`${t}/${id}`), v: Row = is ? {} : { _deleted: false };
    for (const [f, value] of Object.entries(was)) if (!is || (base?.[f] ?? null) !== value) v[f] = value;
    // A value that was put in later goes away.
    for (const f of Object.keys(is ?? {})) if (f !== '_deleted' && !(f in was) && is![f] != null) v[f] = null;
    if (!Object.keys(v).length) continue;
    out.changes.push({ t, id, v });
    if (is) out.changed++; else out.back++;
  }
  for (const [t, rows] of Object.entries(now)) for (const id of rows.keys()) if (!old[t]?.has(id)) { out.changes.push({ t, id, v: { _deleted: true } }); out.gone++; }
  return out;
}
/** First and last day in it. */
export const spanOf = (b: Backup): [string, string] | undefined => { const d = [...(b.tables.transactions?.values() ?? [])].map((r) => dayFrom(r.date)).filter(Boolean).sort(); return d.length ? [d[0], d[d.length - 1]] : undefined; };

export function download(name: string, text: string, type = 'application/json') {
  const a = document.createElement('a'), url = URL.createObjectURL(new Blob([text], { type }));
  a.href = url; a.download = name; a.click();
  setTimeout(() => URL.revokeObjectURL(url), 10_000);
}
