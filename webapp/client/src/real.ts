// Turns the synced tables of the phone apps into what the web screens read. Only reading: each rule
// says which Swift file it follows, so the web and the phone show the same numbers.
import { tr } from './i18n';
import { readView } from './views';
import { ownerOf } from './accounts';
import { ruleOf, weekendOf, type Pattern } from './repeat';
import { goneOf, type Row, type Tables } from './drive';
import { asksFrom, familyFrom, isWaiting, linkFrom, repeatText, type Ask, type Person } from './family';
import { readTags } from './categories';
import { type Category, dayOf, iso, ledger, monthOf, type Card, type Data, type Month, type Purse, type Tx, type Wallet } from './model';

export interface Real { data: Data; currency: string; /** False: no device saved it, so it is a guess. */ currencyKnown: boolean; categories: Category[]; counts: { transactions: number; cards: number; wallets: number }; /** A family group: its people, the owner first. */ people: Person[]; /** Who asks for money and waits for an answer. */ asks: Ask[]; /** What the group is called now. */ groupName?: string }

/** DeterministicIdentity.v5("setting|<name>"): the same on every phone. */
const patternFrom = (rule: string, date: string): Pattern => { const r = ruleOf(rule); return r ? { unit: r.unit, every: r.every, days: r.days, ...(r.until ? { until: r.until } : {}) } : { unit: 'm', every: 1, days: [dayOf(date)] }; };
export const SETTING = { offset: 'A76CE7C1-3FA0-5D73-8DB1-3A4977E6AE47', start: 'B80361BD-EBAD-58E7-A62C-1CA281B8D0E7', currency: 'CF8F3BE8-433F-59AD-8EB4-16EA1CFD7ADC', mainName: '1BAB99CE-90BD-599A-A6CE-E496BD3E5ADF', walletsOut: '38579733-0FA1-5D5D-A1B4-E8DCB6676482', walletSplit: '98CB51AB-4861-51C0-97C1-8E9E8E4CD191', tags: '7370CDDF-F519-5ED1-AE05-A4CA980C03B3' };
const BRAND: Record<string, string> = { visa: 'Visa', mastercard: 'Mastercard', amex: 'Amex', elo: 'Elo', hipercard: 'Hipercard', other: '' };
const MAIN = 'main';

const num = (v: unknown) => (typeof v === 'number' ? v : typeof v === 'boolean' ? Number(v) : 0);
const str = (v: unknown) => (typeof v === 'string' ? v : '');
const yes = (v: unknown) => v === true || v === 1;
/** The day on this computer's calendar, as the phone shows it on its own. */
const day = (v: unknown) => { const d = new Date(num(v) * 1000); return iso(d.getFullYear(), d.getMonth() + 1, d.getDate()); };
/** A month is either yyyymm or the second the month starts in some time zone (DeterministicIdentity.monthKey). */
export const monthFrom = (v: unknown): Month => {
  const n = num(v);
  if (n > 190000 && n < 1000000) return `${Math.floor(n / 100)}-${String(n % 100).padStart(2, '0')}`;
  return new Date((n + 14 * 3600) * 1000).toISOString().slice(0, 7);
};
export const currencyFrom = (v: unknown) => { const n = num(v), c = String.fromCharCode((n >> 16) & 255, (n >> 8) & 255, n & 255); return /^[A-Z]{3}$/.test(c) ? c : ''; };
export const digits = (currency: string) => { try { return new Intl.NumberFormat('en-US', { style: 'currency', currency }).resolvedOptions().maximumFractionDigits ?? 2; } catch { return 2; } };
/** BuiltInCategory, in its order, with the names the phones give them, when the person did not change them. */
const NAMES: Record<string, string> = { market: tr('Market'), meals: tr('Meals'), gifts: tr('Gifts'), salary: tr('Salary'), utilities: tr('Utilities'), entertainment: tr('Entertainment'), transportation: tr('Transportation'), healthcare: tr('Healthcare'), subscriptions: tr('Subscriptions'), education: tr('Education'), travel: tr('Travel'), groceries: tr('Groceries'), insurance: tr('Insurance'), savings: tr('Savings'), investments: tr('Investments'), taxes: tr('Taxes'), loans: tr('Loans'), donations: tr('Donations'), miscellaneous: tr('Miscellaneous'), clothing: tr('Clothing'), personalCare: tr('Personal Care'), homeMaintenance: tr('Home Maintenance'), communication: tr('Communication'), fitness: tr('Fitness'), transfer: tr('Transfer'), bankSlip: tr('Bank Slip'), creditCard: tr('Credit Card') };
const BUILT_IN = Object.keys(NAMES);

/** `group`: the id of a family group. Its currency and adjusted balance are on its own row, and its balance counts every month. */
export function realData(tables: Tables, guess: string, group?: string): Real {
  const own = group ? tables.groups?.get(group) : undefined;
  const rows = (t: string) => [...(tables[t] ?? new Map<string, Row>())];

  // Categories. Names are unique on the phone, so the web can use the name itself.
  const names = new Map<string, string>(), looks = new Map<string, Category>();
  const saved = new Map(rows('categories').map(([, r]) => [str(r.key), r]));
  const keys = [...new Set([...BUILT_IN, ...saved.keys()])].filter(Boolean);
  for (const key of keys) {
    const r = saved.get(key), own = BUILT_IN.includes(key);
    const name = str(r?.name) || (own ? NAMES[key] : tr('Unknown category'));
    const asset = str(r?.icon_asset).replace(/^lucide_icon/, '');
    names.set(key, name);
    const first = key[0].toUpperCase() + key.slice(1);
    if (!looks.has(name)) looks.set(name, { name, key, ...(own ? { base: NAMES[key], plain: first } : {}), ...(r?.is_hidden === true || r?.is_hidden === 1 ? { hidden: true } : {}), icon: asset || (own ? first : 'Dollar'), tint: typeof r?.color_index === 'number' ? Math.abs(r.color_index) % 8 : undefined, order: typeof r?.sort_order === 'number' ? r.sort_order : own ? BUILT_IN.indexOf(key) : 999 });
  }
  const cat = (v: unknown) => {
    const raw = str(v).replace(/^category\./, '') || 'miscellaneous';
    const known = names.get(raw) ?? names.get(BUILT_IN.find((b) => b.toLowerCase() === raw.toLowerCase()) ?? '');
    if (known) return known;
    if (!looks.has(tr('Unknown category'))) looks.set(tr('Unknown category'), { name: tr('Unknown category'), icon: 'Dollar', order: 9999 });
    return tr('Unknown category');
  };

  // Statements first: a deleted card whose statements have purchases still counts (CreditCardService.deletedCards).
  const list = rows('credit_card_statements').map(([id, r]) => ({ id, card: str(r.credit_card_uuid), closing: day(r.closing_date), due: day(r.due_date), isPaid: yes(r.is_paid), paidOn: r.paid_date ? day(r.paid_date) : undefined }));
  const cardFrom = (id: string, r: Row): Card => ({ id, name: str(r.name), last4: str(r.last_four_digits), brand: BRAND[str(r.card_brand)] ?? '', color: str(r.card_color), closes: num(r.closing_day), due: num(r.due_day), limit: num(r.credit_limit), main: yes(r.is_default) || undefined, ...(str(r.accounts) ? { accounts: str(r.accounts) } : {}) });
  const cards: Card[] = rows('credit_cards').sort(([, a], [, b]) => num(b.is_default) - num(a.is_default) || num(a.created_at) - num(b.created_at))
    .map(([id, r]) => cardFrom(id, r));
  for (const s of list) if (s.card && !cards.some((c) => c.id === s.card)) { const r = goneOf(tables).get(`credit_cards/${s.card}`); cards.push(r && str(r.name) ? { ...cardFrom(s.card, r), main: undefined, gone: true } : { id: s.card, name: tr('Deleted Card'), last4: '', brand: '', color: 'black', closes: 1, due: 1, limit: 0, gone: true }); }

  const family = group ? familyFrom(tables, group, cat, (id) => cards.find((c) => c.id === id && !c.gone)?.name) : undefined;
  const log = (r: Row) => { const l = family?.log(r); return l ? { log: l } : {}; };

  // A part of a split income is an ordinary transfer whose wallet side names the income (WalletSplit.splitLegTransactionIds).
  const splitOf = new Map<string, string>(), sent = new Map<string, number>();
  for (const [, r] of rows('wallet_entries')) if (str(r.split_of_tx_uuid) && str(r.transfer_uuid)) splitOf.set(str(r.transfer_uuid), str(r.split_of_tx_uuid));
  for (const [, r] of rows('transactions')) { const income = splitOf.get(str(r.wallet_transfer_uuid)); if (income) sent.set(income, (sent.get(income) ?? 0) + num(r.amount)); }

  const moved = (r: Row) => {
    const l = linkFrom(r.family_transfer);
    return l ? { link: { ...l, waiting: !!family && isWaiting(l, str(r.created_by_uid), family.notes) } } : {};
  };
  const planEarly = new Set(rows('transactions').filter(([, r]) => str(r.settled_by_transaction_uuid)).map(([, r]) => str(r.parent_transaction_uuid)).filter(Boolean));
  const txs: Tx[] = [], early: Tx[] = [];
  for (const [id, r] of rows('transactions')) {
    const parent = str(r.parent_transaction_uuid), rule = str(r.repeat_rule), installments = yes(r.has_installments), repeats = yes(r.is_recurring);
    if (yes(r.is_credit_card_statement)) continue;
    // The head of an installment plan is a template worth zero. An installment paid early was paid by its own debit.
    if (installments && !parent) continue;
    const date = day(r.date), month = r.budget_month_date == null ? monthOf(date) : monthFrom(r.budget_month_date);
    const n = num(r.installment_number), of = num(r.total_installments), part = n > 0 && of > 0;
    const card = str(r.credit_card_uuid) || undefined;
    const sign = str(r.type).toLowerCase() === 'income' ? 1 : -1, head = tables.transactions.get(parent), full = num(head?.original_amount) || num(r.original_amount), paidEarly = !!str(r.settled_by_transaction_uuid);
    // The day of a monthly repeat is the day of its first month: the 31st is the 28th in February.
    const started = (!rule && head) || r;
    const unlisted = repeats && !parent ? 'head' as const : card && str(r.statement_payment_uuid) ? 'received' as const : splitOf.has(str(r.wallet_transfer_uuid)) ? 'leg' as const : undefined;
    const lock = str(r.family_transfer) ? tr('It is one side of a transfer with a family group.') : sent.get(id) || splitOf.has(str(r.wallet_transfer_uuid)) ? tr('This income is split between wallets.') : paidEarly || planEarly.has(parent) ? tr('Part of this purchase was paid early.')
      : str(r.cancelled_by_transaction_uuid) ? tr('This purchase was cancelled.')
      : yes(r.is_statement_payment) || yes(r.is_early_payment) || yes(r.is_cancellation_refund) || str(r.statement_payment_uuid) ? tr('It is part of a card payment or refund.') : '';
    (paidEarly ? early : txs).push({
      id, date, title: str(r.title), cat: cat(r.category), cents: sign * num(r.amount), wallet: MAIN, card,
      ...(month !== monthOf(date) ? { month } : {}),
      // The first month of a repeat is not on a statement either (DBHelper.statementRowFilter).
      ...(card && !(repeats && !parent) && str(r.statement_uuid) ? { stmt: str(r.statement_uuid) } : {}),
      ...(part ? { installment: [n, of] as [number, number] } : repeats || rule || parent ? { repeats: true } : {}),
      ...(!part && (ruleOf(rule) || (!rule && (repeats || parent))) ? { pattern: patternFrom(rule, started.unadjusted_date ? day(started.unadjusted_date) : date), ...(weekendOf(r.business_day_rule) === 'exact' || ruleOf(rule)?.lane === 'W' ? {} : { weekend: weekendOf(r.business_day_rule) }) } : {}), ...(!part && (rule || repeats || parent) ? { every: repeatText(rule, started.unadjusted_date ? day(started.unadjusted_date) : date) } : {}), ...log(r), ...moved(r),
      ...(str(r.fx_currency) ? { fx: { cur: str(r.fx_currency).toUpperCase(), cents: num(r.fx_amount), typed: yes(r.fx_is_received), ...(num(r.fx_rate_micros) > 0 ? { rate: num(r.fx_rate_micros) / 1e6 } : {}) } } : {}),
      ...(parent || repeats || rule ? { series: rule ? rule.split('|')[1] : parent || id } : {}),
      // Left out of spending, kept in the balance: wallet transfers and the debits that pay a statement.
      ...(str(r.wallet_transfer_uuid) || yes(r.is_statement_payment) ? { transfer: true } : {}),
      ...(lock ? { locked: lock } : {}), ...(str(r.fx_currency) ? { rated: true } : {}),
      ...(unlisted ? { unlisted } : {}), ...(unlisted === 'leg' ? { partOf: splitOf.get(str(r.wallet_transfer_uuid)) } : {}), ...(sign > 0 && sent.get(id) ? { sent: sent.get(id) } : {}), ...(paidEarly ? { early: true, paidBy: str(r.settled_by_transaction_uuid) } : {}), ...(yes(r.is_early_payment) ? { advance: true } : {}), ...(str(r.cancelled_by_transaction_uuid) ? { refunded: str(r.cancelled_by_transaction_uuid) } : {}), ...(yes(r.is_cancellation_refund) ? { refund: true } : {}),
      ...(card && part && parent && (head || full) ? { purchase: { date: head ? day(head.date) : date, cents: full ? sign * full : 0 } } : {}),
    });
  }

  const entries = rows('wallet_entries');
  const common = new Map<string, number>();
  // The other side is in the main currency, unless it is another wallet.
  const withMain = new Set(rows('transactions').map(([, r]) => str(r.wallet_transfer_uuid)).filter(Boolean));
  for (const [, r] of entries) { const c = str(r.counter_currency); if (c && (!str(r.transfer_uuid) || withMain.has(str(r.transfer_uuid)))) common.set(c, (common.get(c) ?? 0) + 1); }
  const stored = group ? str(own?.currency).toUpperCase() : currencyFrom(tables.settings?.get(SETTING.currency)?.value);
  const currency = stored || [...common].sort((a, b) => b[1] - a[1])[0]?.[0] || guess;

  const mainName = (group ? '' : str(tables.settings?.get(SETTING.mainName)?.value).trim()) || tr('Main');
  const wallets: Wallet[] = [{ id: MAIN, name: mainName, currency, opening: 0, main: true }, ...rows('wallets').filter(([, r]) => !yes(r.is_archived)).sort(([, a], [, b]) => num(a.sort_order) - num(b.sort_order) || num(a.created_at) - num(b.created_at))
    .map(([id, r]) => ({ id, name: str(r.name), currency: str(r.currency).toUpperCase(), opening: num(r.opening_balance_minor) }))];
  // Whose each card row is. A payment or an early payment has no card of its own, so it follows the statement it is for.
  const archived = rows('wallets').filter(([, r]) => yes(r.is_archived) && str(r.currency).toUpperCase() === currency).map(([id]) => id), whole = { wallets, archived };
  if (cards.some((c) => c.accounts)) {
    const all = [...txs, ...early], byId = new Map(list.map((s) => [s.id, s])), paying = new Map<string, string>(), settling = new Map<string, { closing: string; owner: string }>();
    for (const t of all) {
      if (!t.card) continue;
      const st = byId.get(t.stmt ?? str(tables.transactions.get(t.id)?.statement_uuid)), r = tables.transactions.get(t.id)!;
      t.wallet = ownerOf(whole, cards.find((c) => c.id === t.card)?.accounts, st && monthOf(st.closing));
      if (str(r.statement_payment_uuid)) paying.set(str(r.statement_payment_uuid), t.wallet);
      const by = str(r.settled_by_transaction_uuid);
      if (by && st && st.closing < (settling.get(by)?.closing ?? '9')) settling.set(by, { closing: st.closing, owner: t.wallet });
    }
    for (const t of all) if (!t.card) t.wallet = paying.get(t.id) ?? settling.get(t.id)?.owner ?? t.wallet;
  }
  const name = new Map(rows('wallets').map(([id, r]) => [id, str(r.name)]));
  const sender = new Map<string, string>();
  for (const [, r] of entries) if (str(r.kind) === 'transfer_out') sender.set(str(r.transfer_uuid), name.get(str(r.wallet_uuid)) ?? '');
  for (const [, r] of rows('transactions')) if (str(r.wallet_transfer_uuid) && str(r.type).toLowerCase() !== 'income') sender.set(str(r.wallet_transfer_uuid), mainName);
  for (const t of txs) { const u = str(tables.transactions.get(t.id)?.wallet_transfer_uuid); if (u) t.move = u; if (u && t.cents > 0) t.from = sender.get(u); }

  const rates: Record<string, number> = {}, rated: Record<string, number> = {};
  const open = new Map(wallets.map((w) => [w.id, w])), closed: Tx[] = [], purses = new Map<string, Purse>();
  // "all" is the total for every wallet, "wallet:<id>" one wallet's own plan, and a currency what its wallets share.
  const purse = (c: unknown) => {
    const raw = str(c), own = raw.startsWith('wallet:') ? raw.slice(7) : undefined, view = raw.startsWith('view:') ? raw.slice(5) : undefined, k = own || view || raw === 'all' ? raw : raw.toUpperCase();
    if (!purses.has(k)) purses.set(k, { currency: own ? str(tables.wallets?.get(own)?.currency).toUpperCase() : raw === 'all' || view ? currency : k, ...(own ? { wallet: own } : view ? { view } : raw === 'all' ? { total: true } : {}), budgets: {}, plans: [] });
    return purses.get(k)!;
  };
  for (const [id, r] of entries) {
    const w = open.get(str(r.wallet_uuid));
    if (!w) {
      const old = tables.wallets?.get(str(r.wallet_uuid)), when = r.series_period == null ? monthOf(day(r.date)) : monthFrom(r.series_period);
      if (old && str(r.kind) === 'expense') closed.push({ id, date: day(r.date), title: str(r.title), cat: cat(r.category), cents: -num(r.amount_minor), wallet: str(r.wallet_uuid), month: when, was: { cents: -num(r.amount_minor), cur: str(old.currency).toUpperCase() } });
      continue;
    }
    const kind = str(r.kind), move = kind === 'transfer_in' || kind === 'transfer_out', from = kind === 'transfer_in' ? sender.get(str(r.transfer_uuid)) : undefined;
    const date = day(r.date), month = r.series_period == null ? monthOf(date) : monthFrom(r.series_period), n = num(r.installment_number), of = num(r.total_installments);
    txs.push({
      id, date, title: str(r.title) || (from ? tr('From {0}', from) : move ? tr('Transfer') : kind === 'adjustment' ? tr('Balance adjustment') : cat(r.category)), cat: cat(r.category),
      cents: (kind === 'transfer_out' || kind === 'expense' ? -1 : 1) * num(r.amount_minor), wallet: w.id,
      ...(month !== monthOf(date) ? { month } : {}), ...(from ? { from } : {}), ...(move ? { move: str(r.transfer_uuid) } : {}), ...(move || kind === 'adjustment' ? { transfer: true } : {}), ...(str(r.split_of_tx_uuid) ? { locked: tr('This income is split between wallets.') } : kind === 'adjustment' || str(r.credit_card_uuid) ? { locked: tr('Nituva made this row on the phone.') } : {}), ...(r.counter_amount_minor != null ? { rated: true } : {}),
      ...(n && of ? { installment: [n, of] as [number, number] } : str(r.series_uuid) ? { repeats: true } : {}), ...(str(r.series_uuid) ? { series: str(r.series_uuid) } : {}), ...log(r),
    });
    const rate = num(r.market_rate_micros) || num(r.rate_micros);
    if (rate > 0 && num(r.date) >= (rated[w.currency] ?? 0)) { rated[w.currency] = num(r.date); rates[w.currency] = rate / 1e6; }
  }

  for (const t of txs) if (t.cents < 0 && !t.transfer && archived.includes(t.wallet)) closed.push({ ...t, was: { cents: t.cents, cur: currency } });

  const budgets: Data['budgets'] = {}, allocations: Data['allocations'] = {}, about: NonNullable<Data['about']> = {};
  for (const [, r] of rows('budgets')) budgets[monthFrom(r.month_date)] = num(r.amount);
  for (const [, r] of rows('budget_allocations')) { const m = (allocations[monthFrom(r.month_date)] ??= {}), c = cat(r.category_key); m[c] = (m[c] ?? 0) + num(r.allocated_amount);
    const rule = str(r.repeat_rule), from = rule.split('|')[4] ?? '', first = /^\d{8}$/.test(from) ? `${from.slice(0, 4)}-${from.slice(4, 6)}-${from.slice(6)}` : `${monthFrom(r.month_date)}-01`;
    (about[monthFrom(r.month_date)] ??= {})[c] ??= { ...(rule || yes(r.is_recurring) || str(r.parent_allocation_uuid) ? { every: repeatText(rule, first, false) } : {}), ...log(r) };
  }

  for (const [, r] of rows('currency_budgets')) purse(r.currency).budgets[monthFrom(r.month_date)] = num(r.amount);
  // Newest last, so it wins over an older one for the same month.
  for (const [, r] of rows('currency_budget_allocations').sort(([, a], [, b]) => num(a.created_at) - num(b.created_at))) purse(r.currency).plans.push({ month: monthFrom(r.month_date), cat: cat(r.category_key), cents: num(r.allocated_amount), on: r.is_recurring == null || yes(r.is_recurring), ...(str(r.repeat_rule) ? { every: repeatText(str(r.repeat_rule), `${monthFrom(r.month_date)}-01`, false) } : {}) });

  const out = group ? '' : str(tables.settings?.get(SETTING.walletsOut)?.value);
  const preset = group ? '' : str(tables.settings?.get(SETTING.walletSplit)?.value);
  const views = group ? [] : rows('settings').flatMap(([id, r]) => readView(id, r.value) ?? []);
  const data: Data = { ...(views.length ? { views } : {}), ...(archived.length ? { archived } : {}), ...(preset ? { preset } : {}), ...(out ? { out: out.split(',').filter(Boolean) } : {}), ...(purses.size ? { purses: [...purses.values()] } : {}), ...(closed.length ? { closed } : {}), txs, cards, wallets, tags: group ? [] : readTags(tables.settings?.get(SETTING.tags)?.value, (k) => names.get(k)), budgets, allocations, paid: {}, statements: list, rates, early, about };
  // The balance starts from the adjusted amount and, on older accounts, only counts from a fixed month (BalanceHistoryStart).
  const start = group ? 0 : tables.settings?.get(SETTING.start)?.value;
  const from = typeof start === 'number' && start > 0 ? monthFrom(start) : '';
  const before = from ? ledger(data, MAIN, '9999-12-31').filter((t) => monthOf(t.date) < from).reduce((a, t) => a + t.cents, 0) : 0;
  wallets[0].opening = num(group ? own?.balance_offset : tables.settings?.get(SETTING.offset)?.value) - before;

  return { data, currency, currencyKnown: !!stored, categories: [...looks.values()].sort((a, b) => a.order - b.order), counts: { transactions: txs.length, cards: cards.filter((c) => !c.gone).length, wallets: wallets.length }, people: family?.people ?? [], ...(own ? { groupName: str(own.name) } : {}), asks: family ? asksFrom(family, txs.flatMap((t) => t.link ?? []), day) : [] };
}
