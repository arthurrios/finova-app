// Keeps Google's key for its one hour in this browser, so a reload does not ask again. The key only opens Nituva's own
// files in this person's Drive. No amounts, names or group keys are kept: the data is read from Drive each time.
export interface Kept { get(k: string): string | null; set(k: string, v: string): void; drop(k: string): void }
const KEY = 'drive-key', PLACE = 'drive-place';
/** Google's keys last 60 minutes. A little less, so one never ends in the middle of opening. */
export const LASTS = 55 * 60_000;
const browser: Kept = {
  get(k) { try { return localStorage.getItem(k); } catch { return null; } },
  set(k, v) { try { localStorage.setItem(k, v); } catch { /* private window: it asks again next time */ } },
  drop(k) { try { localStorage.removeItem(k); } catch { /* nothing was kept */ } },
};
interface Saved { who: string; key: string; until: number }
const read = (kept: Kept): Saved | null => { try { return JSON.parse(kept.get(KEY) ?? 'null') as Saved | null; } catch { return null; } };

export function keep(who: string, key: string, now = Date.now(), kept = browser) { kept.set(KEY, JSON.stringify({ who, key, until: now + LASTS } satisfies Saved)); }
/** The key of this login while it lasts. One that is over, or of someone else, is thrown away. */
export function kept(who: string, now = Date.now(), from = browser): string {
  const s = read(from);
  if (s && s.who === who && s.until > now && s.until <= now + LASTS && s.key) return s.key;
  if (s) from.drop(KEY);
  return '';
}
export const hasKey = (now = Date.now(), from = browser) => (read(from)?.until ?? 0) > now;
/** Google said no: only the key goes, so the next visit still knows what was open. */
export const dropKey = (from = browser) => from.drop(KEY);
/** Logout, and "Close my data". */
export function forget(from = browser) { from.drop(KEY); from.drop(PLACE); }

/** What was open last: an id only. */
export const keepPlace = (who: string, id: string, to = browser) => to.set(PLACE, `${who} ${id}`);
export const lastPlace = (who: string, from = browser) => { const v = from.get(PLACE) ?? ''; return v.startsWith(`${who} `) ? v.slice(who.length + 1) : ''; };

/** Opens Google's window. Call it straight from a click. */
export async function askKey(me: { id?: string; email: string }): Promise<string> {
  const g = await import('./google');
  await g.prepare();
  const key = await g.askGoogle(me.email);
  if (me.id) keep(me.id, key);
  return key;
}
