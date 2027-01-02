// Money between a person's Personal and a family group (FamilyMoney.swift, FamilyMoneyService.kt). It is two ordinary rows,
// one in each place, with the same link. The group's row counts, and the one in Personal follows it. Pure rules: nothing here talks to Google.
import { tr } from './i18n';
import { goneOf, type Row, type Tables } from './drive';
import { linkFrom, type Link } from './family';
import { monthOf } from './model';
import { memberId } from './private';
import { sorted } from './rights';
import { change, dayFrom, dayValue, derived, gone, make, monthValue, seconds, type Change } from './write';

const str = (v: unknown) => (typeof v === 'string' ? v : '');
export const NOTE_MOST = 120;
export interface Money { link: Link; cents: number; date: string; maker: string }
export interface Question { id: string; amount: number; date: number; note?: string }
export type State = 'waiting' | 'refused' | 'sent';
interface Notes { requests?: Question[]; answers?: Record<string, 'added' | 'returned'>; refused?: string[]; at?: string }

export const groupRow = (id: string) => derived(`familytransfer|${id}|group`);
export const personalRow = (id: string) => derived(`familytransfer|${id}|personal`);
const personOf = (l: Link) => l.from ?? l.to;
const textOf = (l: Link) => sorted(Object.fromEntries(['from', 'groupId', 'id', 'note', 'request', 'to'].filter((k) => l[k as keyof Link]).map((k) => [k, l[k as keyof Link]])));
export const clean = (note: string) => note.trim().slice(0, NOTE_MOST) || undefined;
const when = (date: string): Row => ({ date: dayValue(date), budget_month_date: monthValue(monthOf(date)), unadjusted_date: dayValue(date), series_period: monthValue(monthOf(date)) });

/** One side. `other`: who or what is on the other side, for its name in this person's language, as on the phones. */
function side(l: Link, cents: number, date: string, inGroup: boolean, other: string): Change {
  const income = (l.to != null) !== inGroup;
  return make('transactions', inGroup ? groupRow(l.id) : personalRow(l.id), { title: income ? tr('From {0}', other) : tr('To {0}#money', other), category: 'transfer', type: income ? 'income' : 'expense', amount: cents, ...when(date), business_day_rule: 'exact', is_recurring: false, has_installments: false, family_transfer: textOf(l) });
}
export interface Sides { group: Change[]; /** Only when the money leaves or reaches this login's own Personal. */ personal: Change[] }
/** `name`: of the person whose Personal it is. `id` stays the same when saving is tried again, so nothing is ever made twice. */
export function move(id: string, to: { give: true } | { uid: string }, me: string, group: { id: string; name: string }, name: string, cents: number, date: string, note?: string, request?: string): Sides {
  const l: Link = { id, groupId: group.id, ...('give' in to ? { from: me } : { to: to.uid }), ...(note ? { note } : {}), ...(request ? { request } : {}) };
  return { group: [side(l, cents, date, true, name)], personal: personOf(l) === me ? [side(l, cents, date, false, group.name)] : [] };
}

const notesOf = (t: Tables, group: string, uid: string): Notes => { try { return (JSON.parse(str(t.group_members?.get(memberId(group, uid))?.family_notes)) as Notes) ?? {}; } catch { return {}; } };
const noted = (t: Tables, group: string, me: string, to: (n: Notes) => Notes): Change[] => [change('group_members', memberId(group, me), { family_notes: sorted(to(notesOf(t, group, me))) })];
const answered = (t: Tables, group: string, me: string, id: string, a: 'added' | 'returned') => noted(t, group, me, (n) => ({ ...n, answers: { ...n.answers, [id]: a } }));

/** Every transfer of the group. A row whose link does not name it is not one. */
export const moved = (t: Tables, group: string): Money[] => [...(t.transactions ?? [])].flatMap(([id, r]) => { const link = linkFrom(r.family_transfer); return link && link.groupId === group && groupRow(link.id) === id ? [{ link, cents: Number(r.amount) || 0, date: dayFrom(r.date), maker: str(r.created_by_uid) }] : []; });
const dead = (t: Tables, group: string): Link[] => [...goneOf(t)].flatMap(([k, r]) => { const l = k.startsWith('transactions/') ? linkFrom(r.family_transfer) : undefined; return l && l.groupId === group && k === `transactions/${groupRow(l.id)}` ? [l] : []; });

/** Money the group sent this login, not taken and not sent back. */
export const incoming = (t: Tables, group: string, me: string) => { const a = notesOf(t, group, me).answers ?? {}; return moved(t, group).filter((m) => m.link.to === me && m.maker !== me && !a[m.link.id]); };
/** This login says yes or no to it. */
export const answer = (t: Tables, group: { id: string; name: string }, me: string, m: Money, add: boolean): Sides => ({ group: answered(t, group.id, me, m.link.id, add ? 'added' : 'returned'), personal: add ? [side(m.link, m.cents, m.date, false, group.name)] : [] });

/** What this login asked for, newest first. `refused`: what the owner's side says about it, for someone who sees only a part. */
export function questions(t: Tables, group: string, me: string, refused: string[]): { q: Question; state: State }[] {
  const no = new Set(refused), sent = new Set([...moved(t, group).map((m) => m.link), ...dead(t, group)].map((l) => l.request));
  return [...(notesOf(t, group, me).requests ?? [])].sort((a, b) => b.date - a.date).map((q) => ({ q, state: sent.has(q.id) ? 'sent' : no.has(q.id) ? 'refused' : 'waiting' }));
}
/** Everyone who may decide said no to these. */
export const refusals = (t: Tables, group: string, deciders: string[]): string[] => {
  const view = (() => { try { return (JSON.parse(str(t.groups?.get(group)?.part_view)) as { refused?: string[] }).refused ?? []; } catch { return []; } })();
  return [...deciders.flatMap((uid) => notesOf(t, group, uid).refused ?? []), ...view];
};
/** Settled questions are kept two months. */
export function ask(t: Tables, group: string, me: string, id: string, cents: number, date: string, note: string | undefined, refused: string[], now = seconds()): Change[] {
  const open = new Set(questions(t, group, me, refused).filter((x) => x.state === 'waiting').map((x) => x.q.id)), old = now - 60 * 86400;
  return noted(t, group, me, (n) => ({ ...n, requests: [...(n.requests ?? []).filter((q) => q.id !== id && (open.has(q.id) || q.date > old)), { amount: cents, date: dayValue(date), id, ...(note ? { note } : {}) }] }));
}
export const unask = (t: Tables, group: string, me: string, id: string) => noted(t, group, me, (n) => ({ ...n, requests: (n.requests ?? []).filter((q) => q.id !== id) }));
export const refuse = (t: Tables, group: string, me: string, id: string) => noted(t, group, me, (n) => ({ ...n, refused: [...new Set([...(n.refused ?? []), id])].sort() }));

/** Another amount, day or note, on both sides. */
export function edit(l: Link, cents: number, date: string, note: string | undefined, personal: Tables | undefined): Sides {
  const { note: _old, ...rest } = l, v = { amount: cents, ...when(date), family_transfer: textOf({ ...rest, ...(note ? { note } : {}) }) }, mine = personalRow(l.id);
  return { group: [change('transactions', groupRow(l.id), v)], personal: personal?.transactions?.has(mine) ? [change('transactions', mine, v)] : [] };
}
/** Both sides go. Someone who may not delete in the group gives the money back instead. null: not theirs to delete. */
export function remove(l: Link, me: string, group: Tables | undefined, mayDelete: (maker: string) => boolean, personal: Tables | undefined): Sides | null {
  const row = group?.transactions?.get(groupRow(l.id)), mine = personal?.transactions?.has(personalRow(l.id)) ? [gone('transactions', personalRow(l.id))] : [];
  if (!row) return { group: [], personal: mine };
  if (mayDelete(str(row.created_by_uid))) return { group: [gone('transactions', groupRow(l.id))], personal: mine };
  return l.to === me && mine.length ? { group: answered(group!, l.groupId, me, l.id, 'returned'), personal: mine } : null;
}

/** After reading both places. A group row that is only missing changes nothing. */
export function settle(group: Tables, id: string, me: string, personal: Tables | undefined, decides: boolean, mayDelete: (maker: string) => boolean): Sides {
  const out: Sides = { group: [], personal: [] }, here = (l: Link) => personal?.transactions?.get(personalRow(l.id)), all = moved(group, id);
  for (const m of all) {
    const row = personOf(m.link) === me && here(m.link), held = row && linkFrom(row.family_transfer);
    if (row && !(Number(row.amount) === m.cents && dayFrom(row.date) === m.date && held && textOf(held) === textOf(m.link))) out.personal.push(change('transactions', personalRow(m.link.id), { amount: m.cents, ...when(m.date), family_transfer: textOf(m.link) }));
  }
  for (const l of dead(group, id)) if (personOf(l) === me && here(l)) out.personal.push(gone('transactions', personalRow(l.id)));
  // Money that someone sent back leaves the group.
  if (decides) for (const m of all) if (m.link.to && notesOf(group, id, m.link.to).answers?.[m.link.id] === 'returned' && mayDelete(m.maker)) out.group.push(gone('transactions', groupRow(m.link.id)));
  return out;
}
/** Worth reading Personal for. */
export const touches = (t: Tables, group: string, me: string) => moved(t, group).some((m) => personOf(m.link) === me) || dead(t, group).some((l) => personOf(l) === me);
