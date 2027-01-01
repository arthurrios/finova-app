// A person's own views: a name and the accounts that are added up in it. rules.md of all-wallets, section 12.
import type { Data, View } from './model';

const START = 'view:';
const cut = (name: string) => [...name.trim()].slice(0, 40).join('').trim();
/** A settings row as a view of this place. Null: another setting, a view of another place, or not understood. */
export function readView(id: string, value: unknown, group?: string): View | null {
  if (typeof value !== 'string' || !value.startsWith(START)) return null;
  try {
    const v = JSON.parse(value.slice(START.length)) as { accounts?: unknown; group?: unknown; name?: unknown; order?: unknown } | null;
    const name = typeof v?.name === 'string' ? cut(v.name) : '', accounts = Array.isArray(v?.accounts) ? [...new Set(v.accounts.filter((x): x is string => typeof x === 'string'))] : [];
    return v && name && accounts.length && (v.group ?? undefined) === group ? { id, name, accounts, order: typeof v.order === 'number' ? v.order : 0 } : null;
  } catch { return null; }
}
/** The keys are in order, so the same view is the same text on every device. */
export const viewText = (v: Omit<View, 'id'>, group?: string) => START + JSON.stringify({ accounts: v.accounts, ...(group ? { group } : {}), name: cut(v.name), order: v.order });
export const planOfView = (id: string) => `${START}${id}`;

/** Main has no id of its own in what is saved. */
export const account = (w: { id: string; main?: boolean }) => (w.main ? 'main' : w.id);
/** Its wallets that are open now. */
export const walletsOf = (data: Data, v: View) => data.wallets.filter((w) => v.accounts.includes(account(w)));
/** The ones with something in them, in the person's order. */
export const shownViews = (data: Data, views: View[]) => (data.wallets.length < 2 ? [] : views.filter((v) => walletsOf(data, v).length).sort((a, b) => a.order - b.order || a.id.localeCompare(b.id)));
/** What is saved after a change: the ticked ones, and those the form could not show, such as an archived wallet. */
export const accountsAfter = (data: Data, ticked: ReadonlySet<string>, old: string[] = []) => { const open = data.wallets.map(account); return [...open.filter((a) => ticked.has(a)), ...old.filter((a) => !open.includes(a))]; };
