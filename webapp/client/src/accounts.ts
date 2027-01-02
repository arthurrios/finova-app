// Each card belongs to one account: its purchases and its statements are of that wallet. rules.md of all-wallets, section 4.
import { tr } from './i18n';
import type { Card, Data, Month } from './model';
import { addMonths, datesOf, monthOf, statementDates, statements } from './model';

/** Counts nowhere: the wallet was deleted, and what it had went with it. */
export const NOWHERE = 'none';
interface Since { from: string; to: string }
const parse = (text?: string): Since[] => (text ?? '').split(',').flatMap((x) => { const [, from, to] = /^(\d{6})=(.+)$/.exec(x.trim()) ?? []; return from ? [{ from, to }] : []; }).sort((a, b) => a.from.localeCompare(b.from));
/** A change to what it already was says nothing. */
const write = (list: Since[]) => list.filter((x, i) => x.to !== (i ? list[i - 1].to : 'main')).map((x) => `${x.from}=${x.to}`).join() || null;
const key = (m: Month) => m.replace('-', '');

/** Whose a statement is, by the month it closes in. Without a month: whose the card is from now on. A wallet that can't be used is the main one. */
export function ownerOf(data: Pick<Data, 'wallets' | 'archived'>, accounts: string | undefined, closing?: Month): string {
  const main = data.wallets.find((w) => w.main)!, to = parse(accounts).filter((x) => !closing || x.from <= key(closing)).at(-1)?.to;
  if (to === NOWHERE || (to && data.archived?.includes(to))) return to;
  return data.wallets.find((w) => w.id === to && w.currency === main.currency)?.id ?? main.id;
}
/** Its name, to show next to a card. */
export const cardWallet = (data: Data, card: Card, closing?: Month) => data.wallets.find((w) => w.id === ownerOf(data, card.accounts, closing))?.name ?? tr('A wallet you no longer have');
/** Wallets that can have a card: card amounts are in the main currency. */
export const canHaveCards = (data: Data) => { const main = data.wallets.find((w) => w.main)!; return data.wallets.filter((w) => w.main || w.currency === main.currency); };

/** The wallet that a new transaction starts with: the one that is open, or with several open, the last one used if it is among them. */
export function startWallet(data: Pick<Data, 'wallets'>, at: { /** One wallet is open. */ open?: string; /** With several open: those the view does not have. */ outside?: ReadonlySet<string>; last: string | null }): string {
  const has = (id?: string | null) => data.wallets.find((w) => w.id === id), main = data.wallets.find((w) => w.main)!;
  if (at.open) return (has(at.open) ?? main).id;
  const inside = data.wallets.filter((w) => !at.outside?.has(w.id)), last = has(at.last);
  if (last && (!at.outside || inside.includes(last))) return last.id;
  return (at.outside ? inside.find((w) => w.main) ?? inside[0] ?? main : main).id;
}

/** From the statement that closes in `first`, the card is of `to` ("main" or a wallet). */
export const moveTo = (accounts: string | undefined, to: string, first: Month) => write([...parse(accounts).filter((x) => x.from < key(first)), { from: key(first), to }]);
/** A wallet is deleted: its past counts nowhere, and from the first open statement the card is the main one's. */
export function without(accounts: string | undefined, wallet: string, first: Month) {
  const list = parse(accounts);
  if (!list.some((x) => x.to === wallet)) return accounts ?? null;
  const past = list.filter((x) => x.from < key(first)).map((x) => (x.to === wallet ? { ...x, to: NOWHERE } : x)), next = list.filter((x) => x.from >= key(first)).map((x) => (x.to === wallet ? { ...x, to: 'main' } : x));
  return write([...past, ...(past.at(-1)?.to === NOWHERE && next[0]?.from !== key(first) ? [{ from: key(first), to: 'main' }] : []), ...next]);
}
/** The statement after the last one that is due, paid, or has a payment on it: what moves when the card moves. */
export function firstOpen(data: Data, card: Card, today: string): { closing: Month; due: string } {
  const shut = statements(data, today).filter((s) => s.card.id === card.id && (s.due <= today || !!s.paidOn || s.status === 'Paid' || s.txs.some((t) => t.unlisted === 'received'))).map((s) => monthOf(s.closing)).sort().at(-1);
  let m = addMonths(monthOf(today), -2);
  while (datesOf(card, m).due <= today) m = addMonths(m, 1);
  if (shut && shut >= m) m = addMonths(shut, 1);
  return { closing: m, due: statements(data, today).find((s) => s.card.id === card.id && monthOf(s.closing) === m)?.due ?? datesOf(card, m).due };
}
/** Puts each card purchase in the wallet of its statement. For made-up data; real.ts does it while reading. */
export function withOwners(data: Data): Data {
  if (!data.txs.some((t) => t.card)) return data;
  return { ...data, txs: data.txs.map((t) => { const card = t.card && data.cards.find((c) => c.id === t.card); return card ? { ...t, wallet: ownerOf(data, card.accounts, monthOf(statementDates(card, t.date).closing)) } : t; }) };
}
