// A made-up Drive that keeps what the web sends, and a reader that opens it again like a phone would.
process.env.TZ = 'America/Sao_Paulo';
import { createHash } from 'node:crypto';
import { describe, expect, it } from 'vitest';
import { listFiles, merge, readSpace, spacesOf, type DriveFile } from './drive';
import { dailyBalance, ledger, listed, plan, statements } from './model';
import { realData, SETTING } from './real';
import { begin, Clock, personalBox, Saver, webChanges } from './save';
import { like } from './allocate';
import { moved, nextTint, PALETTE, putTag, tagText, wrongName } from './categories';
import * as write from './write';
import { dropCopies, link, repairOf } from './loose';

const ME = 'login1', TODAY = '2027-01-10', KEYS: Record<string, string> = { Market: 'market', Salary: 'salary', Meals: 'meals', 'Home Maintenance': 'homeMaintenance' };
class Fake {
  files: (DriveFile & { body: string; type: string })[] = [];
  /** What the next uploads answer: a status, or "lost" when the file arrives but the answer does not. */
  next: (number | 'lost')[] = [];
  seen: string[] = [];
  fetch = async (url: string, init?: RequestInit): Promise<Response> => {
    this.seen.push(`${init?.method ?? 'GET'} ${url.split('?')[0]}`);
    if (init?.method === 'POST') {
      const say = this.next.shift();
      if (typeof say === 'number') return new Response('{}', { status: say });
      const edge = /boundary=(\S+)/.exec((init.headers as Record<string, string>)['content-type'])![1];
      const [, a, b] = String(init.body).split(`--${edge}`).map((x) => x.replace(/^\r\n|\r\n$/g, '').split('\r\n\r\n'));
      const meta = JSON.parse(a[1]) as { name: string; parents: string[]; appProperties: Record<string, string> };
      expect(meta.parents).toEqual(['appDataFolder']);
      this.files.push({ id: `f${this.files.length}`, name: meta.name, appProperties: meta.appProperties, createdTime: '2027-01-10T12:00:00Z', body: b[1], type: b[0] });
      if (say === 'lost') throw new TypeError('no answer');
      return new Response('{}');
    }
    const id = /files\/(\w+)\?alt=media/.exec(url)?.[1];
    return new Response(id ? this.files.find((f) => f.id === id)!.body : JSON.stringify({ files: this.files.map(({ body: _b, type: _t, ...f }) => f) }));
  };
}
async function open(d: Fake, device?: string) {
  const [space] = spacesOf(await listFiles('k', d.fetch));
  return new Saver(await readSpace(space, 'k', () => {}, d.fetch), space.id, personalBox(space.id, space.generation, d.fetch), 'k', undefined, device, 1e9);
}
const started = async (cents = 100000) => { const d = new Fake(); await begin(ME, write.startRows('BRL', cents), 'k', d.fetch); return { d, s: await open(d) }; };
const ground = (s: Saver): write.Ground => ({ tables: s.tables, space: ME, today: TODAY, keyOf: (c) => KEYS[c] });
const see = (s: Saver) => realData(s.tables, 'USD').data;
/** The rows as the web has them and as someone who downloads everything has them. */
async function same(d: Fake, s: Saver) { await s.send(); expect(s.status).toEqual({ state: 'saved' }); const plain = (t: Saver['tables']) => Object.fromEntries(Object.entries(t).map(([k, r]) => [k, Object.fromEntries([...r].map(([id, v]) => { const { _deleted, ...x } = v; return [id, x]; }).sort())])); expect(plain((await open(d)).tables)).toEqual(plain(s.tables)); }
const tx = (more: Partial<write.NewTx> = {}): write.NewTx => ({ title: 'Food', cat: 'Market', cents: -5000, date: '2027-01-12', mode: 'once', parts: 2, ...more });
const live = (s: Saver, t = 'transactions') => [...(s.tables[t] ?? new Map())];
const balance = (s: Saver, m: string) => { const x = see(s); return dailyBalance(ledger(x, 'main', TODAY), x.wallets[0].opening, m); };
const CARD = { id: '', name: 'Blue', last4: '1234', brand: 'Visa', color: 'blue', closes: 4, due: 13, limit: 0 };

describe('ids and times', () => {
  it('makes the ids of the phone', () => {
    expect([derivedBy('setting|balanceOffset'), derivedBy('setting|accountCurrency')]).toEqual([SETTING.offset, SETTING.currency]);
    for (const n of ['a', 'txinstance|X|202701', 'é'.repeat(70), 'x'.repeat(119)]) expect(write.derived(n)).toBe(derivedBy(n));
  });
  it('each time is later than all seen before, also with a clock that is behind, but never follows a broken one', () => {
    const c = new Clock('0000000a', () => 1000);
    expect([c.next(), c.next()]).toEqual(['0000000000001000-0000-0000000a', '0000000000001000-0001-0000000a']);
    c.see('0000000000005000-000f-0000000b');
    expect(c.next()).toBe('0000000000005000-0010-0000000a');
    c.see('0009999999999999-0000-0000000b');
    expect(c.next()).toBe('0000000000005000-0011-0000000a');
  });
});
/** The same rule written with Node's own SHA-1. */
function derivedBy(name: string) { const h = createHash('sha1').update(Buffer.concat([Buffer.from('6E9C1B7A4F3D4A219E628D5C0A17B3F4', 'hex'), Buffer.from(name)])).digest().subarray(0, 16); h[6] = (h[6] & 15) | 80; h[8] = (h[8] & 63) | 128; return h.toString('hex').toUpperCase().replace(/^(.{8})(.{4})(.{4})(.{4})/, '$1-$2-$3-$4-'); }

describe('starting', () => {
  it('writes who owns the space, then the currency and the balance, which every month counts for', async () => {
    const { d, s } = await started(-2500);
    expect(d.files.map((f) => f.name)).toEqual([`${ME}.owner.json`, expect.stringMatching(/^login1\.[0-9a-f]{8}\.changes\.0000000001\.jsonl$/)]);
    expect(JSON.parse(d.files[0].body)).toEqual({ account: ME });
    expect(d.files[0].appProperties).toEqual({ space: ME, kind: 'owner', account: ME, from: 'web' });
    expect(d.files[1].body).toContain('"value":-9223372036854775808');
    const r = realData(s.tables, 'USD');
    expect([r.currency, r.currencyKnown, r.data.wallets[0].opening]).toEqual(['BRL', true, -2500]);
    s.apply(write.addTx(ground(s), tx({ date: '2026-03-01' })));
    expect(balance(s, '2027-01')[0]).toBe(-7500);
  });
  it('never starts over data that is already there', async () => {
    for (const p of [{ space: ME, kind: 'changes', device: 'd', seq: '1' }, { space: 'other', kind: 'owner' }, { space: ME, kind: 'owner' }, { space: ME, kind: 'plus' }] as Record<string, string>[]) {
      const d = new Fake(); d.files.push({ id: 'x', name: 'x', appProperties: p, body: '', type: '' });
      await expect(begin(ME, write.startRows('BRL', 1), 'k', d.fetch)).rejects.toMatchObject({ why: 'exists' });
      expect(d.files).toHaveLength(1);
    }
  });
  it('goes on after a start that stopped half way', async () => {
    const d = new Fake(); d.next = [200, 500]; d.next[0] = undefined as never;
    await expect(begin(ME, write.startRows('BRL', 1), 'k', d.fetch)).rejects.toMatchObject({ why: 'network' });
    await begin(ME, write.startRows('BRL', 1), 'k', d.fetch);
    expect(d.files.map((f) => f.appProperties!.kind)).toEqual(['owner', 'changes']);
  });
});

describe('sending', () => {
  it('only adds files, in order, and a second opening has the same rows', async () => {
    const { d, s } = await started();
    s.apply(write.addTx(ground(s), tx())); await s.send();
    s.apply(write.addTx(ground(s), tx({ mode: 'monthly' }))); await same(d, s);
    expect(d.files.filter((f) => f.appProperties!.device === s.device).map((f) => f.appProperties!.seq)).toEqual(['1', '2']);
    expect(new Set(d.seen.map((x) => x.split(' ')[0]))).toEqual(new Set(['GET', 'POST']));
  });
  it('a lost answer does not send the file twice, and a failed one is sent again as it was', async () => {
    const { d, s } = await started(), before = d.files.length;
    s.apply(write.addTx(ground(s), tx())); d.next = ['lost']; await s.send();
    expect(s.status).toEqual({ state: 'stopped', why: 'network' });
    s.apply(write.addTx(ground(s), tx({ title: 'Two' }))); await same(d, s);
    expect(d.files.slice(before).map((f) => f.appProperties!.seq)).toEqual(['1', '2']);
    s.apply(write.addTx(ground(s), tx())); d.next = [401]; await s.send();
    expect([s.status, s.unsent]).toEqual([{ state: 'stopped', why: 'sign_in' }, true]);
    await s.send('new key'); await same(d, s);
  });
  it('stops when a phone replaced the whole copy', async () => {
    const { d, s } = await started();
    d.files.push({ id: 'g', name: 'g', appProperties: { space: ME, kind: 'generation', at: '5', generation: 'G', ready: '1' }, body: '', type: '' });
    s.apply(write.addTx(ground(s), tx())); await s.send();
    expect(s.status).toEqual({ state: 'stopped', why: 'restarted' });
  });
  it('puts at most 500 changes in a file', async () => {
    const { d, s } = await started(), before = d.files.length;
    for (let k = 0; k < 15; k++) s.apply(write.addTx(ground(s), tx({ mode: 'monthly' })));
    await same(d, s);
    expect(d.files.slice(before).map((f) => f.body.split('\n').length)).toEqual([500, 55]);
  });
});

describe('what people do', () => {
  it('a monthly salary: today and 36 months ahead, on a day that exists, and its first month shows once', async () => {
    const { d, s } = await started();
    s.apply(write.addTx(ground(s), tx({ title: 'Pay', cat: 'Salary', cents: 300000, date: '2027-01-31', mode: 'monthly' })));
    const x = see(s);
    expect(x.txs).toHaveLength(37);
    expect(x.txs.filter((t) => t.date.startsWith('2027-02')).map((t) => [t.date, t.repeats, t.every])).toEqual([['2027-02-28', true, 'Every month · day 31']]);
    expect(listed(x, 'main', TODAY).filter((t) => t.date.startsWith('2027-01'))).toHaveLength(1);
    expect([balance(s, '2027-01').at(-1), balance(s, '2027-02').at(-1)]).toEqual([400000, 700000]);
    await same(d, s);
  });
  it('deleting only the first month keeps the others repeating under the next one', async () => {
    const { d, s } = await started();
    s.apply(write.addTx(ground(s), tx({ mode: 'monthly' })));
    const head = live(s).find(([, r]) => r.is_recurring)![0];
    const back = s.apply(write.deleteTxs(ground(s), [head], false));
    const heads = live(s).filter(([, r]) => r.is_recurring);
    expect([live(s).length, heads.length]).toEqual([36, 1]);
    expect(live(s).every(([, r]) => r.parent_transaction_uuid === heads[0][0])).toBe(true);
    expect(see(s).txs.map((t) => t.date).sort()[0]).toBe('2027-02-12');
    await same(d, s);
    s.apply(back);
    expect(live(s).filter(([, r]) => r.is_recurring).map(([id]) => id)).toEqual([head]);
    expect(live(s).every(([, r]) => r.parent_transaction_uuid === head)).toBe(true);
    await same(d, s);
  });
  it('"this and later" stops the repeat, so a phone adds no more months', async () => {
    const { d, s } = await started();
    s.apply(write.addTx(ground(s), tx({ mode: 'monthly' })));
    s.apply(write.deleteTxs(ground(s), see(s).txs.filter((t) => t.date >= '2027-04').map((t) => t.id), true));
    expect([live(s).length, live(s).some(([, r]) => r.is_recurring)]).toEqual([3, false]);
    await same(d, s);
  });
  it('a card changes: only what is different, and new days move the statements that are still open', async () => {
    const { d, s } = await started();
    s.apply(write.addCard(ground(s), CARD));
    const id = live(s, 'credit_cards')[0][0], buy = (more: Partial<write.NewTx>) => s.apply(write.addTx(ground(s), tx({ card: id, ...more })));
    buy({ title: 'Old', date: '2026-12-10' }); // closed on January 4
    buy({ title: 'TV', date: '2027-01-05', mode: 'installments', parts: 2 });
    buy({ title: 'Later', date: '2027-02-08' }); // on March's statement while it closes on day 4
    expect(write.editCard(ground(s), id, CARD)).toEqual([expect.objectContaining({ v: { is_default: false } })]);
    expect(write.editCard(ground(s), id, { ...CARD, main: true, brand: 'Outro' })).toEqual([{ t: 'credit_cards', id, v: { card_brand: 'other' } }]);
    const back = s.apply(write.editCard(ground(s), id, { ...CARD, main: true, closes: 15, due: 22 })), days = () => statements(see(s), TODAY).map((y) => [y.closing, y.due, y.txs.map((t) => t.title).sort().join()]).reverse();
    expect(days()).toEqual([['2027-01-04', '2027-01-13', 'Old'], ['2027-02-15', '2027-02-22', 'Later,TV'], ['2027-03-15', '2027-03-22', 'TV']]);
    expect(see(s).txs.filter((t) => t.title === 'TV').map((t) => t.date)).toEqual(['2027-02-22', '2027-03-22']);
    await same(d, s);
    s.apply(back);
    expect(days()).toEqual([['2027-01-04', '2027-01-13', 'Old'], ['2027-02-04', '2027-02-13', 'TV'], ['2027-03-04', '2027-03-13', 'Later,TV']]);
    await same(d, s);
  });
  it('a deleted card keeps its statements, its name and its wallet, also for who opens it later', async () => {
    const { d, s } = await started();
    s.apply(write.addCard(ground(s), { ...CARD, accounts: '000000=W' }));
    const id = live(s, 'credit_cards')[0][0], look = (x: Saver) => see(x).cards.map((c) => [c.name, c.accounts, c.gone]);
    s.apply(write.addTx(ground(s), tx({ card: id })));
    const back = s.apply(write.deleteCard(id));
    expect([look(s), statements(see(s), TODAY)[0].charged]).toEqual([[['Blue', '000000=W', true]], 5000]);
    await same(d, s);
    expect(look(await open(d))).toEqual(look(s));
    // A change that reaches it does not bring it back.
    s.apply(write.setAccounts(id, null));
    expect(look(s)).toEqual([['Blue', undefined, true]]);
    s.apply(back);
    expect(see(s).cards[0].gone).toBeUndefined();
    await same(d, s);
  });
  it('installments paid early: one payment on the open statement, or outside the card, and back again', async () => {
    const { d, s } = await started();
    s.apply(write.addCard(ground(s), CARD));
    const card = live(s, 'credit_cards')[0][0];
    s.apply(write.addTx(ground(s), tx({ title: 'TV', cents: -9000, date: '2027-01-05', mode: 'installments', parts: 3, card })));
    const last = see(s).txs.filter((t) => t.installment![0] > 1).map((t) => t.id), bills = () => statements(see(s), TODAY).map((y) => [y.due, y.charged]).reverse();
    s.apply(write.payEarly(ground(s), last, TODAY, card, 'Early'));
    expect(bills()).toEqual([['2027-02-13', 9000]]);
    await same(d, s);
    const pay = see(s).txs.find((t) => t.advance)!;
    expect([pay.cents, pay.cat, see(s).early!.map((t) => t.paidBy)]).toEqual([-6000, 'Credit Card', [pay.id, pay.id]]);
    s.apply(write.undoEarly(ground(s), pay.id));
    expect(bills()).toEqual([['2027-02-13', 3000], ['2027-03-13', 3000], ['2027-04-13', 3000]]);
    s.apply(write.payEarly(ground(s), last, TODAY, undefined, 'Early'));
    expect([bills(), ledger(see(s), 'main', TODAY).map((t) => [t.date, t.cents])]).toEqual([[['2027-02-13', 3000]], [[TODAY, -6000], ['2027-02-13', -3000]]]);
    // Never on a statement that is paid already.
    s.apply(write.undoEarly(ground(s), see(s).txs.find((t) => t.advance)!.id));
    s.apply(write.pay(statements(see(s), TODAY).at(-1)!.id, 3000, TODAY));
    s.apply(write.payEarly(ground(s), last, TODAY, card, 'Early'));
    expect(bills()).toEqual([['2027-02-13', 3000], ['2027-03-13', 6000]]);
    await same(d, s);
  });
  it('cancels a purchase with one credit for what is still to be billed, and brings it back', async () => {
    const { d, s } = await started();
    s.apply(write.addCard(ground(s), CARD));
    const card = live(s, 'credit_cards')[0][0], bills = () => statements(see(s), TODAY).map((y) => [y.due, y.total, y.charged]).reverse();
    s.apply(write.addTx(ground(s), tx({ title: 'TV', cents: -9000, date: '2027-01-05', mode: 'installments', parts: 3, card })));
    const was = bills(), ids = see(s).txs.map((t) => t.id);
    s.apply(write.cancelPurchase(ground(s), ids, card, 'Refund'));
    const credit = see(s).txs.find((t) => t.refund)!;
    expect([credit.cents, credit.cat, credit.date, see(s).txs.filter((t) => t.refunded === credit.id).length]).toEqual([9000, 'Credit Card', TODAY, 3]);
    // The credit is larger than its statement, so the rest goes on to the next ones.
    expect(bills()).toEqual([['2027-02-13', -6000, 0], ['2027-03-13', 3000, 0], ['2027-04-13', 3000, 0]]);
    expect(s.tables.transactions.get(credit.id)).toMatchObject({ type: 'income', is_cancellation_refund: true, credit_card_uuid: card });
    expect(write.cancelPurchase(ground(s), ids, card, 'Again')).toEqual([]);
    await same(d, s);
    s.apply(write.undoCancel(ground(s), credit.id));
    expect([bills(), see(s).txs.some((t) => t.refunded || t.refund)]).toEqual([was, false]);
    await same(d, s);
  });
  it('a card purchase in 3 parts: one row in the list, each part on the next statement, odd cents on the first', async () => {
    const { d, s } = await started();
    s.apply(write.addCard(ground(s), CARD));
    const card = live(s, 'credit_cards')[0][0];
    expect(s.tables.credit_cards.get(card)).toMatchObject({ is_default: true, card_brand: 'visa', credit_limit: null });
    s.apply(write.addTx(ground(s), tx({ title: 'TV', cents: -10000, date: '2027-01-05', mode: 'installments', parts: 3, card })));
    const x = see(s), st = statements(x, TODAY);
    expect(st.map((y) => [y.closing, y.due, y.charged]).reverse()).toEqual([['2027-02-04', '2027-02-13', 3334], ['2027-03-04', '2027-03-13', 3333], ['2027-04-04', '2027-04-13', 3333]]);
    expect(listed(x, 'main', TODAY).filter((t) => t.title === 'TV').map((t) => [t.date, t.cents, t.whole])).toEqual([['2027-01-05', -10000, 3]]);
    s.apply(write.pay(st[2].id, 3334, '2027-02-10'));
    expect(statements(see(s), TODAY).at(-1)).toMatchObject({ status: 'Scheduled', paidOn: '2027-02-10' });
    s.apply(write.unpay(st[2].id));
    await same(d, s);
    s.apply(write.deleteTxs(ground(s), see(s).txs.map((t) => t.id), true));
    expect(live(s)).toHaveLength(0);
    await same(d, s);
  });
  it('a purchase on the closing day goes to the next statement, and moving it changes the statement', () => started().then(({ d, s }) => {
    s.apply(write.addCard(ground(s), CARD));
    const card = live(s, 'credit_cards')[0][0];
    s.apply(write.addTx(ground(s), tx({ date: '2027-01-04', card })));
    const id = live(s)[0][0];
    expect(statements(see(s), TODAY)[0].closing).toBe('2027-02-04');
    s.apply(write.editTx(ground(s), id, { date: '2027-01-03', card }));
    expect(statements(see(s), TODAY)[0].closing).toBe('2027-01-04');
    s.apply(write.editTx(ground(s), id, { cents: 700, card: undefined }));
    expect([statements(see(s), TODAY).length, see(s).txs[0]]).toMatchObject([0, { cents: 700, date: '2027-01-03' }]);
    expect(write.editTx(ground(s), id, { title: 'Food', cents: 700, date: '2027-01-03' })).toEqual([]);
    return same(d, s);
  }));
  it('budgets and allocations: one row for each month, a repeat, a change from a month on, an end', async () => {
    const { d, s } = await started();
    s.apply(write.setBudget(ground(s), '2027-01', 200000)); s.apply(write.setBudget(ground(s), '2027-01', 250000));
    expect(live(s, 'budgets')).toEqual([[derivedBy(`budget|${ME}||202701`), expect.objectContaining({ amount: 250000 })]]);
    const at = (m: string, c = 'Market') => see(s).allocations[m]?.[c];
    s.apply(write.setAllocation(ground(s), '2027-03', 'Market', 1, false));
    s.apply(write.setAllocation(ground(s), '2027-01', 'Market', 40000, true));
    expect([at('2027-01'), at('2027-03'), at('2030-01'), at('2030-02'), live(s, 'budget_allocations').length]).toEqual([40000, 40000, 40000, undefined, 37]);
    s.apply(write.setAllocation(ground(s), '2027-02', 'Market', 50000, false));
    s.apply(write.setAllocation(ground(s), '2027-04', 'Market', 60000, true));
    expect([at('2027-01'), at('2027-02'), at('2027-03'), at('2027-04'), at('2027-05')]).toEqual([40000, 50000, 40000, 60000, 60000]);
    const back = s.apply(write.setAllocation(ground(s), '2027-06', 'Market', null, true));
    expect([at('2027-05'), at('2027-06'), live(s, 'budget_allocations').filter(([, r]) => r.is_recurring && !r.parent_allocation_uuid).length]).toEqual([60000, undefined, 0]);
    s.apply(back);
    expect(at('2027-07')).toBe(60000);
    expect(plan(see(s), '2027-01', 'main')).toMatchObject({ budget: 250000, allocated: 40000 });
    await same(d, s);
  });
  it('undo takes everything back, and the phone sees that too', async () => {
    const { d, s } = await started();
    s.apply(write.addTx(ground(s), tx()));
    const was = JSON.stringify(see(s).txs), id = live(s)[0][0];
    for (const c of [write.editTx(ground(s), id, { title: 'X', cents: 9, date: '2027-02-01' }), write.deleteTxs(ground(s), [id], false), write.addTx(ground(s), tx({ mode: 'monthly' })), write.setCategory(ground(s), [id], 'Meals')]) { const back = s.apply(c); expect(JSON.stringify(see(s).txs)).not.toBe(was); s.apply(back); expect(JSON.stringify(see(s).txs)).toBe(was); }
    await same(d, s);
  });
  it('a later change on a phone wins, and the next web change is later than it', async () => {
    const { d, s } = await started();
    s.apply(write.addTx(ground(s), tx())); await s.send();
    const id = live(s)[0][0], soon = `${String(Date.now() + 60000).padStart(16, '0')}-0000-0000000f`;
    d.files.push({ id: 'p', name: 'p', appProperties: { space: ME, kind: 'changes', device: '0000000f', seq: '1' }, type: '', body: JSON.stringify({ t: 'transactions', id, v: { title: 'Phone' }, c: { title: soon }, s: 1 }) });
    const again = await open(d);
    expect(see(again).txs[0].title).toBe('Phone');
    again.apply(write.editTx(ground(again), id, { title: 'Web' })); await same(d, again);
    expect(merge(d.files.filter((f) => f.appProperties!.kind === 'changes').map((f) => f.body)).transactions.get(id)!.title).toBe('Web');
  });
});

describe('data that a phone made', () => {
  const clock = (n: number) => `${String(1_790_000_000_000 + n).padStart(16, '0')}-0000-0000000e`;
  const row = (t: string, id: string, v: Record<string, unknown>, n = 1) => JSON.stringify({ t, id, v, c: Object.fromEntries(Object.keys(v).map((f) => [f, clock(n)])), s: 1 });
  const day = write.dayValue, month = write.monthValue;
  const RULE = '1|GROUP|m1|5,20|20261205||';
  const pay = (id: string, date: string, lane: string, more = {}) => row('transactions', id, { title: 'Pay', category: 'salary', type: 'income', amount: 1000, date: day(date), unadjusted_date: day(date), budget_month_date: month(date.slice(0, 7)), series_period: month(date.slice(0, 7)), is_recurring: false, parent_transaction_uuid: `P-2026-12-${lane}`, repeat_rule: `${RULE}${lane}`, ...more });
  const phone = async () => {
    const d = new Fake();
    d.files.push({ id: 'o', name: 'o', appProperties: { space: ME, kind: 'owner', account: ME }, body: '{}', type: '' });
    d.files.push({ id: 'p1', name: 'p1', appProperties: { space: ME, kind: 'changes', device: '0000000e', seq: '1' }, type: '', createdTime: '2027-01-09T10:00:00Z', body: [
      row('settings', SETTING.offset, { value: 5000 }), row('settings', SETTING.start, { value: month('2026-12') }), row('settings', SETTING.currency, { value: 0x42524c }),
      ...['2026-12', '2027-01', '2027-02', '2027-03'].flatMap((m) => [pay(`P-${m}-5`, `${m}-05`, '5'), pay(`P-${m}-20`, `${m}-20`, '20')]),
      row('wallets', 'W', { name: 'Trip', currency: 'USD', opening_balance_minor: 10000, sort_order: 0, is_archived: false, created_at: 1 }),
      row('wallet_entries', 'WE', { wallet_uuid: 'W', kind: 'expense', amount_minor: 300, date: day('2027-01-02'), title: 'Snack', category: 'meals', created_at: 1 }),
      row('transactions', 'OLD', { title: 'Market', category: 'market', type: 'expense', amount: 700, date: day('2027-01-03'), budget_month_date: month('2027-01') }),
      row('budget_allocations', 'A1', { month_date: month('2027-01'), category_key: 'market', allocated_amount: 100, is_recurring: false, repeat_rule: '1|AG|m1||20270101||' }), row('budget_allocations', 'A2', { month_date: month('2027-02'), category_key: 'market', allocated_amount: 100, is_recurring: false, repeat_rule: '1|AG|m1||20270101||' }),
    ].join('\n') });
    return { d, s: await open(d) };
  };
  it('ends a repeat on two days of the month, and a repeating allocation, like the phone does', async () => {
    const { d, s } = await phone(), later = see(s).txs.filter((t) => t.series === 'GROUP' && t.date >= '2027-01-20').map((t) => t.id);
    expect(later).toHaveLength(5);
    s.apply(write.deleteTxs(ground(s), later, true));
    expect(new Set(live(s).filter(([, r]) => r.repeat_rule).map(([, r]) => r.repeat_rule))).toEqual(new Set(['1|GROUP|m1|5,20|20261205|20270119|5', '1|GROUP|m1|5,20|20261205|20270119|20']));
    s.apply(write.setAllocation(ground(s), '2027-02', 'Market', null, true));
    expect(live(s, 'budget_allocations').map(([id, r]) => [id, r.repeat_rule])).toEqual([['A1', '1|AG|m1||20270101|20270131|']]);
    await same(d, s);
    const raw = d.files.at(-1)!.body.split('\n').map((l) => JSON.parse(l)).find((x) => x.id === later[0]);
    expect(raw.v).toEqual({ parent_transaction_uuid: later[0], repeat_rule: null, _deleted: true });
  });
  it('deleting one day of it keeps the rule, so the phone does not make that day again', async () => {
    const { s } = await phone();
    expect(write.deleteTxs(ground(s), ['P-2027-01-20'], false)).toEqual([{ t: 'transactions', id: 'P-2027-01-20', v: { _deleted: true } }]);
  });
  it('a transfer moves both wallets and is deleted from either side', async () => {
    const { d, s } = await phone(), w = see(s).wallets[1], end = (id: string) => ledger(see(s), id, TODAY).at(-1)!.after, was = [end('main'), end('W')];
    s.apply(write.transfer('BRL', w, true, 5500, 1000, '2027-01-08', () => 2));
    expect([end('main'), end('W')]).toEqual([was[0] - 5500, was[1] + 1000]);
    expect(live(s, 'wallet_entries').at(-1)![1]).toMatchObject({ rate_micros: 5500000, counter_amount_minor: 5500, kind: 'transfer_in' });
    await same(d, s);
    s.apply(write.deleteTxs(ground(s), [live(s, 'wallet_entries').at(-1)![0]], false));
    expect([end('main'), end('W')]).toEqual(was);
    s.apply(write.editTx(ground(s), 'WE', { title: 'Lunch', cents: -500, cat: 'Market' }));
    s.apply(write.addTx(ground(s), { ...tx({ cents: 900, wallet: 'W' }) }));
    expect(end('W')).toBe(was[1] - 200 + 900);
    await same(d, s);
  });
  it('the web never touches a file of the phone, and all it changed can be taken back', async () => {
    const { d, s } = await phone(), files = JSON.stringify(d.files), before = JSON.stringify(see(s));
    s.apply(write.editTx(ground(s), 'OLD', { title: 'X', cents: -9, date: '2027-02-02' }));
    s.apply(write.deleteTxs(ground(s), ['P-2027-01-05'], false));
    s.apply(write.addCard(ground(s), CARD));
    s.apply(write.addTx(ground(s), tx({ mode: 'monthly' }))); s.apply(write.setBudget(ground(s), '2027-01', 5)); s.apply(write.transfer('BRL', see(s).wallets[1], false, 1, 1, '2027-01-08', () => 2));
    await same(d, s);
    expect(JSON.stringify(d.files.slice(0, 2))).toBe(files);
    // A phone changes a row after the web did, and adds a month to the repeat that began here.
    const head = live(s).find(([, r]) => r.is_recurring)![0], soon = (v: Record<string, unknown>, id: string) => JSON.stringify({ t: 'transactions', id, v, c: Object.fromEntries(Object.keys(v).map((f) => [f, `${String(Date.now() + 9e6).padStart(16, '0')}-0000-0000000e`])), s: 1 });
    d.files.push({ id: 'p2', name: 'p2', appProperties: { space: ME, kind: 'changes', device: '0000000e', seq: '2' }, type: '', body: [soon({ amount: 800 }, 'OLD'), soon({ title: 'More', amount: 1, type: 'expense', date: day('2030-05-01'), parent_transaction_uuid: head }, 'TOP')].join('\n') });
    const again = await open(d);
    expect(await again.takeBack()).toBeGreaterThan(40);
    const now = see(again); now.txs.find((t) => t.id === 'OLD')!.cents = -700;
    expect(JSON.parse(JSON.stringify(now))).toEqual(JSON.parse(before));
    expect(again.tables.transactions.get('OLD')!.amount).toBe(800);
    await same(d, again);
    expect(webChanges(await personalBox(ME, '', d.fetch).texts('k'))).toEqual([]);
  });
  it('a phone that repeats what the web wrote, in a whole row, does not make it the phone’s own', () => {
    const c = (n: number, dev: string) => `${String(n).padStart(16, '0')}-0000-${dev}`, P = 'aaaaaaaa', W = 'cccccccc';
    const line = (id: string, v: object, c: object) => JSON.stringify({ t: 'transactions', id, v, c, s: 1 });
    const texts = [
      { web: false, text: line('A', { title: 'Old', amount: 1 }, { title: c(1, P), amount: c(1, P) }) },
      { web: true, text: `${line('A', { title: 'Web' }, { title: c(2, W) })}\n${line('B', { title: 'B', amount: 5 }, { title: c(2, W), amount: c(2, W) })}` },
      // Later the phone changed both amounts, and sent the rows whole.
      { web: false, text: `${line('A', { title: 'Web', amount: 2 }, { title: c(2, W), amount: c(3, P) })}\n${line('B', { title: 'B', amount: 6 }, { title: c(2, W), amount: c(3, P) })}` },
    ];
    expect(webChanges(texts)).toEqual([{ t: 'transactions', id: 'A', v: { title: 'Old' } }, { t: 'transactions', id: 'B', v: { _deleted: true } }]);
  });
});

describe('categories, tags, the balance, a final value and an allocation from a repeat', () => {
  const list = (s: Saver) => realData(s.tables, 'USD').categories, one = (s: Saver, key: string) => list(s).find((c) => c.key === key)!;
  it('a category of the app: only what changed, and back to its first name', async () => {
    const { d, s } = await started();
    const g = ground(s), first = one(s, 'market');
    s.apply(write.saveCategory(g, first, { name: 'Feira', icon: 'Fruit', tint: 2 }, 99));
    expect(live(s, 'categories')[0]).toEqual(['builtin.market', expect.objectContaining({ key: 'market', is_builtin: true, name: 'Feira', name_language: null, icon_asset: 'lucide_iconFruit', color_index: 2 })]);
    expect(one(s, 'market')).toMatchObject({ name: 'Feira', icon: 'Fruit', tint: 2, base: 'Market' });
    s.apply(write.saveCategory(g, one(s, 'market'), { name: 'mARKET', icon: 'Market' }, 99));
    expect(live(s, 'categories')[0][1]).toMatchObject({ name: null, icon_asset: null, color_index: null });
    s.apply(write.hideCategory(g, 'market', true));
    expect(one(s, 'market')).toMatchObject({ name: 'Market', hidden: true });
    await same(d, s);
  });
  it('an own category: made, moved, used and deleted', async () => {
    const { d, s } = await started();
    const g = ground(s), all = list(s);
    s.apply(write.saveCategory(g, undefined, { name: ' Coffee ', icon: 'Coffee' }, 27));
    const [id, row] = live(s, 'categories')[0], key = `custom_${id}`, mine = one(s, key);
    expect([id, row.key, row.name, row.sort_order, row.is_builtin]).toEqual([id.toLowerCase(), key, 'Coffee', 27, false]);
    expect(list(s).at(-1)).toEqual(mine);
    const next = moved(list(s), list(s), key, -1);
    s.apply(write.orderCategories(g, list(s), next));
    expect(list(s).map((c) => c.key)).toEqual([...all.slice(0, -1).map((c) => c.key), key, all.at(-1)!.key]);
    expect(live(s, 'categories')).toHaveLength(2);
    s.apply(write.setAllocation({ ...g, keyOf: () => key }, '2027-01', 'Coffee', 100, false));
    expect(write.deleteCategory(g, key)).toEqual([]);
    s.apply(write.setAllocation({ ...g, keyOf: () => key }, '2027-01', 'Coffee', null, false));
    const back = s.apply(write.deleteCategory(g, key));
    expect(one(s, key)).toBeUndefined();
    await same(d, s);
    s.apply(back);
    expect(one(s, key).name).toBe('Coffee');
  });
  it('tags are kept as the phones keep them, and a name change does not lose them', async () => {
    const { d, s } = await started(), key = (n: string) => list(s).find((c) => c.name === n)?.key;
    expect(SETTING.tags).toBe(derivedBy('setting|allocationTagBook'));
    const tags = putTag([{ id: 'A', name: 'Home', tint: 5, color: PALETTE[5], cats: ['Market', 'Meals'] }], { id: 'B', name: 'Fun', tint: nextTint([]), color: PALETTE[5], cats: ['Meals'] });
    s.apply(write.keepTags(tagText(tags, key)));
    s.apply(write.saveCategory(ground(s), one(s, 'market'), { name: 'Feira', icon: 'Market' }, 0));
    expect(see(s).tags.map((t) => [t.id, t.name, t.color, t.cats])).toEqual([['A', 'Home', '#818CF8', ['Feira']], ['B', 'Fun', '#818CF8', ['Meals']]]);
    expect(JSON.parse(String(s.tables.settings!.get(SETTING.tags)!.value)).categoryTagIds).toEqual({ market: 'A', meals: 'B' });
    await same(d, s);
  });
  it('a corrected balance moves every day and no row', async () => {
    const { d, s } = await started();
    s.apply(write.addTx(ground(s), tx({ date: '2027-01-05' })));
    const back = s.apply(write.adjustBalance(ground(s), 2500));
    expect([balance(s, '2027-01')[0], balance(s, '2027-01')[9]]).toEqual([102500, 97500]);
    await same(d, s);
    s.apply(back);
    expect(balance(s, '2027-01')[9]).toBe(95000);
  });
  it('a typed final value, and back to the rate', async () => {
    const { d, s } = await started();
    s.apply(write.addTx(ground(s), tx({ title: 'Pay', cat: 'Salary', cents: 500000 })));
    const id = live(s)[0][0], row = () => s.tables.transactions!.get(id)!, same2 = () => 0;
    s.apply([{ t: 'transactions', id, v: { fx_currency: 'USD', fx_amount: 100000, fx_entry_rate_micros: 5000000, fx_fee_bps: 20, fx_spread_micros: 100000 } }]);
    s.apply(write.finalValue(ground(s), id, 512345, same2));
    expect(row()).toMatchObject({ amount: 512345, fx_rate_micros: 5123450, fx_is_received: true, fx_locked_at: expect.any(Number) });
    expect(see(s).txs[0]).toMatchObject({ cents: 512345, fx: { typed: true, rate: 5.12345 } });
    s.apply(write.followRate(ground(s), id, 5.5, same2));
    expect(row()).toMatchObject({ amount: Math.round(100000 * 5.4 * 0.998), fx_is_received: false, fx_rate_micros: null, fx_locked_at: null });
    await same(d, s);
  });
  it('a final value of a split income is for the part that stayed, and the parts follow its rate', async () => {
    const { d, s } = await started(), g = ground(s), two = () => 0;
    s.apply(write.addTx(g, tx({ title: 'Pay', cat: 'Salary', cents: 500000 })));
    const id = live(s)[0][0], at = write.dayValue('2027-01-12');
    s.apply([write.change('transactions', id, { fx_currency: 'USD', fx_amount: 100000, fx_entry_rate_micros: 5000000 }), write.make('wallets', 'D', { name: 'Dollars', currency: 'USD', opening_balance_minor: 0 }), write.make('wallets', 'E', { name: 'Euros', currency: 'EUR', opening_balance_minor: 0 }), write.make('wallets', 'B', { name: 'Bank', currency: 'BRL', opening_balance_minor: 0 }),
      // 200 dollars stay dollars, 300 become euros at 6.00 with a fee of 1 euro, 100 go to another bank. 400 stay.
      ...([['D', 20000, 20000, 100000, null], ['E', 24900, 30000, 150000, 6000000], ['B', 50000, 10000, 50000, 1000000]] as const).flatMap(([w, got, from, sent, market]) => [write.make('wallet_entries', `e${w}`, { wallet_uuid: w, kind: 'transfer_in', amount_minor: got, split_source_minor: from, counter_currency: 'BRL', counter_amount_minor: sent, market_rate_micros: market, cost_fixed_fee_minor: w === 'E' ? 100 : 0, transfer_uuid: `t${w}`, split_of_tx_uuid: id, date: at }), write.make('transactions', `l${w}`, { title: w, category: 'transfer', type: 'expense', amount: sent, date: at, wallet_transfer_uuid: `t${w}` })])]);
    expect([write.stayed(g, id), see(s).txs.find((t) => t.id === id)!.sent]).toEqual([40000, 300000]);
    const now = () => [s.tables.transactions.get(id)!.amount, ...['D', 'E', 'B'].map((w) => [s.tables.transactions.get(`l${w}`)!.amount, s.tables.wallet_entries.get(`e${w}`)!.amount_minor, s.tables.wallet_entries.get(`e${w}`)!.counter_amount_minor])];
    s.apply(write.finalValue(g, id, 204000, two, 'BRL'));
    // 400 dollars brought 2,040.00: 5.10 for each. What is left in the main wallet is exactly what was typed.
    expect(now()).toEqual([510000, [102000, 20000, 102000], [153000, 25400, 153000], [51000, 51000, 51000]]);
    expect(see(s).txs.find((t) => t.id === id)).toMatchObject({ cents: 510000, sent: 306000, fx: { typed: true, rate: 5.1 } });
    await same(d, s);
    s.apply(write.followRate(g, id, 5, two, 'BRL'));
    expect(now()).toEqual([500000, [100000, 20000, 100000], [150000, 24900, 150000], [50000, 50000, 50000]]);
    for (const odd of [203333, 199999, 123457]) { s.apply(write.finalValue(g, id, odd, two, 'BRL')); const [whole, ...legs] = now() as [number, ...number[][]]; expect(whole - legs.reduce((a, l) => a + l[0], 0)).toBe(odd); }
  });
  describe('months that lost their repeat', () => {
    const loose = (s: Saver, months: string[], more: Partial<write.NewTx> = {}, day = '12') => months.map((m) => { const c = write.addTx(ground(s), tx({ title: 'Rent', date: `${m}-${day}`, ...more })); s.apply(c); return c.at(-1)!.id; });
    const count = (s: Saver, m: string) => see(s).txs.filter((t) => t.title === 'Rent' && t.date.startsWith(m)).length;
    it('links them, one for each month, and fills the gaps only when it repeats', async () => {
      const { d, s } = await started(), ids = loose(s, ['2026-12', '2027-01', '2027-03']), [twin] = loose(s, ['2027-03'], { title: ' rent ', cents: -6000 });
      loose(s, ['2027-04'], { title: 'Rent', cat: 'Meals' });
      const plan = repairOf(ground(s), ids[0]);
      expect(plan).toMatchObject({ kind: 'link', ids, from: '2026-12', to: '2027-03', extra: 1, overlap: 'none' });
      if (plan?.kind !== 'link') return;
      expect([plan.missing[0], plan.missing[1], plan.missing.at(-1), plan.missing.length]).toEqual(['2027-02', '2027-04', '2030-01', 35]);
      const back = s.apply(link(ground(s), plan, false));
      expect([see(s).txs.length, new Set(ids.map((i) => see(s).txs.find((t) => t.id === i)!.series)).size, see(s).txs.find((t) => t.id === twin)!.series]).toEqual([5, 1, undefined]);
      s.apply(back);
      s.apply(link(ground(s), plan, true));
      expect([count(s, '2027-02'), count(s, '2030-01'), count(s, '2030-02'), s.tables.transactions.get(ids[0])!.is_recurring]).toEqual([1, 1, 0, true]);
      expect(s.tables.transactions.get(write.derived(`txinstance|${ids[0]}|202702`))).toMatchObject({ amount: 5000, parent_transaction_uuid: ids[0] });
      // The second row of March is now an old copy next to a repeat.
      expect(repairOf(ground(s), ids[0])).toMatchObject({ kind: 'copies', ids: [twin] });
      await same(d, s);
    });
    it('offers nothing for what only shares a name', async () => {
      const { s } = await started(), past = loose(s, ['2026-10', '2026-11', '2027-01']), other = loose(s, ['2027-05'], { title: 'Trip' });
      expect([...past, ...other].map((id) => repairOf(ground(s), id))).toEqual([undefined, undefined, undefined, undefined]);
      loose(s, ['2027-02']);
      expect(repairOf(ground(s), past[0])).toMatchObject({ kind: 'link' });
      expect(repairOf({ ...ground(s), may: () => false }, past[0])).toBeUndefined();
    });
    it('asks when another repeat has the months on another day, and never fills a day that is taken', async () => {
      const { s } = await started(), ids = loose(s, ['2027-01', '2027-02']);
      loose(s, ['2027-01'], { mode: 'monthly' }, '25');
      expect(repairOf(ground(s), ids[0])).toMatchObject({ kind: 'link', overlap: 'other' });
    });
    it('deletes the old copies from today on, and keeps the amounts that the person wants', async () => {
      for (const old of [true, false]) {
        const { d, s } = await started(), ids = loose(s, ['2026-12', '2027-01', '2027-02', '2027-03'], {}, '12');
        loose(s, ['2026-12'], { mode: 'monthly', cents: -7000 }, '12');
        s.apply(write.editTx(ground(s), ids[2], { cents: -7000 }));
        const plan = repairOf(ground(s), ids[1]), same2 = repairOf(ground(s), see(s).txs.find((t) => t.repeats)!.id);
        expect(plan).toMatchObject({ kind: 'copies', ids: ids.slice(1), from: '2027-01', to: '2027-03', amounts: [[ids[1], expect.any(String)], [ids[3], expect.any(String)]] });
        expect(same2).toMatchObject({ kind: 'copies', ids: ids.slice(1) });
        if (plan?.kind !== 'copies') return;
        s.apply(dropCopies(ground(s), plan, old));
        const left = see(s).txs.filter((t) => t.title === 'Rent' && t.date >= '2026-12' && t.date < '2027-04').sort((a, b) => a.date.localeCompare(b.date) || a.cents - b.cents).map((t) => [t.date.slice(0, 7), t.cents]);
        expect(left).toEqual([['2026-12', -7000], ['2026-12', -5000], ['2027-01', old ? -5000 : -7000], ['2027-02', -7000], ['2027-03', old ? -5000 : -7000]]);
        await same(d, s);
      }
    });
  });
  it('an allocation follows a repeat, and keeps the months that were planned', async () => {
    const { d, s } = await started(), g = ground(s), months = () => Object.fromEntries(Object.entries(see(s).allocations).filter(([, x]) => 'Market' in x).map(([m, x]) => [m, x.Market]));
    s.apply(write.setAllocation(g, '2027-05', 'Market', 777, false));
    s.apply(write.allocateLike(g, 'Market', like({ unit: 'm', every: 2, days: [5, 20], until: '2027-07-10' }, '2027-01-05', TODAY, 1000)!));
    expect(months()).toEqual({ '2027-01': 2000, '2027-03': 2000, '2027-05': 777, '2027-07': 2000 });
    const rule = live(s, 'budget_allocations').map(([id, r]) => [id, String(r.repeat_rule ?? '').split('|'), r.month_date] as const).filter(([, r]) => r.length > 1);
    expect(rule[0][1].slice(2)).toEqual(['m2', '1', '20270101', '20270731', '2000']);
    expect(rule[0][0]).toBe(derivedBy(`allocrepeat|${rule[0][1][1]}|202701`));
    await same(d, s);
  });
  it('by weeks the amount is for each time; every month without an end needs no rule', () => {
    expect(like({ unit: 'w', every: 1, days: [], until: '2027-02-28' }, '2027-01-04', '2027-01-10', 100)).toMatchObject({ start: '2027-01-04', perTime: 100, months: [{ m: '2027-01', times: 4 }, { m: '2027-02', times: 4 }] });
    const x = like({ unit: 'm', every: 1, days: [31] }, '2026-10-31', TODAY, 100)!;
    expect([x.plain, x.months.length, x.months[0], x.months.at(-1)!.m]).toEqual([true, 37, { m: '2027-01', times: 1 }, '2030-01']);
    expect(like({ unit: 'm', every: 1, days: [1], until: '2026-12-31' }, '2026-10-01', TODAY, 100)).toBeUndefined();
  });
  it('names: two that differ only in an accent are one, also a hidden one', () => {
    const all = [{ name: 'Café', icon: 'Coffee', key: 'custom_a', order: 1, hidden: true }, { name: 'Market', icon: 'Market', key: 'market', order: 0, base: 'Market' }];
    expect([wrongName(all, 'cafe')?.why, wrongName(all, 'market')?.why, wrongName(all, ' ')?.why, wrongName(all, '', all[1]), wrongName(all, 'Cafe', all[0])]).toEqual(['hidden', 'twice', 'empty', undefined, undefined]);
  });
});
