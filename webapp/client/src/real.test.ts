// A made-up Drive folder, written the way the phones write it. No real person, bank or amount.
process.env.TZ = 'America/Sao_Paulo';
import { describe, expect, it } from 'vitest';
import { DriveError, findSpaces, merge, readSpace, spacesOf, type Value } from './drive';
import { dailyBalance, ledger, listed, plan, statements, sumListed } from './model';
import { monthFrom, realData } from './real';

const clock = (ms: number, device = 'aaaaaaaa') => `${String(ms).padStart(16, '0')}-0000-${device}`;
const line = (t: string, id: string, v: Record<string, Value>, ms = 1000, device?: string) => JSON.stringify({ t, id, v, c: Object.fromEntries(Object.keys(v).map((k) => [k, clock(ms, device)])), s: 1 });
const at = (date: string) => new Date(`${date}T12:00:00-03:00`).getTime() / 1000;
const month = (m: string) => new Date(`${m}-01T00:00:00-03:00`).getTime() / 1000;
const OFFSET = 'A76CE7C1-3FA0-5D73-8DB1-3A4977E6AE47', START = 'B80361BD-EBAD-58E7-A62C-1CA281B8D0E7', CURRENCY = 'CF8F3BE8-433F-59AD-8EB4-16EA1CFD7ADC';
let n = 0;
const tx = (date: string, title: string, amount: number, more: Record<string, Value> = {}) => line('transactions', String(more.id ?? `T${++n}`), { title, amount, type: 'expense', category: 'market', date: at(date), budget_month_date: month(date.slice(0, 7)), ...more });
const TODAY = '2026-12-09';
const read = (lines: string[]) => realData(merge([lines.join('\n')]), 'USD');

describe('reading the files', () => {
  it('the newest clock wins for each field, in any order of files', () => {
    const a = line('transactions', 'X', { title: 'Old', amount: 1 }, 1000), b = line('transactions', 'X', { title: 'New' }, 2000, 'bbbbbbbb');
    for (const files of [[a, b], [b, a]]) expect(merge(files).transactions.get('X')).toEqual({ title: 'New', amount: 1 });
  });
  it('leaves out deleted rows, also when the delete comes first, and values with a broken clock', () => {
    const made = line('budgets', 'B', { amount: 5 }, 1000), gone = line('budgets', 'B', { _deleted: true }, 2000);
    expect(merge([gone, made]).budgets.size).toBe(0);
    expect(merge([made, JSON.stringify({ t: 'budgets', id: 'B', v: { amount: 9 }, c: { amount: 'x' }, s: 1 })]).budgets.get('B')).toEqual({ amount: 5 });
  });
  it('says why Google refused', async () => {
    const no = (status: number, body: string) => findSpaces('k', async () => new Response(body, { status })).catch((e) => [e.why, e.detail]);
    expect(await no(403, '{"error":{"errors":[{"reason": "accessNotConfigured"}]}}')).toEqual(['off', '403 accessNotConfigured']);
    expect(await no(403, '{"error":{"errors":[{"reason": "insufficientPermissions"}]}}')).toEqual(['permission', '403 insufficientPermissions']);
    expect(await no(401, '{}')).toEqual(['sign_in', '401']);
  });
  it('a damaged file stops the reading instead of showing wrong numbers', () => expect(() => merge(['{"t":'])).toThrow(DriveError));
  const file = (space: string, device: string, seq: number) => ({ id: `${space}${device}${seq}`, name: '', createdTime: `2026-12-0${seq}`, appProperties: { space, kind: 'changes', device, seq: String(seq) } });
  it('reads each device in order, stops at a gap, and keeps logins apart', () => {
    const s = spacesOf([file('me', 'd1', 2), file('me', 'd1', 1), file('me', 'd1', 4), file('me', 'd2', 1), file('me', 'd2', 1), file('you', 'd3', 2)]);
    expect(s.find((x) => x.id === 'me')).toMatchObject({ missing: 1, waiting: false, files: [{ id: 'med11' }, { id: 'med12' }, { id: 'med21' }, { id: 'med21' }] });
    expect(s.find((x) => x.id === 'you')).toMatchObject({ files: [], missing: 1 });
  });
  it('waits while a phone sends a fresh copy', () => {
    const g = (at: string, ready: string) => ({ id: at, name: '', appProperties: { space: 'me', kind: 'generation', at, ready } });
    expect(spacesOf([g('1', '1'), g('2', '0'), file('me', 'd1', 1)])[0].waiting).toBe(true);
    expect(spacesOf([g('1', '0'), g('2', '1'), file('me', 'd1', 1)])[0].waiting).toBe(false);
  });
  it('only ever asks Google to list and download, from the hidden folder', async () => {
    const seen: [string, string | undefined][] = [];
    const fake = async (url: string, init?: RequestInit) => { seen.push([url, init?.method]); return new Response(url.includes('alt=media') ? line('budgets', 'B', { amount: 5 }) : JSON.stringify(url.includes('pageToken') ? { files: [file('me', 'd1', 2)] } : { files: [file('me', 'd1', 1)], nextPageToken: 'p' })); };
    const [space] = await findSpaces('k', fake);
    expect((await readSpace(space, 'k', () => {}, fake)).budgets.size).toBe(1);
    expect(seen).toHaveLength(4);
    for (const [url, method] of seen) { expect(method).toBeUndefined(); expect(url).toMatch(/^https:\/\/www\.googleapis\.com\/drive\/v3\/files[?/]/); }
    expect(seen[0][0]).toContain('spaces=appDataFolder');
  });
  it('says what went wrong', async () => {
    const answer = (status: number) => async () => new Response('{}', { status });
    await expect(findSpaces('k', answer(401))).rejects.toMatchObject({ why: 'sign_in' });
    await expect(findSpaces('k', answer(403))).rejects.toMatchObject({ why: 'permission' });
  });
});

describe('the same numbers as the phone', () => {
  const card = line('credit_cards', 'C', { name: 'Blue', last_four_digits: '1234', card_brand: 'visa', card_color: 'blue', closing_day: 4, due_day: 13, credit_limit: 100000, is_default: true });
  const statement = (id: string, closing: string, due: string, more: Record<string, Value> = {}) => line('credit_card_statements', id, { credit_card_uuid: 'C', closing_date: at(closing), due_date: at(due), is_paid: false, ...more });
  const on = (s: string) => ({ credit_card_uuid: 'C', statement_uuid: s });

  it('reads a month written as a time in any zone, or as yyyymm', () => expect([monthFrom(month('2026-12')), monthFrom(Date.UTC(2026, 10, 30, 10) / 1000), monthFrom(202612)]).toEqual(['2026-12', '2026-12', '2026-12']));
  it('balance: adjusted amount, cash and statements on their due day; a card purchase alone does not move it', () => {
    const { data } = read([line('settings', OFFSET, { value: 50000 }), card, statement('S', '2026-12-04', '2026-12-13'), tx('2026-12-01', 'Pay', 200000, { type: 'income', category: 'salary' }), tx('2026-12-02', 'Food', 10000), tx('2026-11-20', 'Shoes', 30000, on('S'))]);
    const days = dailyBalance(ledger(data, 'main', TODAY), data.wallets[0].opening, '2026-12');
    expect([days[0], days[1], days[11], days[12]]).toEqual([250000, 240000, 240000, 210000]);
  });
  it('a fixed balance start leaves older rows out of the balance but keeps them in the list', () => {
    const { data } = read([line('settings', OFFSET, { value: 1000 }), line('settings', START, { value: month('2026-12') }), tx('2026-10-01', 'Old', 700), tx('2026-12-01', 'New', 100)]);
    expect(ledger(data, 'main', TODAY).at(-1)!.after).toBe(900);
    expect(data.txs).toHaveLength(2);
    const all = read([line('settings', OFFSET, { value: 1000 }), JSON.stringify({ t: 'settings', id: START, v: { value: -9223372036854775808 }, c: { value: clock(1) }, s: 1 }), tx('2026-10-01', 'Old', 700)]).data;
    expect(ledger(all, 'main', TODAY).at(-1)!.after).toBe(300);
  });
  it('credit larger than its statement goes on to the next one', () => {
    const { data } = read([card, statement('S1', '2026-10-04', '2026-10-13'), statement('S2', '2026-11-04', '2026-11-13'), tx('2026-10-01', 'Return', 300, { type: 'income', ...on('S1') }), tx('2026-11-01', 'Buy', 500, on('S2'))]);
    expect(statements(data, TODAY).map((s) => [s.id, s.charged])).toEqual([['S2', 200], ['S1', 0]]);
    expect(ledger(data, 'main', TODAY).map((t) => t.cents)).toEqual([-200]);
  });
  it('statement status follows the phone', () => {
    const { data } = read([card, statement('A', '2026-11-04', '2026-11-13'), statement('B', '2026-12-04', '2026-12-13'), statement('C', '2027-01-04', '2027-01-13'), statement('D', '2026-10-04', '2026-10-13', { is_paid: true, paid_date: at('2026-10-13') }), statement('E', '2026-12-05', '2026-12-14', { is_paid: true, paid_date: at('2026-12-14') }), ...['A', 'B', 'C', 'D', 'E'].map((s) => tx('2026-09-01', s, 1, on(s)))]);
    expect(Object.fromEntries(statements(data, TODAY).map((s) => [s.id, s.status]))).toEqual({ A: 'Overdue', B: 'Awaiting Payment', C: 'Open', D: 'Paid', E: 'Scheduled' });
  });
  it('installments: the empty head is skipped, and one paid early is not counted twice', () => {
    const { data } = read([tx('2026-12-01', 'Phone', 0, { id: 'H', has_installments: true, total_installments: 3 }), tx('2026-12-01', 'Phone', 100, { parent_transaction_uuid: 'H', installment_number: 1, total_installments: 3 }), tx('2027-01-01', 'Phone', 100, { parent_transaction_uuid: 'H', installment_number: 2, total_installments: 3, settled_by_transaction_uuid: 'P' })]);
    expect(data.txs.map((t) => t.installment)).toEqual([[1, 3]]);
  });
  it('a split income shows once with what stayed, its parts are not rows, and the balance is the same', () => {
    const part = (id: string) => line('wallet_entries', `e${id}`, { wallet_uuid: 'W', date: at('2026-12-05'), kind: 'transfer_in', amount_minor: 50, transfer_uuid: id, split_of_tx_uuid: 'I' });
    const { data } = read([line('wallets', 'W', { name: 'Abroad', currency: 'USD' }), part('M1'), part('M2'), tx('2026-12-05', 'To Abroad', 300, { wallet_transfer_uuid: 'M1' }), tx('2026-12-05', 'To Abroad', 200, { wallet_transfer_uuid: 'M2' }), tx('2026-12-05', 'Pay', 1000, { id: 'I', type: 'income' }), tx('2026-12-06', 'Food', 100), tx('2026-12-07', 'To Abroad', 40, { wallet_transfer_uuid: 'alone' })]);
    expect(listed(data, 'main', TODAY).map((t) => [t.title, t.cents, t.after])).toEqual([['Pay', 500, 500], ['Food', -100, 400], ['To Abroad', -40, 360]]);
    expect(ledger(data, 'main', TODAY).at(-1)!.after).toBe(360);
  });
  it('a card purchase in installments shows once, on its day, at full value; the first row of a repeat is not listed but counts', () => {
    const child = (k: number, more = {}) => tx(`2026-${10 + k}-10`, 'Sofa', 100, { parent_transaction_uuid: 'H', installment_number: k, total_installments: 2, ...on(`S${k}`), ...more });
    const { data } = read([card, statement('S1', '2026-12-04', '2026-12-13'), statement('S2', '2027-01-04', '2027-01-13'), tx('2026-11-03', 'Sofa', 0, { id: 'H', has_installments: true, original_amount: 200, credit_card_uuid: 'C' }), child(1), child(2), tx('2026-12-01', 'Rent', 70, { is_recurring: true })]);
    const rows = listed(data, 'main', TODAY);
    expect(rows.map((t) => [t.date, t.title, t.cents, t.whole])).toEqual([['2026-11-03', 'Sofa', -200, 2], ['2026-12-13', 'Blue Statement', -100, undefined], ['2027-01-13', 'Blue Statement', -100, undefined]]);
    expect([rows.at(-1)!.after, sumListed(rows), sumListed(rows.slice(0, 1))]).toEqual([-270, -200, -200]);
  });
  it('paying a statement lowers it, and only the payment shows, not the card side', () => {
    const { data } = read([card, statement('S', '2026-12-04', '2026-12-13'), tx('2026-11-20', 'Shoes', 300, on('S')), tx('2026-12-06', 'Payment received', 250, { type: 'income', statement_payment_uuid: 'P', ...on('S') }), tx('2026-12-06', 'Statement payment', 250, { id: 'P', is_statement_payment: true })]);
    expect(listed(data, 'main', TODAY).map((t) => [t.title, t.cents, t.after])).toEqual([['Shoes', -300, 0], ['Statement payment', -250, -250], ['Blue Statement', -50, -300]]);
  });
  it('an installment paid early is listed but never counted', () => {
    const { data } = read([tx('2026-12-01', 'Phone', 100, { parent_transaction_uuid: 'H', installment_number: 1, total_installments: 2, settled_by_transaction_uuid: 'P' }), tx('2026-12-02', 'Paid', 90, { id: 'P' })]);
    const rows = listed(data, 'main', TODAY);
    expect([rows.map((t) => [t.title, t.after]), sumListed(rows)]).toEqual([[['Phone', 0], ['Paid', -90]], -90]);
  });
  it('spending leaves out transfers and statement payments, and the plan uses the budget month', () => {
    const { data } = read([line('budgets', 'B', { month_date: month('2026-12'), amount: 9000 }), line('budget_allocations', 'A', { month_date: month('2026-12'), category_key: 'market', allocated_amount: 4000 }), tx('2026-12-02', 'Food', 100), tx('2026-12-02', 'To Wise', 200, { wallet_transfer_uuid: 'W' }), tx('2026-12-02', 'Card bill', 400, { is_statement_payment: true }), tx('2026-11-30', 'Moved', 800, { budget_month_date: month('2026-12') })]);
    const p = plan(data, '2026-12', 'main');
    expect([p.budget, p.used, p.spent, p.allocations]).toEqual([9000, 100, 900, [{ cat: 'Market', planned: 4000, used: 900 }]]);
  });
  it('a deleted card keeps its statements in the balance and leaves the list of cards', () => {
    const { data, counts } = read([statement('S', '2026-11-04', '2026-11-13'), tx('2026-11-01', 'Buy', 500, on('S'))]);
    expect([ledger(data, 'main', TODAY)[0].cents, counts.cards, data.cards[0].gone]).toEqual([-500, 0, true]);
  });
  it('names, icons and colors of categories; renamed, made by the person, and unknown', () => {
    const { data, categories } = read([line('categories', 'builtin.market', { key: 'market', is_builtin: true, name: 'Feira', color_index: 2 }), line('categories', 'x', { key: 'custom_x', name: 'Coffee', icon_asset: 'lucide_iconCoffee' }), tx('2026-12-01', 'a', 1), tx('2026-12-02', 'b', 1, { category: 'custom_x' }), tx('2026-12-03', 'c', 1, { category: 'custom_gone' }), tx('2026-12-04', 'd', 1, { category: 'category.personalCare' })]);
    expect(data.txs.map((t) => t.cat)).toEqual(['Feira', 'Coffee', 'Unknown category', 'Personal Care']);
    expect(categories.find((c) => c.name === 'Feira')).toMatchObject({ icon: 'Market', tint: 2 });
    expect(categories.find((c) => c.name === 'Coffee')?.icon).toBe('Coffee');
  });
  it('wallets: balance, transfers, hidden when archived, and the latest rate', () => {
    const entry = (id: string, v: Record<string, Value>) => line('wallet_entries', id, { wallet_uuid: 'W', date: at('2026-12-01'), ...v });
    const { data, currency, currencyKnown } = read([line('settings', CURRENCY, { value: 0x42524c }), line('wallets', 'W', { name: 'Wise', currency: 'usd', opening_balance_minor: 1000 }), line('wallets', 'Z', { name: 'Old', currency: 'EUR', is_archived: true }), entry('e1', { kind: 'transfer_in', amount_minor: 500, transfer_uuid: 'M', rate_micros: 5_400_000 }), entry('e2', { kind: 'expense', amount_minor: 200, category: 'meals', title: 'Lunch' }), entry('e3', { kind: 'adjustment', amount_minor: -50 }), tx('2026-12-01', 'To Wise', 2700, { wallet_transfer_uuid: 'M' })]);
    expect([currency, currencyKnown, data.wallets.map((w) => w.name), data.rates.USD]).toEqual(['BRL', true, ['Main', 'Wise'], 5.4]);
    expect(ledger(data, 'W', TODAY).at(-1)!.after).toBe(1250);
    expect(data.txs.find((t) => t.id === 'e1')).toMatchObject({ title: 'From Main', from: 'Main', transfer: true });
  });
  it('an empty copy opens without breaking', () => expect(read([]).data.wallets).toHaveLength(1));
});
