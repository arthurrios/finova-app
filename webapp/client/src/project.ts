// What is copied into a limited person's own place, and what comes back from it. Pure, the same rules as FamilyParts on
// the phones. A row keeps the clocks it has in the group. A field that the person may not have goes empty, with its clock.
import type { Row, Timed } from './drive';
import type { Line } from './save';
import { sees, type Entry, type Rights } from './rights';

export interface RowState { v: Row; c: Record<string, string> }
export type Flat = Map<string, RowState>;
const str = (v: unknown) => (typeof v === 'string' ? v : ''), on = (v: unknown) => v === true || v === 1;
const set = (...x: string[]) => new Set(x);
const json = <T>(v: unknown): T | undefined => { try { const x = JSON.parse(str(v)) as T; return x && typeof x === 'object' ? x : undefined; } catch { return undefined; } };
type Link = { id?: string; from?: string; to?: string };

const OTHERS = set('title', 'category', 'type', 'amount', 'date', 'budget_month_date', 'created_by_uid', '_deleted', 'family_transfer');
const GONE_LINK = set('created_by_uid', 'family_transfer', '_deleted'), TOMB = set('created_by_uid', '_deleted');
/** A card the person may use. Never its limit. */
const CARD = set('name', 'last_four_digits', 'card_brand', 'closing_day', 'due_day', 'card_color', 'created_at', 'created_by_uid', '_deleted');
/** Its dates only. Nothing paid or owed. */
const STATEMENT = set('credit_card_uuid', 'closing_date', 'due_date', 'is_dates_overridden', 'created_at', 'created_by_uid', '_deleted');
const NEVER = set('statement_payment_uuid', 'import_batch_uuid'), LINKS = set('credit_card_uuid', 'statement_uuid');
const GROUP = set('name', 'currency', 'owner_uid', 'created_at', '_deleted');
const MEMBER = set('uid', 'name', 'role', 'device_ids', 'is_removed', 'joined_at', 'photo', '_deleted');
const SELF = new Set([...MEMBER, 'permissions', 'publishes', 'cloud_id', 'access', 'place', 'family_notes']);

const keep = (fields: (f: string) => boolean, r: RowState): RowState => ({ v: Object.fromEntries(Object.entries(r.v).map(([f, x]) => [f, fields(f) ? x : typeof x === 'boolean' ? false : f === 'publishes' ? 0 : null])), c: { ...r.c } });
const only = (s: Set<string>, r: RowState) => keep((f) => s.has(f), r);
export const catKey = (v: unknown) => str(v).replace(/^category\./, '');

/** A row that counts as spending or income. Not a statement, its payment, a move, one paid early, or the first row of a series. */
function entryOf(id: string, r: RowState, shown?: Record<string, boolean>): Entry | undefined {
  const v = r.v;
  if (v._deleted === true || on(v.is_credit_card_statement) || on(v.is_statement_payment) || str(v.wallet_transfer_uuid) || str(v.settled_by_transaction_uuid)) return undefined;
  if ((on(v.is_recurring) || on(v.has_installments)) && !str(v.parent_transaction_uuid)) return undefined;
  if (typeof v.amount !== 'number' || typeof v.date !== 'number') return undefined;
  return { id, title: str(v.title), key: catKey(v.category), amount: v.amount, income: str(v.type).toLowerCase() === 'income', by: str(v.created_by_uid), date: '', shown };
}

/** Everything the person's place must hold. `view` and its clock: what was worked out for them. */
export function project(rows: Timed, group: string, person: string, r: Rights, view: string, clock: string): Flat {
  const out: Flat = new Map(), used = new Set(Object.entries(r.shares).filter(([, c]) => c.kind !== 'hidden').map(([k]) => k)), uses = (card: unknown) => !!r.cards?.includes(str(card));
  const shown = json<Record<string, Record<string, boolean>>>(rows.groups?.get(group)?.v.family_visibility) ?? {};
  for (const [id, row] of rows.transactions ?? []) {
    const at = `transactions/${id}`, mine = str(row.v.created_by_uid) === person, link = json<Link>(row.v.family_transfer), theirs = !!link && (link.from ?? link.to) === person;
    if (row.v._deleted === true) {
      if (theirs) out.set(at, only(GONE_LINK, row));
      // Google Drive has no other way to say that a row of their own is gone.
      else if (mine) out.set(at, only(TOMB, row));
      continue;
    }
    if (mine) {
      if (on(row.v.is_credit_card_statement) || on(row.v.is_statement_payment)) continue;
      const card = uses(row.v.credit_card_uuid);
      out.set(at, keep((f) => !NEVER.has(f) && (card || !LINKS.has(f)), row));
    } else {
      const e = entryOf(id, row, shown[id]);
      if (!e || (!theirs && !sees(e, person, r))) continue;
      out.set(at, only(OTHERS, row));
    }
    if (str(row.v.category)) used.add(catKey(row.v.category));
  }
  const live = (t: string) => [...(rows[t] ?? [])].filter(([, x]) => x.v._deleted !== true);
  for (const [id, row] of live('groups')) if (id === group) { const g = only(GROUP, row); out.set(`groups/${id}`, { v: { ...g.v, part_view: view }, c: { ...g.c, part_view: clock } }); }
  for (const [id, row] of live('group_members')) out.set(`group_members/${id}`, only(str(row.v.uid) === person ? SELF : MEMBER, row));
  // A name can say a lot: only the ones they meet, or made.
  for (const [id, row] of rows.categories ?? []) { const mine = str(row.v.created_by_uid) === person; if (row.v._deleted === true) { if (mine) out.set(`categories/${id}`, only(TOMB, row)); } else if (mine || used.has(str(row.v.key))) out.set(`categories/${id}`, row); }
  for (const [id, row] of live('credit_cards')) if (r.cards?.includes(id)) out.set(`credit_cards/${id}`, only(CARD, row));
  for (const [id, row] of live('credit_card_statements')) if (uses(row.v.credit_card_uuid)) out.set(`credit_card_statements/${id}`, only(STATEMENT, row));
  // No budgets, allocations, wallets or anything else.
  return out;
}

const OWN_ROW = set('name', 'device_ids', 'photo', 'is_removed', 'publishes', 'family_notes');
/** What the person wrote in their place, for the group: only their kind of rows, only what they may change, and only newer fields. */
export function inbound(theirs: Timed, rows: Timed, member: { id: string; uid: string }, r: Rights | undefined, now = Date.now()): Line[] {
  const own = theirs.group_members?.get(member.id)?.v ?? {}, phones = new Set([...(json<unknown[]>(rows.group_members?.get(member.id)?.v.device_ids) ?? []), ...(json<unknown[]>(own.device_ids) ?? [])].map(str)), out: Line[] = [];
  const uses = (card: unknown) => !str(card) || !!r?.cards?.includes(str(card));
  for (const [t, list] of Object.entries(theirs)) for (const [id, row] of list) {
    const here = rows[t]?.get(id);
    let allowed = (_f: string) => true;
    if (t === 'group_members') { if (id !== member.id) continue; allowed = (f) => OWN_ROW.has(f); }
    else {
      if (t === 'transactions') {
        // Money leaves the group only through people who see everything.
        if (json<Link>(row.v.family_transfer)?.to != null && row.v.family_transfer !== here?.v.family_transfer) continue;
        // A card they may not use: the expense comes without it.
        if (!uses(row.v.credit_card_uuid)) allowed = (f) => !LINKS.has(f);
      } else if (t === 'credit_card_statements') { if (here || !str(row.v.credit_card_uuid) || !uses(row.v.credit_card_uuid)) continue; allowed = (f) => STATEMENT.has(f); }
      else if (t !== 'categories') continue;
      if (!r) continue;
      if (!here) { if (!r.add || str(row.v.created_by_uid) !== member.uid) continue; }
      else if (r.edits === 'none' || (r.edits === 'own' && str(here.v.created_by_uid) !== member.uid)) continue;
    }
    // A field whose clock is not one of their phones came with the owner's copy, or is not theirs to send.
    const fields = Object.keys(row.v).filter((f) => allowed(f) && phones.has(row.c[f].slice(-8)) && Number(row.c[f].slice(0, 16)) < now + 86_400_000 && !(here?.c[f] && here.c[f] >= row.c[f]) && !(here && f === 'created_by_uid'));
    if (fields.length) out.push({ t, id, v: Object.fromEntries(fields.map((f) => [f, row.v[f]])), c: Object.fromEntries(fields.map((f) => [f, row.c[f]])) });
  }
  return out;
}
/** The same rows, with the same values and clocks. The clock of what was worked out may differ. */
export const digestText = (rows: Flat) => [...rows].sort(([a], [b]) => (a < b ? -1 : 1)).map(([k, r]) => `${k} ${JSON.stringify(Object.keys(r.v).sort().map((f) => [f, r.v[f], f === 'part_view' ? '' : r.c[f]]))}`).join('\n');
