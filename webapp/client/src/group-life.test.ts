// A family group from its first minute to its last, and the money that moves between it and Personal, with a made-up Google Drive.
import { beforeEach, expect, it } from 'vitest';
import { readGroup, type GroupRecord } from './group';
import { groupBox, lastSeq, memberOf } from './groupsave';
import { closeOut, deleteGroup, fromICloud, leaveGroup, letBack, makeGroup, outRow, ownLink, sendOut } from './group-life';
import { answer, ask, edit, incoming, move, moved, personalRow, questions, refusals, refuse, remove, settle } from './family-money';
import { put } from './beside';
import { invite, join, readInvite } from './invite';
import { folderOf, memberId, type Owner } from './private';
import { realData } from './real';
import { Saver } from './save';
import { Drive } from './testdrive';
import type { Tables } from './drive';
import type { Change } from './write';

const TODAY = '2027-01-10', ana = { id: 'ana', name: 'Ana' }, bo = { id: 'bo', name: 'Bo' };
let d: Drive;
beforeEach(() => { d = new Drive(); });
const open = async (r: GroupRecord, who: string, uid: string, dev: string) => { const copy = await readGroup(r, who, () => {}, d.fetch), box = groupBox(r, copy, d.fetch), m = memberOf(copy, r.group, uid, dev); return { copy, box, m, saver: new Saver(copy.tables, uid, box, who, m, dev, 1e9, lastSeq(copy, dev)) }; };
const owner = async (r: GroupRecord): Promise<Owner> => { const { copy, box, saver } = await open(r, '1001', 'ana', 'aaaa0001'); return { record: r, copy, saver, box, pending: [], me: ana, today: TODAY, data: () => realData(saver.tables, 'BRL', r.group).data, token: async () => '1001', fetcher: d.fetch }; };
const home = async () => { const r = await makeGroup('  Our home ', 'BRL', ana, 'aaaa0001', '1001', d.fetch); return r; };
const letIn = async (r: GroupRecord, o: Owner) => { const text = await invite(r, o.copy, 'bo@example.com', 'Ana', '1001', d.fetch, (cloud) => letBack(o.saver, cloud)); if (o.saver.unsent) await o.saver.send(); return join(readInvite(`https://nituva.com/join#${text}`)!, bo, 'bbbb0001', '1002', d.fetch); };
const store = () => { const m = new Map<string, string>(); return { get: (k: string) => m.get(k) ?? null, set: (k: string, v: string) => void m.set(k, v) }; };
/** Personal of someone, as far as money goes. */
const into = (t: Tables, rows: Change[]) => { for (const c of rows) { const m = (t[c.t] ??= new Map()); if (c.v._deleted) m.delete(c.id); else m.set(c.id, { ...m.get(c.id), ...c.v }); } };

it('makes a group that its owner and an invited person can open', async () => {
  const r = await home(), o = await owner(r), x = realData(o.saver.tables, 'BRL', r.group);
  expect([x.groupName, x.currency, x.people.map((p) => [p.id, p.owner, p.decides])]).toEqual(['Our home', 'BRL', [['ana', true, true]]]);
  expect(d.files[folderOf(r)].name).toBe('Nituva – Our home');
  expect(Object.values(d.files).filter((f) => f.parent === folderOf(r)).map((f) => f.props.nituvaSlot)).toEqual(['1', '2', '3', '4', '5', '6']);
  const his = await letIn(r, o), b = await open(his, '1002', 'bo', 'bbbb0001');
  expect([his.name, b.m?.may('transactions', 'create', 'bo')]).toEqual(['Our home', true]);
  expect(fromICloud(o.saver.tables, r.group)).toBe(false);
  expect(readInvite(ownLink(r, o.copy, 'Ana'))?.record.keys).toEqual(r.keys);
});
it('leaves nothing behind when a group can not be made', async () => {
  const real = d.fetch; let n = 0;
  d.fetch = async (u, i) => (i?.method === 'PATCH' && u.includes('/upload/') && ++n === 4 ? new Response('{}', { status: 500 }) : real(u, i));
  await expect(home()).rejects.toThrow();
  d.fetch = real;
  expect(Object.values(d.files).filter((f) => !f.parent && !f.trashed)).toEqual([]);
});
it('closes the group for someone who leaves, and lets them in again with a new invite', async () => {
  const r = await home(), o = await owner(r), his = await letIn(r, o), b = await open(his, '1002', 'bo', 'bbbb0001');
  await leaveGroup(his, 'bo', b.saver, '1002', d.fetch);
  await expect(readGroup(his, '1002', () => {}, d.fetch)).rejects.toBeTruthy();
  expect(d.hidden('1002')).toEqual([]);
  const o2 = await owner(r);
  expect(realData(o2.saver.tables, 'BRL', r.group).people.find((p) => p.id === 'bo')?.gone).toBe(true);
  const again = await open(await letIn(r, o2), '1002', 'bo', 'bbbb0001');
  expect(again.m?.may('transactions', 'create', 'bo')).toBe(true);
  // The owner can not leave.
  await expect(leaveGroup(r, 'ana', o2.saver, '1001', d.fetch)).rejects.toMatchObject({ why: 'owner' });
});
it('takes the files and the key from someone who was removed, once', async () => {
  const r = await home(), o = await owner(r), his = await letIn(r, o), o2 = await owner(r), kept = store();
  await sendOut(o2.saver, outRow(r.group, 'bo'), '1001');
  await closeOut(o2, kept);
  await expect(readGroup(his, '1002', () => {}, d.fetch)).rejects.toBeTruthy();
  const keys = [...o2.copy.keys.keys()];
  expect(Math.max(...keys)).toBe(1);
  await closeOut(o2, kept);
  expect([...o2.copy.keys.keys()]).toEqual(keys);
  expect(o2.saver.tables.group_members?.get(memberId(r.group, 'bo'))?.is_removed).toBe(true);
  // Back in and removed again somewhere else, while this page was closed.
  const o3 = await owner(r);
  await letIn({ ...r, keys: Object.fromEntries([...o3.copy.keys].map(([n, k]) => [n, btoa(String.fromCharCode(...k))])), current: 1 }, o3);
  const o4 = await owner(r);
  await sendOut(o4.saver, outRow(r.group, 'bo'), '1001');
  expect(d.files[folderOf(r)].shared.has('1002')).toBe(true);
  await closeOut(await owner(r), kept);
  expect(d.files[folderOf(r)].shared.has('1002')).toBe(false);
});
it('deletes the group for everyone', async () => {
  const r = await home(), o = await owner(r), his = await letIn(r, o);
  await deleteGroup(await owner(r));
  expect([d.files[folderOf(r)].trashed, d.hidden('1001')]).toEqual([true, []]);
  await expect(readGroup(his, '1002', () => {}, d.fetch)).rejects.toBeTruthy();
});
it('moves money both ways, with questions and answers, and keeps the two sides the same', async () => {
  const r = await home(), o = await owner(r), his = await letIn(r, o), g = { id: r.group, name: 'Our home' }, mineP: Tables = {}, hisP: Tables = {}, id = (n: number) => `0000000${n}-0000-4000-8000-000000000000`;
  let a = await open(r, '1001', 'ana', 'aaaa0001'), b = await open(his, '1002', 'bo', 'bbbb0001');
  const sync = async () => { for (const x of [a, b]) if (x.saver.unsent) { await x.saver.send(); expect(x.saver.status.state).toBe('saved'); } a = await open(r, '1001', 'ana', 'aaaa0001'); b = await open(his, '1002', 'bo', 'bbbb0001'); };
  // Bo puts money in.
  const give = move(id(1), { give: true }, 'bo', g, 'Bo', 5000, TODAY, 'Rent');
  put(b.saver, give.group); into(hisP, give.personal); await sync();
  expect(moved(a.saver.tables, g.id).map((m) => [m.cents, m.maker, m.link.from])).toEqual([[5000, 'bo', 'bo']]);
  expect([hisP.transactions!.get(personalRow(id(1)))!.type, a.saver.tables.transactions!.values().next().value!.type]).toEqual(['expense', 'income']);
  // Another amount in the group reaches Personal.
  put(a.saver, edit(moved(a.saver.tables, g.id)[0].link, 6000, TODAY, 'Rent', undefined).group); await sync();
  into(hisP, settle(b.saver.tables, g.id, 'bo', hisP, false, () => false).personal);
  expect(hisP.transactions!.get(personalRow(id(1)))!.amount).toBe(6000);
  // Bo asks, Ana says no to one and yes to the other.
  put(b.saver, ask(b.saver.tables, g.id, 'bo', id(2), 1000, TODAY, 'Bus', []));
  put(b.saver, ask(b.saver.tables, g.id, 'bo', id(3), 2000, TODAY, undefined, [])); await sync();
  expect(realData(a.saver.tables, 'BRL', g.id).asks.map((x) => x.cents).sort()).toEqual([1000, 2000]);
  put(a.saver, refuse(a.saver.tables, g.id, 'ana', id(2)));
  put(a.saver, move(id(4), { uid: 'bo' }, 'ana', g, 'Bo', 2000, TODAY, undefined, id(3)).group); await sync();
  expect(Object.fromEntries(questions(b.saver.tables, g.id, 'bo', refusals(b.saver.tables, g.id, ['ana'])).map((x) => [x.q.id, x.state]))).toEqual({ [id(2)]: 'refused', [id(3)]: 'sent' });
  expect(realData(a.saver.tables, 'BRL', g.id).asks).toEqual([]);
  // The money waits for Bo, who sends it back. Then it leaves the group.
  const [m] = incoming(b.saver.tables, g.id, 'bo');
  expect([m.cents, incoming(a.saver.tables, g.id, 'ana')]).toEqual([2000, []]);
  put(b.saver, answer(b.saver.tables, g, 'bo', m, false).group); await sync();
  expect(incoming(b.saver.tables, g.id, 'bo')).toEqual([]);
  put(a.saver, settle(a.saver.tables, g.id, 'ana', mineP, true, () => true).group); await sync();
  expect(moved(b.saver.tables, g.id).map((x) => x.link.id)).toEqual([id(1)]);
  // Deleted in the group: Personal follows.
  put(a.saver, remove(moved(a.saver.tables, g.id)[0].link, 'ana', a.saver.tables, () => true, mineP)!.group); await sync();
  into(hisP, settle(b.saver.tables, g.id, 'bo', hisP, false, () => false).personal);
  expect(hisP.transactions!.size).toBe(0);
});
