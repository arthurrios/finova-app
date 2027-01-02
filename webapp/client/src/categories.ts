// The person's categories and tags: names, what may be chosen, and the rules of CategoryCatalog and AllocationTag on the phones.
import type { Category, Data, Month, Tag } from './model';

export const MAX_NAME = 24, MAX_OWN = 100;
/** AllocationTagPalette: the bright tone of each color, by its number. */
export const PALETTE = ['#38BDF8', '#FB923C', '#2DD4BF', '#FB7185', '#A3E635', '#818CF8', '#4ADE80', '#C084FC'];
/** Nituva writes these itself: nobody chooses them. */
export const byItself = (c: Category) => c.key === 'creditCard' || c.key === 'transfer';
export const staysShown = (c: Category) => byItself(c) || c.key === 'miscellaneous';
export const isOwn = (c: Category) => c.base == null;
/** "Café" and "cafe" are one name. */
export const fold = (s: string) => s.trim().normalize('NFD').replace(/\p{Mn}+/gu, '').toLowerCase();

export type Wrong = 'empty' | 'twice' | 'hidden' | 'many';
/** What is wrong with a name. A name of the app can be left empty: it gets its first name back. */
export function wrongName(list: Category[], name: string, old?: Category): { why: Wrong; other?: Category } | undefined {
  if (!name.trim()) return old && !isOwn(old) ? undefined : { why: 'empty' };
  const other = list.find((c) => c.key !== old?.key && fold(c.name) === fold(name));
  if (other) return { why: other.hidden ? 'hidden' : 'twice', other };
  return !old && list.filter(isOwn).length >= MAX_OWN ? { why: 'many' } : undefined;
}
/** The list after one category goes up or down one place among those on the screen. */
export function moved(list: Category[], shown: Category[], key: string, by: -1 | 1): Category[] {
  const at = shown.findIndex((c) => c.key === key), other = shown[at + by];
  if (at < 0 || !other) return list;
  const next = [...list], a = next.findIndex((c) => c.key === key), b = next.findIndex((c) => c.key === other.key);
  [next[a], next[b]] = [next[b], next[a]];
  return next.map((c, order) => ({ ...c, order }));
}
/** Made-up data only: real rows hold the key, so a new name needs no change in them. */
export function renamed(d: Data, from: string, to: string): Data {
  if (from === to) return d;
  const keys = <T,>(o: Record<string, T>) => Object.fromEntries(Object.entries(o).map(([k, v]) => [k === from ? to : k, v])), months = <T,>(o: Record<Month, Record<string, T>>) => Object.fromEntries(Object.entries(o).map(([m, v]) => [m, keys(v)]));
  return { ...d, txs: d.txs.map((t) => (t.cat === from ? { ...t, cat: to } : t)), allocations: months(d.allocations), ...(d.about ? { about: months(d.about) } : {}), ...(d.purses ? { purses: d.purses.map((p) => ({ ...p, plans: p.plans.map((x) => (x.cat === from ? { ...x, cat: to } : x)) })) } : {}), tags: d.tags.map((t) => ({ ...t, cats: t.cats.map((c) => (c === from ? to : c)) })) };
}
export const isUsed = (d: Data, cat: string) => [...d.txs, ...(d.early ?? []), ...(d.closed ?? [])].some((t) => t.cat === cat) || Object.values(d.allocations).some((m) => cat in m) || !!d.purses?.some((p) => p.plans.some((x) => x.cat === cat));

/** Tags as the phones keep them (AllocationTagBook), so they can take them from here. */
export function readTags(text: unknown, nameOf: (key: string) => string | undefined): Tag[] {
  try {
    const book = JSON.parse(String(text)) as { tags?: { id?: unknown; name?: unknown; colorIndex?: unknown; sortOrder?: unknown; iconCategory?: unknown }[]; categoryTagIds?: Record<string, unknown> }, seen = new Set<string>();
    return (Array.isArray(book.tags) ? book.tags : []).filter((t) => typeof t.id === 'string' && t.id && typeof t.name === 'string' && t.name.trim() && !seen.has(t.id) && seen.add(t.id))
      .sort((a, b) => Number(a.sortOrder ?? 0) - Number(b.sortOrder ?? 0))
      .map((t) => { const tint = Math.abs(Math.trunc(Number(t.colorIndex) || 0)) % PALETTE.length; return { id: t.id as string, name: (t.name as string).trim(), tint, color: PALETTE[tint], ...(typeof t.iconCategory === 'string' ? { icon: t.iconCategory } : {}), cats: Object.entries(book.categoryTagIds ?? {}).filter(([, id]) => id === t.id).flatMap(([k]) => nameOf(k) ?? []) }; });
  } catch { return []; }
}
export const tagText = (tags: Tag[], keyOf: (name: string) => string | undefined) => JSON.stringify({
  schemaVersion: 1, tags: tags.map((t, sortOrder) => ({ id: t.id, name: t.name, colorIndex: Math.max(0, t.tint ?? PALETTE.indexOf(t.color)), ...(t.icon ? { iconCategory: t.icon } : {}), sortOrder })),
  categoryTagIds: Object.fromEntries(tags.flatMap((t) => t.cats.flatMap((c) => { const k = keyOf(c); return k ? [[k, t.id]] : []; }))), updatedAt: Math.floor(Date.now() / 1000),
});
/** A color that no other tag has yet, in the order of the phones. */
export const nextTint = (tags: Tag[]) => { const turn = [5, 2, 3, 4, 0, 1, 6, 7], used = new Set(tags.map((t) => t.tint ?? PALETTE.indexOf(t.color))); return turn.find((t) => !used.has(t)) ?? turn[tags.length % turn.length]; };
/** One tag for each category: a category that goes into one leaves the other. */
export const putTag = (tags: Tag[], tag: Tag): Tag[] => { const rest = tags.map((t) => (t.id === tag.id ? tag : { ...t, cats: t.cats.filter((c) => !tag.cats.includes(c)) })); return tags.some((t) => t.id === tag.id) ? rest : [...rest, tag]; };
