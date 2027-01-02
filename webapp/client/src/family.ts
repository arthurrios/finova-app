// The people of a family group: who they are, what each one sees, and who added or changed a row. Pure rules, from
// GroupRowHistory.swift, FamilyAccess.swift, FamilyMoney.swift and RepeatText.swift. Only reading.
import { tr } from './i18n';
import { clocksOf, type Row, type Tables, type Value } from './drive';
import { standOf, type Stand } from './private';
import { isLimited, readRights, type Rights } from './rights';
import { budgetMonth, dateLabel, weekday, type Data, type Month, type Tx } from './model';

export type Preset = 'partner' | 'independent' | 'teen' | 'child' | 'helper';
export type Share = { kind: 'progress' | 'addOnly' | 'full' } | { kind: 'ownLimit'; cents: number };
export interface Access { preset: Preset; custom: boolean; balance: boolean; income: boolean; others: boolean; add: boolean; edits: 'none' | 'own' | 'all'; invite: boolean; change: boolean; /** Category name to choice. Hidden ones are not here. */ shares: [string, Share][]; /** One limit for everything. */ simple?: number; cards: string[]; alerts: string[] }
export interface Person { id: string; name: string; first: string; initials: string; photo?: string; owner: boolean; /** Left or was removed: the rows stay. */ gone: boolean; role: string; /** What the owner chose. Missing: today's switches, and the person sees everything. */ access?: Access; can: { add: boolean; edits: Access['edits']; invite: boolean }; /** May say yes when someone asks for money. */ decides: boolean; /** The same choice, as it is stored. */ rights?: Rights; /** Sees only a part, or will. Also when this page can not read the choice. */ limited?: boolean; /** Limited: how far it is. */ stand?: Stand; /** In the group through iCloud: only the owner's iPhone can move them. */ icloud?: boolean }
export interface Log { /** Missing: an old row, from before the group kept who adds. */ by?: string; at?: number; /** Newest first. `by` is missing when no member has that phone. */ changes: { by?: string; at: number; text: string }[] }
export interface Link { id: string; groupId: string; from?: string; to?: string; note?: string; request?: string; waiting?: boolean }
export interface Ask { id: string; by: string; cents: number; date: string; note?: string }

const str = (v: unknown) => (typeof v === 'string' ? v : '');
const read = <T>(v: unknown): T | undefined => { try { const x = JSON.parse(str(v)) as T; return x && typeof x === 'object' ? x : undefined; } catch { return undefined; } };
const PRESETS: Preset[] = ['partner', 'independent', 'teen', 'child', 'helper'];
export const PRESET: Record<Preset, [string, string]> = {
  partner: [tr('Partner'), tr('Sees and does everything, like the owner.')], independent: [tr('Independent'), tr('Has their own money in Personal. In the group, sees only what the owner chooses.')],
  teen: [tr('Teen'), tr('Has a limit in each allocation, and sees only their own expenses.')], child: [tr('Child'), tr('Has one simple limit for everything.')], helper: [tr('Helper'), tr('Adds expenses where allowed. Sees no amounts left.')],
};
export const ALERTS: Record<string, string> = { limit: tr('Their limit'), changes: tr('Changes to their limits'), allocation: tr('Shared allocations'), activity: tr('What other people add'), balance: tr('Low balance') };

type Stored = { preset?: string; hasOwnMoney?: boolean; seesBalance?: boolean; seesIncome?: boolean; seesOthersExpenses?: boolean; canAdd?: boolean; edits?: string; canInvite?: boolean; canChangeAccess?: boolean; shares?: Record<string, Record<string, { _0?: number }>>; simpleLimit?: number; alertNames?: string[]; cards?: string[] };
/** FamilyAccess. A text this page can not read counts as no choice made. */
export function accessFrom(text: Value | undefined, cat: (key: string) => string, card: (id: string) => string | undefined): Access | undefined {
  const a = read<Stored>(text), base = a && PRESETS.find((p) => p === a.preset);
  if (!a || !base) return undefined;
  const preset: Preset = a.hasOwnMoney ? 'independent' : base, all = preset === 'partner';
  const edits = a.edits === 'all' || a.edits === 'none' ? a.edits : 'own';
  const shares: Access['shares'] = [];
  for (const [key, held] of Object.entries(a.shares ?? {})) {
    const kind = Object.keys(held ?? {})[0];
    if (kind === 'ownLimit') shares.push([cat(key), { kind, cents: Number(held.ownLimit?._0) || 0 }]);
    else if (kind === 'progress' || kind === 'addOnly' || kind === 'full') shares.push([cat(key), { kind }]);
  }
  const balance = !!a.seesBalance, income = !!a.seesIncome, others = !!a.seesOthersExpenses, add = a.canAdd !== false, invite = !!a.canInvite, change = !!a.canChangeAccess;
  const custom = balance !== all || income !== all || others !== all || !add || edits !== (all ? 'all' : 'own') || invite !== all || change;
  const whole = all && balance && income && others, kinds = new Set(shares.map(([, s]) => s.kind)), limited = typeof a.simpleLimit === 'number' || kinds.has('ownLimit');
  // FamilyAlerts.availableAlerts: only the kinds that fit what the person sees.
  const fits: Record<string, boolean> = { limit: limited, changes: limited, allocation: all || kinds.has('progress') || kinds.has('full'), activity: income || others, balance };
  const chosen = a.alertNames ?? (all ? Object.keys(ALERTS) : ['limit', 'changes', 'allocation']);
  return { preset, custom, balance, income, others, add, edits, invite, change: change && whole, shares: shares.sort(([x], [y]) => x.localeCompare(y)), ...(typeof a.simpleLimit === 'number' ? { simple: a.simpleLimit } : {}), cards: (a.cards ?? []).map(card).filter((c): c is string => !!c), alerts: whole ? [] : Object.keys(ALERTS).filter((n) => fits[n] && chosen.includes(n)) };
}
export const seesAll = (p: Person) => p.owner || (!p.limited && !p.access) || (!!p.access && p.access.preset === 'partner' && p.access.balance && p.access.income && p.access.others);

const KINDS = ['transactions', 'budgets', 'cards'], ACTIONS = ['create', 'editOwn', 'editAll', 'deleteOwn', 'deleteAll'];
/** GroupPermissions: a missing switch is off. */
function roleFrom(text: Value | undefined): { role: string; full: boolean; can: Person['can'] } {
  const on = read<Record<string, boolean>>(text) ?? {}, is = (k: string) => on[k] === true;
  const flags = [...KINDS.flatMap((k) => ACTIONS.map((a) => `${k}.${a}`)), 'members.invite', 'members.remove'], set = flags.filter(is);
  const normal = KINDS.slice(0, 2).flatMap((k) => ['create', 'editOwn', 'deleteOwn'].map((a) => `${k}.${a}`));
  const full = set.length === flags.length;
  return { full, role: !set.length ? tr('View only') : full ? tr('Full access') : set.join() === normal.join() ? tr('Member') : tr('Custom'), can: { add: is('transactions.create'), edits: is('transactions.editAll') ? 'all' : is('transactions.editOwn') ? 'own' : 'none', invite: is('members.invite') } };
}

export interface Family { people: Person[]; log: (row: Row) => Log | undefined; notes: Map<string, Notes> }
interface Notes { requests?: { id: string; amount: number; date: number; note?: string }[]; answers?: Record<string, string>; refused?: string[] }

export function familyFrom(tables: Tables, group: string, cat: (key: string) => string, card: (id: string) => string | undefined): Family {
  const owner = str(tables.groups?.get(group)?.owner_uid), people: Person[] = [], phones = new Map<string, string>(), notes = new Map<string, Notes>();
  for (const r of tables.group_members?.values() ?? []) {
    const id = str(r.uid);
    if (!id) continue;
    const gone = r.is_removed === true || r.is_removed === 1, given = str(r.name), named = !!given && given !== 'groups.member.former', name = named ? given : tr('Former member');
    const words = name.split(/\s+/).filter(Boolean), isOwner = id === owner, { role, full, can } = roleFrom(r.permissions), access = isOwner ? undefined : accessFrom(r.access, cat, card);
    for (const d of read<unknown[]>(r.device_ids) ?? []) if (typeof d === 'string') phones.set(d, id);
    notes.set(id, read<Notes>(r.family_notes) ?? {});
    // The same limits as GroupMemberPhotos: a small JPEG as base64, nothing else gets into the page.
    const photo = str(r.photo);
    const p: Person = { id, name, first: words[0], initials: (words[0][0] + (words.length > 1 ? words[words.length - 1][0] : '')).toUpperCase(), ...(/^\/9j\/[A-Za-z0-9+/=]+$/.test(photo) && photo.length <= 98304 ? { photo: `data:image/jpeg;base64,${photo}` } : {}), owner: isOwner, gone,
      role: isOwner ? tr('Owner') : gone ? (named ? tr('Former member') : tr('Account deleted')) : access ? (access.custom ? tr('Custom') : PRESET[access.preset][0]) : role, access, can: isOwner ? { add: true, edits: 'all', invite: true } : access ? { add: access.add, edits: access.edits, invite: access.invite } : can, decides: false, ...(str(r.cloud_id).startsWith('_') ? { icloud: true } : {}), ...(isOwner ? {} : { rights: readRights(r.access), ...(isLimited(r.access) ? { limited: true, stand: standOf(r) } : {}) }) };
    p.decides = !gone && (isOwner || (access || p.limited ? seesAll(p) : full));
    people.push(p);
  }
  people.sort((a, b) => Number(b.owner) - Number(a.owner) || Number(a.gone) - Number(b.gone) || a.name.localeCompare(b.name));
  return { people, notes, log: (row) => logOf(row, phones) };
}

/** Fields the phone keeps by itself: never a change by a person. */
const OWN = new Set(['created_by_uid', 'budget_month_date', 'unadjusted_date', 'statement_uuid', 'parent_transaction_uuid', 'settled_by_transaction_uuid', 'cancelled_by_transaction_uuid', 'statement_payment_uuid', 'series_period', 'repeat_rule', 'import_batch_uuid', 'created_at', 'parent_allocation_uuid', 'month_date']);
const ORDER = ['title', 'name', 'amount', 'allocated_amount', 'credit_limit', 'closing_day', 'due_day', 'date', 'category', 'category_key', 'type', 'credit_card_uuid', 'is_recurring', 'has_installments', 'total_installments'];
const WORD: Record<string, string> = { title: tr('the name'), name: tr('the name'), amount: tr('the amount'), amount_minor: tr('the amount'), allocated_amount: tr('the amount'), fx_amount: tr('the amount'), original_amount: tr('the amount'), credit_limit: tr('the limit'), closing_day: tr('the closing or due day'), due_day: tr('the closing or due day'), date: tr('the date'), category: tr('the category'), category_key: tr('the category'), type: tr('the type'), kind: tr('the type'), credit_card_uuid: tr('the card'), is_recurring: tr('the repeat'), has_installments: tr('the installments'), total_installments: tr('the installments') };
/** One edit gives all its fields one clock, and the clock names the phone. So this knows the last change of each field. */
function logOf(row: Row, phones: Map<string, string>): Log | undefined {
  const clocks = Object.entries(clocksOf(row)).filter(([f]) => !(f === 'is_recurring' && !row.is_recurring) && !(/installments$/.test(f) && !row.has_installments));
  if (!clocks.length) return undefined;
  const made = clocks.map(([, c]) => c).sort()[0], by = new Map<string, string[]>();
  for (const [f, c] of clocks) if (c > made && !OWN.has(f)) by.set(c, [...(by.get(c) ?? []), f]);
  const rank = (f: string) => (ORDER.includes(f) ? ORDER.indexOf(f) : ORDER.length);
  const time = Number(made.slice(0, 16));
  return {
    ...(str(row.created_by_uid) ? { by: str(row.created_by_uid) } : {}), ...(time ? { at: time } : {}),
    changes: [...by].sort(([a], [b]) => (a < b ? 1 : -1)).map(([c, fields]) => ({ by: phones.get(c.slice(-8)), at: Number(c.slice(0, 16)), text: [...new Set(fields.filter((f) => f !== '_deleted').sort((a, b) => rank(a) - rank(b)).map((f) => WORD[f] ?? tr('other details')))].join(', ') })),
  };
}

// MARK: Money between Personal and the group

export function linkFrom(v: Value | undefined): Link | undefined {
  const l = read<Link>(v);
  return l && str(l.id) && str(l.groupId) ? l : undefined;
}
/** Sent to someone who has not said yes or no. */
export const isWaiting = (l: Link, maker: string, notes: Family['notes']) => !!l.to && l.to !== maker && !notes.get(l.to)?.answers?.[l.id];
/** Who asks for money and has no answer yet. Only a no from someone who may decide counts. */
export function asksFrom(f: Family, links: Link[], day: (seconds: unknown) => string): Ask[] {
  const done = new Set([...links.flatMap((l) => l.request ?? []), ...f.people.filter((p) => p.decides).flatMap((p) => f.notes.get(p.id)?.refused ?? [])]);
  return f.people.filter((p) => !p.gone).flatMap((p) => (f.notes.get(p.id)?.requests ?? []).filter((r) => !done.has(r.id)).map((r) => ({ id: r.id, by: p.id, cents: r.amount, date: day(r.date), note: r.note }))).sort((a, b) => a.date.localeCompare(b.date));
}

// MARK: Limits

const spending = (data: Data, month: Month) => data.txs.filter((t) => t.cents < 0 && !t.transfer && t.wallet === data.wallets.find((w) => w.main)?.id && budgetMonth(t) === month);
const total = (rows: Tx[]) => rows.reduce((a, t) => a - t.cents, 0);
export interface Part { person?: Person; limit: number; used: number }
/** How an allocation is divided: one part for each person with a limit in it, and one for the rest. Empty: not divided. */
export function divided(data: Data, people: Person[], month: Month, cat: string): Part[] {
  const rows = spending(data, month).filter((t) => t.cat === cat);
  const parts: Part[] = people.filter((p) => !p.gone && !seesAll(p)).flatMap((person) => {
    const limit = (person.access?.shares ?? []).reduce((a, [c, s]) => (c === cat && s.kind === 'ownLimit' ? a + s.cents : a), 0);
    return limit > 0 ? [{ person, limit, used: total(rows.filter((t) => t.log?.by === person.id)) }] : [];
  }).sort((a, b) => b.limit - a.limit);
  if (!parts.length) return [];
  const sum = (k: 'limit' | 'used') => parts.reduce((a, p) => a + p[k], 0);
  const rest = { limit: (data.allocations[month]?.[cat] ?? 0) - sum('limit'), used: total(rows) - sum('used') };
  return rest.limit || rest.used ? [...parts, { limit: Math.max(0, rest.limit), used: rest.used }] : parts;
}
/** The limits of one person, with what they used in the month. The one without a category covers everything with no limit of its own. */
export function limitsOf(data: Data, person: Person, month: Month): { cat?: string; limit: number; used: number }[] {
  const mine = spending(data, month).filter((t) => t.log?.by === person.id), own = new Map<string, number>();
  for (const [cat, s] of person.access?.shares ?? []) if (s.kind === 'ownLimit') own.set(cat, (own.get(cat) ?? 0) + s.cents);
  const list = [...own].map(([cat, limit]) => ({ cat, limit, used: total(mine.filter((t) => t.cat === cat)) }));
  return person.access?.simple == null ? list : [{ limit: person.access.simple, used: total(mine.filter((t) => !own.has(t.cat))) }, ...list];
}

// MARK: Repeats in words

export const join = (w: string[]) => (w.length > 1 ? tr('{0} and {1}', w.slice(0, -1).join(', '), w[w.length - 1]) : w[0] ?? '');
/** "Every 2 months · day 15 and last workday · until Dec 31, 2027". `date` gives a repeat by weeks its weekday. */
export function repeatText(rule: string, date: string, days = true): string {
  const p = rule.split('|'), every = Number(p[2]?.slice(1));
  const plain = tr('Every month{0}', days ? tr(' · day {0}', Number(date.slice(8))) : '');
  if (!rule) return plain;
  // A rule from a newer phone: it repeats, but this page can not say how.
  if (p.length !== 7 || p[0] !== '1' || !/^[wm]\d+$/.test(p[2]) || every < 1) return tr('Repeats');
  const number = p[3].split(',').filter((d) => /^\d+$/.test(d)), out = [p[2][0] === 'w' ? (every === 1 ? tr('Every week') : tr('Every {0} weeks', every)) : every === 1 ? tr('Every month') : tr('Every {0} months', every)];
  if (p[2][0] === 'w') out.push(weekday(date));
  else if (days) out.push(join([...(number.length ? [number.length > 1 ? tr('days {0}', join(number)) : tr('day {0}', number[0])] : []), ...(p[3].split(',').includes('W') ? [tr('last workday')] : [])]));
  if (/^\d{8}$/.test(p[5])) out.push(tr('until {0}', dateLabel(`${p[5].slice(0, 4)}-${p[5].slice(4, 6)}-${p[5].slice(6)}`)));
  return out.filter(Boolean).join(' · ');
}
