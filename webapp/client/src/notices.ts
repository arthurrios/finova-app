// What there is to tell a person, with the same rules as NotificationPlanner.kt and MonthlyNotificationManager.swift.
// A website can't keep a list of what it sent while it was closed, so the last days are worked out from the data as it
// is now: a bill that was paid, or an expense that was deleted, is not in the list any more.
import { tr } from './i18n';
import { dateLabel, ledger, monthOf, statements, type Data, type Tx } from './model';

export type NoticeKind = 'in' | 'out' | 'parts' | 'repeats' | 'closed' | 'due' | 'check' | 'negative' | 'people';
export interface Notice {
  /** The same thing has the same id every time. */
  id: string; day: string; kind: NoticeKind; title: string; text: string;
  /** What it opens. */
  tx?: string; statement?: string; /** Who did it. */ by?: string; at?: number;
  /** One transaction that neither repeats nor is a part: someone who just typed it knows about it. */
  once?: boolean;
}
export interface Wanted { /** Each transaction on its day. */ transactions: boolean; /** The day before the balance goes below zero. */ negative: boolean; cards: boolean; /** What the others in the group did. */ people: boolean }
export const WANTED: Wanted = { transactions: true, negative: true, cards: true, people: true };
export interface Ask {
  data: Data; today: string; want: Wanted; /** The synced switch for this space: no transaction reminders on any device. */ off: boolean;
  /** In a family group, its cards and its balance tell nothing, as on the phones. */ group: boolean; me?: string;
  money: (cents: number) => string; /** How a sentence starts with a person. */ who: (id?: string) => string;
  /** How many days to look back, today included. */ days?: number;
}

const DAY = 86_400_000, iso = (t: number) => new Date(t).toISOString().slice(0, 10), shift = (d: string, n: number) => iso(Date.parse(d) + n * DAY);
const local = (t: number) => { const d = new Date(t); return iso(Date.UTC(d.getFullYear(), d.getMonth(), d.getDate())); };

/** Newest first. */
export function noticesOf({ data, today, want, off, group, me, money, who, days = 7 }: Ask): Notice[] {
  const out: Notice[] = [], main = data.wallets.find((w) => w.main) ?? data.wallets[0], from = shift(today, 1 - days), inside = (d: string) => d >= from && d <= today;
  // The rows of the main wallet and of every card, without the ones that only hold others together.
  const rows = data.txs.filter((t) => !t.statement && !t.unlisted && !t.early && (t.card || t.wallet === main?.id)), cash = (t: Tx) => money(Math.abs(t.cents));
  if (!off) {
    if (want.transactions) for (const t of rows) if (inside(t.date)) out.push({ id: `tx:${t.id}:${t.date}`, day: t.date, kind: t.cents > 0 ? 'in' : 'out', title: t.cents > 0 ? tr('Upcoming credit') : tr('Upcoming debit'), text: tr('{0} of {1}', t.title, cash(t)), tx: t.id, ...(t.repeats || t.installment ? {} : { once: true }) });
    // Once a month for the parts and once for the repeats, on the day of the first one.
    for (const month of new Set([monthOf(from), monthOf(today)])) for (const kind of ['parts', 'repeats'] as const) {
      const l = rows.filter((t) => monthOf(t.date) === month && (kind === 'parts' ? t.installment : t.repeats && !t.installment)), first = l.reduce<Tx | undefined>((a, t) => (!a || t.date < a.date ? t : a), undefined);
      if (!first || !inside(first.date)) continue;
      const total = money(l.reduce((n, t) => n + Math.abs(t.cents), 0));
      out.push({ id: `${kind}:${month}`, day: first.date, kind, title: kind === 'parts' ? tr('Installment Payment Due') : tr('Recurring Transaction Due'), tx: first.id,
        text: kind === 'parts' ? (l.length === 1 ? tr('You have 1 installment due this month totaling {0}', total) : tr('You have {0} installments due this month totaling {1}', l.length, total)) : l.length === 1 ? tr('You have 1 recurring transaction due this month totaling {0}', total) : tr('You have {0} recurring transactions due this month totaling {1}', l.length, total) });
    }
  }
  if (!group && want.cards) for (const s of statements(data, today)) {
    if (s.charged <= 0 || s.card.gone || s.status === 'Paid' || s.status === 'Scheduled') continue;
    const add = (kind: 'closed' | 'due' | 'check', day: string, title: string, text: string) => inside(day) && out.push({ id: `${kind}:${s.id}`, day, kind, title, text, statement: s.id }), sum = money(s.charged);
    add('closed', shift(s.closing, 1), tr('Statement Closed'), tr('Your {0} statement closed at {1}. Due date is coming up.', s.card.name, sum));
    // The question of the next day takes the place of the reminder.
    if (s.due < today) add('check', shift(s.due, 1), tr('Did you pay your statement?'), tr('Your {0} statement of {1} was due on {2}. Mark it as paid to keep your balance right.', s.card.name, sum, dateLabel(s.due)));
    else add('due', s.due, tr('Payment Due Today'), tr('Your {0} statement of {1} is due today. Don’t forget to pay!', s.card.name, sum));
  }
  if (!group && want.negative && main) {
    const l = ledger(data, main.id, today), at = (day: string) => { let n = main.opening; for (const t of l) { if (t.date > day) break; n = t.after; } return n; }, next = shift(today, 1);
    if (at(next) < 0 && at(today) >= 0) out.push({ id: `negative:${next}`, day: today, kind: 'negative', title: tr('Your balance goes below zero tomorrow'), text: tr('With what is planned, your balance is {0} on {1}. Check your transactions and adjust your budget.', money(at(next)), dateLabel(next)) });
  }
  if (group && want.people) out.push(...deeds(rows, inside, me, cash, who));
  const rank: NoticeKind[] = ['negative', 'due', 'check', 'closed', 'people', 'parts', 'repeats', 'out', 'in'];
  return out.sort((a, b) => b.day.localeCompare(a.day) || rank.indexOf(a.kind) - rank.indexOf(b.kind) || (b.at ?? 0) - (a.at ?? 0));
}

/** What each other person added and changed in a day, as one line. A repeat is one thing, not one for each month. */
function deeds(rows: Tx[], inside: (d: string) => boolean, me: string | undefined, cash: (t: Tx) => string, who: (id?: string) => string): Notice[] {
  const by = new Map<string, { id: string; day: string; at: number; added: Map<string, Tx>; changed: Map<string, Tx> }>();
  const put = (id: string | undefined, at: number | undefined, t: Tx, how: 'added' | 'changed') => {
    if (!id || id === me || !at || !inside(local(at))) return;
    const day = local(at), key = `${id}:${day}`, d = by.get(key) ?? { id, day, at: 0, added: new Map(), changed: new Map() };
    d.at = Math.max(d.at, at); const thing = t.series ?? t.id;
    if (how === 'added' || !d.added.has(thing)) d[how].set(thing, d[how].get(thing) ?? t);
    d.changed = how === 'added' ? new Map([...d.changed].filter(([k]) => k !== thing)) : d.changed;
    by.set(key, d);
  };
  for (const t of rows) { put(t.log?.by, t.log?.at, t, 'added'); for (const c of t.log?.changes ?? []) put(c.by, c.at, t, 'changed'); }
  return [...by].map(([key, d]) => {
    const a = [...d.added.values()], c = [...d.changed.values()], all = [...a, ...c], one = all.length === 1 ? all[0] : undefined, name = who(d.id);
    // A new number means there is something new to read.
    return { id: `people:${key}:${d.at}`, day: d.day, kind: 'people', by: d.id, at: d.at, tx: one?.id,
      title: one ? (one.link && a.length ? tr('{0} moved money', name) : a.length ? tr('{0} added {1}', name, one.title) : tr('{0} changed a transaction', name)) : !c.length ? tr('{0} added {1} transactions', name, a.length) : !a.length ? tr('{0} changed {1} transactions', name, c.length) : tr('{0} added {1} and changed {2} transactions', name, a.length, c.length),
      text: [...all.slice(0, 3).map((t) => `${t.title}, ${cash(t)}`), ...(all.length > 3 ? [tr('and {0} more', all.length - 3)] : [])].join(' · ') } satisfies Notice;
  });
}

/** What the browser shows by itself: after 8 in the morning as on the phones, only for today, and each thing once. */
export const ring = (list: Notice[], today: string, hour: number, seen: ReadonlySet<string>, told: ReadonlySet<string>) => (hour < 8 ? [] : list.filter((n) => n.day === today && !seen.has(n.id) && !told.has(n.id)));
