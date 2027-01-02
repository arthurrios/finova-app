// What each person in a family group may see and do, and what a limited person gets. Pure rules, the same as the phones
// (FamilyAccess.swift and .kt, FamilyParts). Amounts are in cents, categories are keys, never names.
import type { Row, Value } from './drive';
import type { Month } from './model';

export type Base = 'partner' | 'independent' | 'teen' | 'child' | 'helper';
export const BASES: Base[] = ['partner', 'independent', 'teen', 'child', 'helper'];
export type Choice = { kind: 'hidden' | 'progress' | 'addOnly' | 'full' } | { kind: 'ownLimit'; cents: number };
export type Edits = 'none' | 'own' | 'all';
export interface Rights {
  preset: Base; balance: boolean; income: boolean; others: boolean; add: boolean; edits: Edits; invite: boolean; change: boolean;
  /** By category key. A missing one has the default of the preset. */ shares: Record<string, Choice>;
  /** One limit for everything. */ simple?: number; /** Missing: the usual ones. */ alerts?: string[]; cards?: string[]; asked?: number;
}
const str = (v: unknown) => (typeof v === 'string' ? v : '');
/** Sorted keys, as both phones write it, so the same choice is the same text. */
export const sorted = (x: unknown): string => JSON.stringify(x, (_, v) => (v && typeof v === 'object' && !Array.isArray(v) ? Object.fromEntries(Object.entries(v as object).sort(([a], [b]) => (a < b ? -1 : 1))) : v));

export const rightsOf = (preset: Base): Rights => { const all = preset === 'partner'; return { preset, balance: all, income: all, others: all, add: true, edits: all ? 'all' : 'own', invite: all, change: false, shares: {} }; };
/** Undefined for no text, and for one that this page can not read in full. */
export function readRights(text: Value | undefined): Rights | undefined {
  try {
    const m = JSON.parse(str(text)) as Record<string, unknown>, base = BASES.find((b) => b === m.preset), yes = (k: string) => { if (typeof m[k] !== 'boolean') throw 0; return m[k] as boolean; };
    const edits = (['none', 'own', 'all'] as const).find((e) => e === m.edits), list = (v: unknown) => (Array.isArray(v) && v.every((x) => typeof x === 'string') ? v as string[] : undefined);
    if (!base || !edits || !m.shares || typeof m.shares !== 'object') return undefined;
    const shares = Object.fromEntries(Object.entries(m.shares as Record<string, Record<string, { _0?: unknown }>>).map(([key, held]): [string, Choice] => {
      const kind = Object.keys(held)[0];
      if (kind === 'ownLimit') { if (typeof held.ownLimit._0 !== 'number') throw 0; return [key, { kind, cents: held.ownLimit._0 }]; }
      if (kind !== 'hidden' && kind !== 'progress' && kind !== 'addOnly' && kind !== 'full') throw 0;
      return [key, { kind }];
    }));
    return { preset: m.hasOwnMoney === true ? 'independent' : base, balance: yes('seesBalance'), income: yes('seesIncome'), others: yes('seesOthersExpenses'), add: yes('canAdd'), edits, invite: yes('canInvite'), change: yes('canChangeAccess'), shares,
      ...(typeof m.simpleLimit === 'number' ? { simple: m.simpleLimit } : {}), ...(list(m.alertNames) ? { alerts: list(m.alertNames) } : {}), ...(list(m.cards) ? { cards: list(m.cards) } : {}), ...(typeof m.askedToSee === 'number' ? { asked: m.askedToSee } : {}) };
  } catch { return undefined; }
}
/** An Independent is written as a Teen with own money: an app that does not know the word must still see a limited person. */
export const rightsText = (r: Rights) => sorted({
  preset: r.preset === 'independent' ? 'teen' : r.preset, ...(r.preset === 'independent' ? { hasOwnMoney: true } : {}), seesBalance: r.balance, seesIncome: r.income, seesOthersExpenses: r.others, canAdd: r.add, edits: r.edits, canInvite: r.invite, canChangeAccess: r.change,
  shares: Object.fromEntries(Object.entries(r.shares).map(([k, c]) => [k, { [c.kind]: c.kind === 'ownLimit' ? { _0: c.cents } : {} }])),
  ...(r.simple != null ? { simpleLimit: r.simple } : {}), ...(r.alerts ? { alertNames: r.alerts } : {}), ...(r.cards?.length ? { cards: [...r.cards].sort() } : {}), ...(r.asked != null ? { askedToSee: r.asked } : {}),
});
export const seesEverything = (r: Rights) => r.preset === 'partner' && r.balance && r.income && r.others;
/** True when the text says this person does not see the whole group. A text this page can not read counts as limited. */
export const isLimited = (text: Value | undefined) => { const r = readRights(text); return !!str(text) && !(r && seesEverything(r)); };
export const shareOf = (r: Rights, key: string): Choice => (seesEverything(r) ? { kind: 'full' } : r.shares[key] ?? { kind: r.preset === 'partner' ? 'full' : 'hidden' });
export function withShare(r: Rights, key: string, c: Choice): Rights {
  const { [key]: _old, ...shares } = r.shares;
  return { ...r, shares: c.kind === (r.preset === 'partner' ? 'full' : 'hidden') ? shares : { ...shares, [key]: c.kind === 'ownLimit' ? { kind: c.kind, cents: Math.max(0, c.cents) } : c } };
}
/** The choices for one allocation that a preset has. */
export const choicesOf = (preset: Base): Choice['kind'][] => (preset === 'helper' ? ['addOnly', 'hidden'] : preset === 'partner' ? ['full', 'ownLimit', 'progress', 'hidden'] : ['ownLimit', 'progress', 'hidden']);
/** Another preset keeps what still has a meaning: limits between two kinds of limits, cards, and when the owner asked. */
export function changePreset(old: Rights | undefined, preset: Base): Rights {
  const r = rightsOf(preset), kinds = choicesOf(preset);
  if (!old || preset === 'partner') return old?.asked != null ? { ...r, asked: old.asked } : r;
  const shares = preset === 'child' ? {} : Object.fromEntries(Object.entries(old.shares).filter(([, c]) => c.kind !== 'hidden' && kinds.includes(c.kind)));
  return { ...r, shares, ...(preset === 'child' && old.simple != null ? { simple: old.simple } : {}), ...(old.cards ? { cards: old.cards } : {}), ...(old.asked != null ? { asked: old.asked } : {}) };
}
/** Today's switches that say the same. Every phone checks a change with these. */
export function switchesOf(r: Rights, publishes: boolean): string {
  const all = seesEverything(r), out: Record<string, boolean> = { 'members.invite': r.invite && all, 'members.remove': false, publishesPersonalLedger: publishes };
  for (const kind of ['transactions', 'budgets', 'cards']) {
    const on = all || kind === 'transactions';
    // A purchase can be the first of its month on a card, and that statement is made with it.
    out[`${kind}.create`] = (on && r.add) || (kind === 'cards' && !all && r.add && !!r.cards?.length);
    for (const a of ['edit', 'delete']) { out[`${kind}.${a}Own`] = on && r.edits !== 'none'; out[`${kind}.${a}All`] = on && r.edits === 'all'; }
  }
  return sorted(out);
}
/** The alerts that can mean something with these choices (FamilyAlerts.availableAlerts). */
export function alertsOf(r: Rights): { fits: string[]; on: string[] } {
  const all = r.preset === 'partner', kinds = new Set(Object.values(r.shares).map((c) => c.kind)), limited = r.simple != null || kinds.has('ownLimit');
  const ok: Record<string, boolean> = { limit: limited, changes: limited, allocation: all || kinds.has('progress') || kinds.has('full'), activity: r.income || r.others, balance: r.balance };
  const fits = Object.keys(ok).filter((k) => ok[k]), chosen = r.alerts ?? (all ? Object.keys(ok) : ['limit', 'changes', 'allocation']);
  return { fits, on: fits.filter((k) => chosen.includes(k)) };
}

// MARK: What one person gets of a month

export interface Entry { id: string; title: string; /** "" has no allocation. */ key: string; amount: number; income: boolean; by: string; date: string; /** Person to shown or hidden. A missing person follows the allocation. */ shown?: Record<string, boolean> }
export interface Ledger { allocations: { key: string; amount: number }[]; entries: Entry[]; /** The balance at the end of each day. */ days: number[]; /** Today, or the end of another month. */ balance: number }
export interface Limit { /** Missing: the one limit for everything. */ key?: string; name: string; limit: number; used: number }
export interface View { isSettingUp: boolean; limits: Limit[]; whole: Limit[]; progress: { key: string; name: string; percent: number }[]; addOnly: { key: string; name: string }[]; balance?: number; forecast?: number; dayBalances: number[] }
const EMPTY: View = { isSettingUp: false, limits: [], whole: [], progress: [], addOnly: [], dayBalances: [] };
const spent = (rows: Entry[]) => rows.reduce((a, e) => a + e.amount, 0);

/** Own rows always. Then the row's own setting, then its allocation's. */
export function sees(e: Entry, person: string, r: Rights): boolean {
  if (seesEverything(r) || e.by === person) return true;
  const set = e.shown?.[person];
  if (set != null) return set;
  if (e.income) return r.income;
  if (!r.others) return false;
  if (!e.key) return r.preset === 'partner';
  // Progress only means no amounts, so its expenses stay hidden too.
  return ['ownLimit', 'addOnly', 'full'].includes(shareOf(r, e.key).kind);
}
/** Steps of 10. 100 only when it is really full, 0 only when nothing was used. */
export const roundedPercent = (used: number, amount: number) => (used <= 0 ? 0 : amount <= 0 || used >= amount ? 100 : Math.min(90, Math.max(10, Math.floor((used / amount) * 10 + 0.5) * 10)));
/** What the owner's side works out for a person. Without names, and with nothing used in their own limits: they add that up themselves. */
function viewFor(r: Rights, l: Ledger): View {
  const v: View = { ...EMPTY, limits: [], whole: [], progress: [], addOnly: [] };
  if (r.simple != null) v.limits.push({ name: '', limit: r.simple, used: 0 });
  for (const { key, amount } of l.allocations) {
    const c = shareOf(r, key), used = spent(l.entries.filter((e) => e.key === key && !e.income));
    if (c.kind === 'ownLimit') v.limits.push({ key, name: '', limit: c.cents, used: 0 });
    else if (c.kind === 'progress') v.progress.push({ key, name: '', percent: roundedPercent(used, amount) });
    else if (c.kind === 'full') v.whole.push({ key, name: '', limit: amount, used });
    else if (c.kind === 'addOnly') v.addOnly.push({ key, name: '' });
  }
  if (r.balance) Object.assign(v, { balance: l.balance, forecast: l.days.at(-1) ?? 0, dayBalances: l.days });
  return v;
}
/** `groups.part_view`. A month with nothing to say is not sent. */
export function viewText(r: Rights, months: Record<Month, Ledger>, refused: string[] = []): string {
  const out = Object.fromEntries(Object.entries(months).map(([m, l]) => [m, viewFor(r, l)] as const).filter(([, v]) => v.limits.length || v.whole.length || v.progress.length || v.addOnly.length || v.balance != null).map(([m, v]) => [m, { ...v, entries: [] }]));
  return sorted({ months: out, ...(refused.length ? { refused: [...refused].sort() } : {}) });
}
export function readView(text: Value | undefined): { months: Record<Month, View>; refused: string[] } | undefined {
  try {
    const m = JSON.parse(str(text)) as { months: Record<Month, Partial<View>>; refused?: string[] };
    return { months: Object.fromEntries(Object.entries(m.months).map(([k, v]) => [k, { ...EMPTY, ...v }])), refused: m.refused ?? [] };
  } catch { return undefined; }
}

/** The person's own month: what the owner worked out, and the rows they hold. The limits come from their settings. */
export function monthOfPerson(r: Rights, view: View | undefined, entries: Entry[], person: string, name: (key: string) => string): View {
  const held = view ?? EMPTY, own = entries.filter((e) => e.by === person && !e.income), limits: Limit[] = [];
  if (r.simple != null) limits.push({ name: '', limit: r.simple, used: spent(own.filter((e) => !e.key || shareOf(r, e.key).kind !== 'ownLimit')) });
  for (const { key } of held.limits) { const c = key == null ? undefined : shareOf(r, key); if (key != null && c?.kind === 'ownLimit') limits.push({ key, name: name(key), limit: c.cents, used: spent(own.filter((e) => e.key === key)) }); }
  const named = <T extends { key?: string }>(x: T) => ({ ...x, name: x.key == null ? '' : name(x.key) });
  return { ...held, limits, whole: held.whole.map(named), progress: held.progress.map(named), addOnly: held.addOnly.map(named), ...(r.balance ? {} : { balance: undefined, forecast: undefined, dayBalances: [] }) };
}
export interface CardFace { kind: 'balance' | 'ownLimit' | 'groupLimit' | 'spent'; /** The big number. */ headline: number; used: number; limit?: number }
/** The big number of the month card. A balance only for someone who may see it. */
export function faceOf(r: Rights, v: View, entries: Entry[], person: string): CardFace {
  const sum = (l: Limit[], k: 'limit' | 'used') => l.reduce((a, x) => a + x[k], 0), own = v.whole.length ? [...v.whole, ...v.limits] : v.limits;
  const used = own.length ? sum(own, 'used') : spent(entries.filter((e) => e.by === person && !e.income)), limit = own.length ? sum(own, 'limit') : undefined;
  if (r.balance) return { kind: 'balance', headline: v.balance ?? 0, used, limit };
  return limit == null ? { kind: 'spent', headline: used, used } : { kind: v.whole.length ? 'groupLimit' : 'ownLimit', headline: limit - used, used, limit };
}
/** Before an expense is saved: what is left after it, below zero when it goes over. Undefined: no limit to compare with. */
export function leftAfter(amount: number, key: string, v: View, was = 0): number | undefined {
  const l = v.limits.find((x) => x.key != null && x.key === key) ?? v.limits.find((x) => x.key == null);
  return l && l.limit - l.used + was - amount;
}

/** `group_members.place`: where the owner says this person must read the group. */
export function readPlace(row: Row | undefined): { zone: string; url: string } | undefined {
  try { const p = JSON.parse(str(row?.place)) as { zone: string; url: string }; return typeof p.zone === 'string' && typeof p.url === 'string' ? p : undefined; } catch { return undefined; }
}
