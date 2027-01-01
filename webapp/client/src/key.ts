// Keeps Google's key for its one hour in this browser, so a reload does not ask again. The key only opens Nituva's own
// files in this person's Drive. For weeks: next to it stays a long-lasting key that only our server can unlock, for this
// login only (server/connect.js). No amounts, names or group keys are kept: the data is read from Drive each time.
import { DriveError } from './drive';
import type { Box } from './save';

export interface Kept { get(k: string): string | null; set(k: string, v: string): void; drop(k: string): void }
const KEY = 'drive-key', PLACE = 'drive-place', LOCK = 'drive-lock';
/** Google's keys last 60 minutes. A little less, so one never ends in the middle of opening. */
export const LASTS = 55 * 60_000;
const browser: Kept = {
  get(k) { try { return localStorage.getItem(k); } catch { return null; } },
  set(k, v) { try { localStorage.setItem(k, v); } catch { /* private window: it asks again next time */ } },
  drop(k) { try { localStorage.removeItem(k); } catch { /* nothing was kept */ } },
};
interface Saved { who: string; key: string; until: number }
const read = (kept: Kept): Saved | null => { try { return JSON.parse(kept.get(KEY) ?? 'null') as Saved | null; } catch { return null; } };

export function keep(who: string, key: string, now = Date.now(), kept = browser, lasts = LASTS) { kept.set(KEY, JSON.stringify({ who, key, until: now + Math.min(lasts, LASTS) } satisfies Saved)); }
/** The key of this login while it lasts. One that is over, or of someone else, is thrown away. */
export function kept(who: string, now = Date.now(), from = browser): string {
  const s = read(from);
  if (s && s.who === who && s.until > now && s.until <= now + LASTS && s.key) return s.key;
  if (s) from.drop(KEY);
  return '';
}
export const hasKey = (now = Date.now(), from = browser) => (read(from)?.until ?? 0) > now || !!from.get(LOCK);
/** Google said no: only the key goes, so the next visit still knows what was open. */
export const dropKey = (from = browser) => from.drop(KEY);
/** Logout, and "Close my data". */
export function forget(from = browser) { from.drop(KEY); from.drop(PLACE); from.drop(LOCK); }

/** What was open last: an id only. */
export const keepPlace = (who: string, id: string, to = browser) => to.set(PLACE, `${who} ${id}`);
export const lastPlace = (who: string, from = browser) => { const v = from.get(PLACE) ?? ''; return v.startsWith(`${who} `) ? v.slice(who.length + 1) : ''; };

interface Login { id?: string; email: string; connect?: boolean }
const lockOf = (who: string, from: Kept) => { const v = from.get(LOCK) ?? ''; return v.startsWith(`${who} `) ? v.slice(who.length + 1) : ''; };
/** This login can go on without Google's window. */
export const connected = (me: Login, from = browser) => !!me.id && (!!kept(me.id, Date.now(), from) || (!!me.connect && !!lockOf(me.id, from)));

let asking: Promise<string> | null = null;
/** The key of now, or the next one from the server. Empty: only Google's window can help. */
export async function quietKey(me: Login, from = browser, fetcher: typeof fetch = (u, i) => fetch(u, i)): Promise<string> {
  const now = me.id ? kept(me.id, Date.now(), from) : '', locked = me.id && me.connect ? lockOf(me.id, from) : '';
  if (now || !locked) return now;
  return (asking ??= (async () => {
    let r: Response;
    try { r = await fetcher('/api/drive/key', { method: 'POST', headers: { 'content-type': 'application/json' }, body: JSON.stringify({ locked }) }); } catch { throw new DriveError('network', 'no answer'); }
    // Google or the 60 days ended it.
    if (r.status === 410) { from.drop(LOCK); return ''; }
    if (r.status === 401 || r.status === 404) return '';
    if (!r.ok) throw new DriveError('network', String(r.status));
    const { key, seconds } = (await r.json()) as { key: string; seconds: number };
    keep(me.id!, key, Date.now(), from, (seconds - 300) * 1000);
    return key;
  })().finally(() => { asking = null; }));
}

/** Saving goes on after Google's hour: a key that is over is changed for the next one. */
export function renewing(box: Box, me: Login, from = browser, fetcher?: typeof fetch): Box {
  const go = async <T,>(token: string, work: (key: string) => Promise<T>) => {
    const key = (await quietKey(me, from, fetcher)) || token;
    try { return await work(key); } catch (e) {
      if (!(e instanceof DriveError) || e.why !== 'sign_in') throw e;
      dropKey(from);
      const next = await quietKey(me, from, fetcher);
      if (!next) throw e;
      return work(next);
    }
  };
  return { put: (device, seq, body, token) => go(token, (k) => box.put(device, seq, body, k)), texts: (token) => go(token, (k) => box.texts(k)) };
}

/** Our server's way to Google, in a small window. It answers on a channel that only pages of this address hear. */
function connectWindow(me: Login): Promise<string> {
  const tab = crypto.randomUUID(), w = window.open(`/api/drive/start?tab=${tab}`, 'nituva-drive', 'popup,width=500,height=680');
  if (!w) return Promise.reject(Object.assign(new Error(), { code: 'popup-blocked' }));
  return new Promise((done, fail) => {
    const channel = new BroadcastChannel('nituva-drive'), end = () => { channel.close(); clearInterval(watch); };
    // Google's pages cut the tie with this one, so the window can look closed while it is open. It counts as closed only
    // when the person is back here. Its answer can also come a moment later.
    let shut = 0;
    const watch = setInterval(() => { shut = w.closed && document.hasFocus() ? shut + 1 : 0; if (shut > 7) { end(); fail(Object.assign(new Error(), { code: 'closed' })); } }, 500);
    channel.onmessage = ({ data: d }: MessageEvent<{ tab: string; key?: string; seconds?: number; locked?: string; error?: string }>) => {
      if (d.tab !== tab && d.tab !== '') return;
      end();
      if (!d.key) return fail(d.error === 'closed' ? Object.assign(new Error(), { code: 'closed' }) : new DriveError(d.error === 'permission' || d.error === 'network' ? d.error : 'sign_in'));
      keep(me.id!, d.key, Date.now(), browser, ((d.seconds ?? 3600) - 300) * 1000);
      if (d.locked) browser.set(LOCK, `${me.id} ${d.locked}`);
      done(d.key);
    };
  });
}

/** Opens Google's window. Call it straight from a click. */
export async function askKey(me: Login): Promise<string> {
  if (me.connect && me.id) return connectWindow(me);
  const g = await import('./google');
  await g.prepare();
  const key = await g.askGoogle(me.email);
  if (me.id) keep(me.id, key);
  return key;
}
