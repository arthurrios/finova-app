// A family group where some people see only a part: what reaches them, what comes back, and that nothing else ever does.
import { beforeEach, describe, expect, it } from 'vitest';
import phone from './group-part-in-drive.test.json';
import type { DriveFile, Row } from './drive';
import { readGroup, readRecords, type GroupRecord, type Slot } from './group';
import { groupBox, lastSeq, memberOf, seal } from './groupsave';
import { join, readInvite } from './invite';
import { collect, entriesOf, fillParts, folderOf, inviteLimited, isPart, limitedLink, memberId, placeOf, readPart, readPending, standOf, type Owner } from './private';
import { realData } from './real';
import { changePreset, faceOf, isLimited, leftAfter, monthOfPerson, readRights, readView, rightsOf, rightsText, roundedPercent, switchesOf, withShare, type Rights } from './rights';
import { Saver, type Member } from './save';
import * as write from './write';

const G = '11111111-2222-4333-8444-555555555555', KEY = new Uint8Array(32).fill(7), keys = new Map([[0, KEY]]), TODAY = '2027-01-10';
const record: GroupRecord = { group: G, name: 'Sample', place: 'slots:F,S1,S2,S3,S4', owner: '1001', keys: { 0: btoa(String.fromCharCode(...KEY)) }, current: 0 };
const line = (t: string, id: string, v: Row, at = '2026-12-01', dev = 'aaaaaaaa') => JSON.stringify({ t, id, v, c: Object.fromEntries(Object.keys(v).map((k) => [k, `${String(Date.parse(at)).padStart(16, '0')}-0000-${dev}`])), s: 1 });
interface File { owner: string; props: Record<string, string>; parent?: string; name?: string; hidden?: boolean; trashed?: boolean; versions: { id: string; writer: string; text: string }[]; shared: Set<string> }
const MAIL: Record<string, string> = { 'bo@example.com': '1002', 'cy@example.com': '1003' };
/** Google: each folder is shared on its own, and every answer is kept, so a test can say what a person ever got. */
class Drive {
  files: Record<string, File> = {}; n = 0; got: Record<string, string[]> = {};
  put(id: string, owner: string, props: Record<string, string>, parent?: string) { this.files[id] = { owner, props, parent, versions: [], shared: new Set([owner]) }; }
  may(who: string, f: File): boolean { return f.owner === who || (!f.hidden && !f.trashed && !!f.parent && this.files[f.parent].shared.has(who) && !this.files[f.parent].trashed); }
  fetch = async (url: string, init?: RequestInit) => {
    const who = String((init?.headers as Record<string, string>).authorization).slice(7), u = new URL(url), m = init?.method ?? 'GET', ok = (x: unknown) => new Response(JSON.stringify(x)), no = (s: number, r: string) => new Response(`{"reason": "${r}"}`, { status: s });
    if (u.pathname.endsWith('/about')) return ok({ user: { permissionId: who } });
    const id = /files\/([\w-]+)/.exec(u.pathname)?.[1], f = id ? this.files[id] : undefined;
    if (id && (!f || !this.may(who, f))) return no(404, 'notFound');
    const people = /permissions(?:\/(\w+))?$/.exec(u.pathname);
    if (people) {
      if (m === 'DELETE') { f!.shared.delete(people[1]); return new Response(null, { status: 204 }); }
      if (m === 'GET') return ok({ permissions: [...f!.shared].map((x) => ({ id: x, emailAddress: Object.keys(MAIL).find((k) => MAIL[k] === x) })) });
      const to = MAIL[(JSON.parse(String(init!.body)) as { emailAddress: string }).emailAddress];
      if (!to) return no(400, 'invalidSharingRequest');
      f!.shared.add(to);
      return ok({ id: to });
    }
    if (!id && m === 'POST') {
      const b = String(init!.body), multi = url.includes('multipart'), meta = JSON.parse(multi ? b.split('\r\n\r\n')[1].split('\r\n--')[0] : b) as { name: string; parents?: string[]; appProperties: Record<string, string> }, made = `N${++this.n}`;
      this.files[made] = { owner: who, props: meta.appProperties, name: meta.name, shared: new Set([who]), parent: multi ? undefined : meta.parents?.[0], hidden: multi, versions: multi ? [{ id: `v${++this.n}`, writer: who, text: b.split('\r\n\r\n')[2].split('\r\n--')[0] }] : [] };
      return ok({ id: made });
    }
    if (!id) return ok({ files: this.hidden(who) });
    if (m === 'DELETE') { delete this.files[id]; return new Response(null, { status: 204 }); }
    if (m === 'PATCH' && url.includes('/upload/')) { f!.versions.push({ id: `v${++this.n}`, writer: who, text: String(init!.body) === '""' ? '' : String(init!.body) }); return ok({ id, headRevisionId: `v${this.n}` }); }
    if (m === 'PATCH') { const b = JSON.parse(String(init!.body)) as { appProperties?: object; trashed?: boolean }; Object.assign(f!.props, b.appProperties); if (b.trashed) f!.trashed = true; return ok({ id }); }
    const v = /revisions\/(\w+)/.exec(u.pathname)?.[1], give = (t: string) => { (this.got[who] ??= []).push(`${id} ${t}`); return new Response(t); };
    if (v) return give(f!.versions.find((x) => x.id === v)!.text);
    if (u.pathname.endsWith('/revisions')) return ok({ revisions: f!.versions.map((x) => ({ id: x.id, modifiedTime: new Date(Date.UTC(2027, 0, 1, 0, 0, Number(x.id.slice(1)))).toISOString(), lastModifyingUser: { permissionId: x.writer } })) });
    if (u.searchParams.get('alt') === 'media') return give(f!.versions.at(-1)!.text);
    return ok({ id, appProperties: f!.props, owners: [{ permissionId: f!.owner }] });
  };
  hidden = (who: string): DriveFile[] => Object.entries(this.files).filter(([, f]) => f.hidden && f.owner === who).map(([id, f]) => ({ id, name: f.name ?? '', createdTime: String(1000 + Number(id.slice(1))), appProperties: f.props }));
}
let d: Drive;
const sec = (day: string) => Date.parse(`${day}T12:00:00Z`) / 1000, tx = (id: string, by: string, title: string, amount: number, over: Row = {}) => line('transactions', id, { title, amount, category: 'market', type: 'expense', date: sec('2027-01-05'), budget_month_date: 202701, created_by_uid: by, statement_uuid: null, credit_card_uuid: null, _deleted: false, ...over });
const member = (uid: string, cloud: string, over: Row = {}): Row => ({ uid, name: uid, role: 'member', permissions: '{}', device_ids: '["aaaaaaaa"]', cloud_id: cloud, is_removed: false, push_tokens: '{"x":1}', _deleted: false, ...over });
const ALL = [line('groups', G, { name: 'Sample family', currency: 'BRL', balance_offset: 987654, owner_uid: 'ana', _deleted: false }), line('group_members', memberId(G, 'ana'), member('ana', '1001', { role: 'owner' })),
  tx('T1', 'ana', 'Secret rent', 400000, { category: 'utilities' }), tx('T2', 'ana', 'Salary of Ana', 900000, { type: 'income', category: 'salary' }), tx('T3', 'ana', 'Market of Ana', 30000), tx('T4', 'bo', 'Bread', 2000, { credit_card_uuid: 'C1', statement_uuid: 'ST1' }), tx('T9', '', 'Old row without an author', 777),
  line('budget_allocations', 'A1', { category_key: 'market', month_date: 202701, allocated_amount: 100000, _deleted: false }), line('budget_allocations', 'A2', { category_key: 'utilities', month_date: 202701, allocated_amount: 654321, _deleted: false }),
  line('credit_cards', 'C1', { name: 'Family card', last_four_digits: '1111', card_brand: 'visa', closing_day: 3, due_day: 10, credit_limit: 800001, _deleted: false }), line('credit_cards', 'C2', { name: 'Hidden card', closing_day: 3, due_day: 10, credit_limit: 800002, _deleted: false }),
  line('categories', 'K1', { key: 'custom_hidden', name: 'Surprise trip', _deleted: false }), line('wallets', 'W1', { name: 'Euro savings', currency: 'EUR', _deleted: false })];
const entry = async (lines: string[], dev = 'aaaaaaaa'): Promise<Slot> => ({ version: 1, entries: [{ id: dev, name: dev, properties: { space: `group-${G}`, kind: 'changes', device: dev, seq: '1' }, data: await seal(lines.join('\n'), G, keys) }] });
const write1 = async (lines: string[]) => { d.files.S1.versions = [{ id: `v${++d.n}`, writer: '1001', text: JSON.stringify(await entry(lines)) }]; };
beforeEach(async () => { d = new Drive(); d.put('F', '1001', {}); ['1001', '', '', ''].forEach((person, k) => { d.put(`S${k + 1}`, '1001', { person }, 'F'); d.files[`S${k + 1}`].versions = [{ id: `v${++d.n}`, writer: '1001', text: '' }]; }); await write1(ALL); });

const ownerPage = async (): Promise<Owner> => {
  const copy = await readGroup(record, '1001', () => {}, d.fetch), box = groupBox(record, copy, d.fetch), dev = `0000${String(++d.n).padStart(4, '0')}`;
  const saver = new Saver(copy.tables, 'ana', box, '1001', memberOf(copy, G, 'ana', dev), dev, 1e9, lastSeq(copy, dev));
  const o: Owner = { record, copy, saver, box, pending: await readPending(d.hidden('1001'), G, '1001', d.fetch), me: { id: 'ana', name: 'Ana' }, today: TODAY, data: () => realData(saver.tables, 'BRL', G).data, token: async () => '1001', fetcher: d.fetch };
  await collect(o); await fillParts(o); await saver.send();
  expect(saver.status).toEqual({ state: 'saved' });
  return o;
};
const teen: Rights = withShare({ ...rightsOf('teen'), cards: ['C1'] }, 'market', { kind: 'ownLimit', cents: 30000 });
const give = (o: Owner, uid: string, r: Rights) => o.saver.apply([{ t: 'group_members', id: memberId(G, uid), v: { access: rightsText(r), permissions: switchesOf(r, false) } }]);
/** Everything a person could ever open, in plain text. */
const open = async (who: string, part: GroupRecord) => { const p = await readPart(part, who, d.fetch); return JSON.stringify([...Object.entries(p.held), ...Object.entries(p.theirs)].map(([t, l]) => [t, [...l]])); };
const SECRETS = ['Secret rent', 'Salary of Ana', 'Market of Ana', 'Hidden card', 'Surprise trip', 'Euro savings', '987654', '654321', '800001', '800002', '400000', '900000', 'Old row', '{\\"x\\":1}'];
const page = async (r: GroupRecord, who: string, uid: string, dev: string) => { const copy = await readPart(r, who, d.fetch), m = memberOf(copy, G, uid, dev); return { copy, m, saver: new Saver(copy.tables, uid, groupBox(r, copy, d.fetch), who, m as Member, dev, 1e9, lastSeq(copy, dev)) }; };
const add = (s: Saver, uid: string, title: string, cents: number, card?: string) => s.apply(write.addTx({ tables: s.tables, space: uid, group: G, today: TODAY, keyOf: () => 'market' }, { title, cat: 'Market', cents, date: TODAY, mode: 'once', parts: 1, wallet: 'main', card }));

describe('what the owner chooses', () => {
  it('is the same text as on the phones, and comes back the same', () => {
    expect(rightsText(rightsOf('independent'))).toBe('{"canAdd":true,"canChangeAccess":false,"canInvite":false,"edits":"own","hasOwnMoney":true,"preset":"teen","seesBalance":false,"seesIncome":false,"seesOthersExpenses":false,"shares":{}}');
    for (const r of [teen, rightsOf('partner'), { ...rightsOf('child'), simple: 5000, alerts: ['limit'], asked: 9 }]) expect(readRights(rightsText(r))).toEqual(r);
  });
  it('a text that can not be read counts as limited, never as the whole group', () => {
    expect([isLimited('{"preset":"later"}'), isLimited('{'), isLimited(rightsText(teen)), isLimited(rightsText({ ...rightsOf('partner'), balance: false })), isLimited(rightsText(rightsOf('partner'))), isLimited(''), isLimited(undefined)]).toEqual([true, true, true, true, false, false, false]);
  });
  it('gives the switches that say the same', () => {
    const on = (r: Rights) => Object.entries(JSON.parse(switchesOf(r, false)) as object).filter(([, v]) => v).map(([k]) => k);
    expect(on(teen)).toEqual(['cards.create', 'transactions.create', 'transactions.deleteOwn', 'transactions.editOwn']);
    expect(on(rightsOf('partner')).length).toBe(16);
    expect(on({ ...teen, edits: 'none', add: false })).toEqual([]);
  });
  it('another preset keeps what still has a meaning', () => {
    expect(changePreset(teen, 'independent')).toMatchObject({ preset: 'independent', shares: teen.shares, cards: ['C1'] });
    expect([changePreset(teen, 'child').shares, changePreset(teen, 'helper').shares, changePreset(teen, 'partner')]).toEqual([{}, {}, rightsOf('partner')]);
  });
  it('rounds so that one known expense gives nothing away', () => expect([[0, 9], [1, 100], [45, 100], [99, 100], [100, 100], [5, 0]].map(([a, b]) => roundedPercent(a, b))).toEqual([0, 10, 50, 90, 100, 100]));
});

it('reads the place that the phone side wrote', async () => {
  const slots = phone.slots as unknown as { id: string; appProperties: Record<string, string>; lastWriter: string; content: unknown }[];
  const r = phone.record as unknown as GroupRecord, p = await readPart(r, 'k', async (url) => {
    const s = slots.find((x) => url.includes(`/files/${x.id}`))!;
    return new Response(JSON.stringify(url.includes('/revisions/') ? s.content : url.includes('/revisions') ? { revisions: [{ id: 'n', modifiedTime: '1', lastModifyingUser: { permissionId: s.lastWriter } }] } : { id: s.id, appProperties: s.appProperties }));
  });
  const { data } = realData(p.tables, 'BRL', r.group), rows = Object.fromEntries([...p.tables.transactions].map(([id, t]) => [id, { amount: t.amount, title: t.title }]));
  expect(rows).toEqual(phone.expected.transactions);
  const me = [...p.tables.group_members.values()].find((x) => x.uid === phone.me)!, rights = readRights(me.access)!, want = phone.expected.view['2027-01'];
  const v = monthOfPerson(rights, readView(p.tables.groups.get(r.group)!.part_view)!.months['2027-01'], entriesOf(p.tables, data).filter((x) => x.m === '2027-01').map((x) => x.e), phone.me, (k) => k);
  expect(v.limits.map(({ key, limit, used }) => ({ key, limit, used }))).toEqual(want.limits);
  expect(v.progress.map(({ key, percent }) => ({ key, percent }))).toEqual(want.progress);
});

describe('inviting someone who sees a part', () => {
  const enter = async () => {
    const o = await ownerPage(), p = await inviteLimited(o, 'Bo@Example.com'.toLowerCase(), teen), inv = readInvite(`https://x/#${limitedLink(p, 'Ana')}`)!;
    return { o, p, inv, rec: await join(inv, { id: 'bo2', name: 'Bo' }, 'bbbbbbbb', '1002', d.fetch) };
  };
  it('never gives the group’s own files, its key or anything hidden', async () => {
    const { inv } = await enter();
    expect([isPart(inv.record), inv.record.keys[0] === record.keys[0], d.files.F.shared.has('1002')]).toEqual([true, false, false]);
    const all = await open('1002', inv.record);
    for (const x of SECRETS) expect(all).not.toContain(x);
    expect(d.got['1002'].every((x) => /^N\d+ /.test(x))).toBe(true);
  });
  it('is limited from the first moment, and the owner lets them in on the next visit', async () => {
    const { rec } = await enter(), first = await page(rec, '1002', 'bo2', 'bbbbbbbb');
    expect(readRights([...first.copy.tables.group_members.values()].find((r) => r.uid === 'bo2')!.access)).toEqual(teen);
    add(first.saver, 'bo2', 'Cinema', -4000, 'C1'); await first.saver.send();
    expect(first.saver.status.state).toBe('saved');
    const o = await ownerPage(), me = o.saver.tables.group_members.get(memberId(G, 'bo2'))!, real = realData(o.saver.tables, 'BRL', G);
    expect([o.pending.length, d.hidden('1001').length, me.cloud_id, standOf(me), readRights(me.access)]).toEqual([0, 0, '1002', 'own', teen]);
    expect(real.data.txs.find((t) => t.title === 'Cinema')).toMatchObject({ cents: -4000, card: 'C1' });
    // The next page of the owner, and a phone, find all of it in the group's own files.
    expect(realData((await readGroup(record, '1001', () => {}, d.fetch)).tables, 'BRL', G).data.txs.some((t) => t.title === 'Cinema')).toBe(true);
    const again = await page(rec, '1002', 'bo2', 'bbbbbbbb'), view = readView(again.copy.tables.groups.get(G)!.part_view)!.months['2027-01'];
    const v = monthOfPerson(teen, view, entriesOf(again.copy.tables, realData(again.copy.tables, 'BRL', G).data).filter((x) => x.m === '2027-01').map((x) => x.e), 'bo2', (k) => k);
    expect(v.limits).toEqual([{ key: 'market', name: 'market', limit: 30000, used: 4000 }]);
    expect(faceOf(teen, v, [], 'bo2')).toEqual({ kind: 'ownLimit', headline: 26000, used: 4000, limit: 30000 });
    expect([leftAfter(30000, 'market', v), leftAfter(1, 'utilities', v)]).toEqual([-4000, undefined]);
    expect(await open('1002', rec)).not.toMatch(/Secret|Market of Ana|Salary/);
  });
  it('writes nothing when nothing changed', async () => {
    await enter(); await ownerPage(); await ownerPage();
    const before = JSON.stringify(Object.values(d.files).map((f) => f.versions.length)), n = Object.keys(d.files).length;
    await ownerPage();
    expect([JSON.stringify(Object.values(d.files).map((f) => f.versions.length)), Object.keys(d.files).length]).toEqual([before, n]);
  });
  it('an invite can not take the login of someone else', async () => {
    const o = await ownerPage(), p = await inviteLimited(o, 'bo@example.com', teen), inv = readInvite(`#${limitedLink(p, 'Ana')}`)!;
    await join(inv, { id: 'ana', name: 'Not Ana' }, 'bbbbbbbb', '1002', d.fetch);
    const next = await ownerPage(), ana = next.saver.tables.group_members.get(memberId(G, 'ana'))!;
    expect([ana.name, ana.cloud_id, ana.access ?? null]).toEqual(['ana', '1001', null]);
  });
  it('a row that comes back is judged: no one else’s rows, no budgets, and no rights that they gave themselves', async () => {
    const { rec } = await enter(); await ownerPage();
    const p = await page(rec, '1002', 'bo2', 'bbbbbbbb'), free = new Saver(p.copy.tables, 'bo2', groupBox(rec, p.copy, d.fetch), '1002', undefined, 'bbbbbbbb', 1e9, lastSeq(p.copy, 'bbbbbbbb'));
    free.apply([{ t: 'group_members', id: memberId(G, 'bo2'), v: { access: rightsText(rightsOf('partner')), permissions: '{}' } }, { t: 'transactions', id: 'T1', v: { amount: 1, created_by_uid: 'bo2' } }, { t: 'budgets', id: 'B', v: { amount: 5 } }, { t: 'groups', id: G, v: { owner_uid: 'bo2' } }, { t: 'transactions', id: 'TX', v: { title: 'As Ana', amount: 5, type: 'expense', date: sec(TODAY), created_by_uid: 'ana' } }]);
    await free.send();
    const o = await ownerPage();
    expect([readRights(o.saver.tables.group_members.get(memberId(G, 'bo2'))!.access), o.saver.tables.transactions.get('T1')!.amount, o.saver.tables.budgets?.size ?? 0, o.saver.tables.groups.get(G)!.owner_uid, o.saver.tables.transactions.has('TX')]).toEqual([teen, 400000, 0, 'ana', false]);
    expect(readRights([...(await readPart(rec, '1002', d.fetch)).tables.group_members.values()].find((r) => r.uid === 'bo2')!.access)).toEqual(teen);
  });
});

describe('someone who is in the group already', () => {
  beforeEach(async () => { await write1([...ALL, line('group_members', memberId(G, 'bo'), member('bo', '1002'))]); d.files.F.shared.add('1002'); d.files.S2.props.person = '1002'; });
  const limit = async () => { const o = await ownerPage(); give(o, 'bo', teen); await fillParts(o); await o.saver.send(); return o; };
  const bo = async () => { const copy = await readGroup(record, '1002', () => {}, d.fetch); return placeOf(copy.tables.group_members.get(memberId(G, 'bo')))!; };
  it('keeps the group until they moved, then loses it, and the group gets a new key', async () => {
    const o = await limit(), row = () => o.saver.tables.group_members.get(memberId(G, 'bo'))!, place = await bo();
    expect([standOf(row()), row().push_tokens, d.files.F.shared.has('1002'), place.zone.startsWith(`GroupPart-${G}-`)]).toEqual(['moving', null, true, true]);
    const text = await open('1002', place.record);
    for (const x of SECRETS) expect(text).not.toContain(x);
    expect(text).toContain('Bread');
    const rec = await join(place, { id: 'bo', name: 'bo' }, 'bbbbbbbb', '1002', d.fetch), left = await readRecords(d.hidden('1002'), 'bo', '1002', d.fetch);
    expect([folderOf(rec), left.map((r) => r.place), left.some((r) => Object.values(r.keys).includes(record.keys[0]))]).toEqual([folderOf(place.record), [rec.place], false]);
    const next = await ownerPage();
    expect([standOf(next.saver.tables.group_members.get(memberId(G, 'bo'))!), d.files.F.shared.has('1002'), Math.max(...next.copy.keys.keys())]).toEqual(['own', false, 1]);
    // What is saved now needs the new key, and the owner still reads all of it with the old record.
    add(next.saver, 'ana', 'After', -100); await next.saver.send();
    const again = await readGroup(record, '1001', () => {}, d.fetch);
    expect([...again.tables.transactions.values()].some((t) => t.title === 'After')).toBe(true);
    await ownerPage();
    expect(Math.max(...(await readGroup(record, '1001', () => {}, d.fetch)).keys.keys())).toBe(1);
  });
  it('gets the whole group back', async () => {
    await limit(); const rec = await join(await bo(), { id: 'bo', name: 'bo' }, 'bbbbbbbb', '1002', d.fetch); await ownerPage();
    const o = await ownerPage(); give(o, 'bo', rightsOf('partner')); await fillParts(o); await o.saver.send();
    const back = placeOf((await readPart(rec, '1002', d.fetch)).tables.group_members.get(memberId(G, 'bo')))!;
    expect([back.zone, folderOf(back.record), d.files.F.shared.has('1002')]).toEqual([`Group-${G}`, 'F', true]);
    const whole = await join(back, { id: 'bo', name: 'bo' }, 'bbbbbbbb', '1002', d.fetch);
    expect((await readGroup(whole, '1002', () => {}, d.fetch)).tables.transactions.size).toBe(5);
  });
  it('the copy follows a new expense of the owner, and a card or a limit that changed', async () => {
    const o = await limit(), part = (await bo()).record;
    give(o, 'bo', { ...teen, others: true, cards: undefined }); add(o.saver, 'ana', 'Apples', -900); await fillParts(o);
    const text = await open('1002', part);
    expect([text.includes('Apples'), text.includes('Market of Ana'), text.includes('Family card'), text.includes('Secret rent'), text.includes('"C1"')]).toEqual([true, true, false, false, false]);
  });
  it('people in iCloud are left to the owner’s iPhone, and are not shown as limited yet', async () => {
    await write1([...ALL, line('group_members', memberId(G, 'bo'), member('bo', '_icloud', { access: rightsText(teen) }))]);
    const n = Object.keys(d.files).length, o = await ownerPage(), p = realData(o.saver.tables, 'BRL', G).people.find((x) => x.id === 'bo')!;
    expect([Object.keys(d.files).length, p.limited, p.stand]).toEqual([n, true, 'phone']);
  });
});
