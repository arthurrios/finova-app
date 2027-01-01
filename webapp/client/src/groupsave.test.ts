// Saving into a family group: one file per person, read, added to and written again (SlotDriveFolder.swift). Made-up people and rows.
import { beforeEach, describe, expect, it } from 'vitest';
import type { Row } from './drive';
import { readGroup, type GroupRecord, type Slot } from './group';
import { groupBox, lastSeq, memberOf, seal } from './groupsave';
import { listed } from './model';
import { realData } from './real';
import { Refused, Saver } from './save';
import * as write from './write';

const G = '11111111-2222-4333-8444-555555555555', TODAY = '2027-01-10', KEY = new Uint8Array(32).fill(7), keys = new Map([[0, KEY]]);
const record: GroupRecord = { group: G, name: 'Sample', place: 'slots:F,S1,S2', owner: '1001', keys: { 0: btoa(String.fromCharCode(...KEY)) }, current: 0 };
interface Version { id: string; writer: string; text: string }
const line = (t: string, id: string, v: Row, c: string) => JSON.stringify({ t, id, v, c: Object.fromEntries(Object.keys(v).map((k) => [k, c])), s: 1 });
const at = (day: string, dev: string) => `${String(Date.parse(`2026-12-${day}T12:00:00Z`)).padStart(16, '0')}-0000-${dev}`;
const entry = async (id: string, device: string, seq: number, lines: string[]) => ({ id, name: id, properties: { space: `group-${G}`, kind: 'changes', device, seq: String(seq) }, data: await seal(lines.join('\n'), G, keys) });
const OWN = { 'transactions.create': true, 'transactions.editOwn': true, 'transactions.deleteOwn': true };
const day = write.dayValue, month = write.monthValue;
const row = (title: string, date: string, by: string): Row => ({ title, category: 'market', type: 'expense', amount: 1000, date: day(date), budget_month_date: month(date.slice(0, 7)), is_recurring: false, has_installments: false, business_day_rule: 'exact', created_by_uid: by, _deleted: false });

class Drive {
  who = '1001';
  slots: Record<string, { person: string; versions: Version[] }> = {};
  n = 0;
  /** Runs once, right after the next write: what another phone does at that moment. */
  then?: () => void;
  lose = false;
  add(id: string, writer: string, slot: Slot) { this.slots[id].versions.push({ id: `v${++this.n}`, writer, text: JSON.stringify(slot) }); return `v${this.n}`; }
  now = (id: string) => JSON.parse(this.slots[id].versions.at(-1)!.text) as Slot;
  fetch = async (url: string, init?: RequestInit) => {
    const ok = (x: unknown) => new Response(JSON.stringify(x));
    if (url.includes('/about?')) return ok({ user: { permissionId: this.who } });
    const id = /files\/(\w+)/.exec(url)![1], s = this.slots[id];
    if (init?.method === 'PATCH') {
      const v = this.add(id, this.who, JSON.parse(String(init.body)) as Slot), then = this.then;
      this.then = undefined; then?.();
      if (this.lose) { this.lose = false; throw new Error('lost'); }
      return ok({ id, headRevisionId: v });
    }
    const version = /revisions\/(\w+)/.exec(url)?.[1];
    if (version) return new Response(s.versions.find((v) => v.id === version)!.text);
    if (url.includes('/revisions')) return ok({ revisions: s.versions.map((v) => ({ id: v.id, modifiedTime: new Date(Date.UTC(2027, 0, 1, 0, 0, Number(v.id.slice(1)))).toISOString(), lastModifyingUser: { permissionId: v.writer } })) });
    return ok({ id, appProperties: { person: s.person } });
  };
}
let d: Drive;
beforeEach(async () => {
  d = new Drive();
  const a = at('01', 'aaaaaaaa'), b = at('02', 'bbbbbbbb');
  d.slots = { S1: { person: '1001', versions: [] }, S2: { person: '1002', versions: [] } };
  const member = (uid: string, name: string, dev: string, cloud: string, role: string, can: object): Row => ({ uid, name, role, permissions: JSON.stringify(can), device_ids: JSON.stringify([dev]), cloud_id: cloud, is_removed: false, _deleted: false });
  d.add('S1', '1001', { version: 1, entries: [await entry('e1', 'aaaaaaaa', 1, [
    line('groups', G, { name: 'Sample', currency: 'BRL', balance_offset: 100000, owner_uid: 'ana', _deleted: false }, a),
    // The owner is known in iCloud, so the cloud id in their row is not the one Google gives.
    line('group_members', write.derived(`groupmember|${G}|ana`), member('ana', 'Ana', 'aaaaaaaa', '_icloud', 'owner', {}), a), line('group_members', write.derived(`groupmember|${G}|leo`), member('leo', 'Leo', 'bbbbbbbb', '1002', 'member', OWN), a),
    line('transactions', 'T-ANA', row('Ana row', '2027-01-05', 'ana'), a)])] });
  d.add('S2', '1002', { version: 1, entries: [await entry('e2', 'bbbbbbbb', 1, [line('transactions', 'T-LEO', row('Leo row', '2027-01-06', 'leo'), b)])] });
});
const open = async (me = 'ana', device = 'cccccccc') => {
  d.who = me === 'ana' ? '1001' : '1002';
  const copy = await readGroup(record, 'k', () => {}, d.fetch), m = memberOf(copy, G, me, device)!;
  return new Saver(copy.tables, me, groupBox(record, copy, d.fetch), 'k', m, device, 1e9, lastSeq(copy, device));
};
const ground = (s: Saver): write.Ground => ({ tables: s.tables, space: s.space, group: G, today: TODAY, keyOf: (c) => ({ Market: 'market', Salary: 'salary' })[c] ?? 'miscellaneous' });
const titles = (s: Saver) => listed(realData(s.tables, 'USD', G).data, 'main', TODAY).map((t) => t.title).sort();
const tx = (over: Partial<write.NewTx> = {}): write.NewTx => ({ title: 'Food', cat: 'Market', cents: -5000, date: '2027-01-12', mode: 'once', parts: 1, ...over });

describe('saving into a family group', () => {
  it('adds to the person’s own file, names who did it, and tells the phones about this browser once', async () => {
    const s = await open();
    s.apply(write.addTx(ground(s), tx())); s.apply(write.editTx(ground(s), 'T-LEO', { cents: -700 }));
    await s.send();
    expect(s.status).toEqual({ state: 'saved' });
    expect(d.slots.S2.versions).toHaveLength(1);
    expect(d.now('S1').entries!.map((e) => e.id)).toContain('e1');
    const again = await open();
    expect(titles(again)).toEqual(['Ana row', 'Food', 'Leo row']);
    expect([...again.tables.transactions.values()].find((r) => r.title === 'Food')!.created_by_uid).toBe('ana');
    expect(again.tables.transactions.get('T-LEO')).toMatchObject({ amount: 700, created_by_uid: 'leo' });
    expect(again.member!.hello).toEqual([]);
    // The same browser goes on counting where it stopped.
    again.apply(write.addTx(ground(again), tx({ title: 'Bread' }))); await again.send();
    expect(d.now('S1').entries!.filter((e) => e.properties.device === 'cccccccc').map((e) => e.properties.seq)).toEqual(['1', '2']);
    expect(titles(await open())).toEqual(['Ana row', 'Bread', 'Food', 'Leo row']);
  });
  it('keeps what a phone of the same person wrote at the same moment', async () => {
    const s = await open(), old = d.now('S1'), phone = await entry('e9', 'aaaaaaaa', 2, [line('transactions', 'T-NEW', row('From the phone', '2027-01-07', 'ana'), at('20', 'aaaaaaaa'))]);
    d.then = () => d.add('S1', '1001', { ...old, entries: [...old.entries!, phone] });
    s.apply(write.addTx(ground(s), tx())); await s.send();
    expect(titles(await open())).toEqual(['Ana row', 'Food', 'From the phone', 'Leo row']);
  });
  it('sends a part once when Google’s answer was lost', async () => {
    const s = await open();
    d.lose = true;
    s.apply(write.addTx(ground(s), tx())); await s.send();
    expect(s.status.state).toBe('stopped');
    await s.send();
    expect([s.status.state, d.now('S1').entries!.length, s.unsent]).toEqual(['saved', 2, false]);
  });
  it('a member changes only what the owner turned on', async () => {
    const s = await open('leo');
    expect(() => s.apply(write.editTx(ground(s), 'T-ANA', { cents: -1 }))).toThrow(Refused);
    expect(() => s.apply(write.setBudget(ground(s), '2027-01', 5))).toThrow(Refused);
    expect(s.unsent).toBe(false);
    s.apply(write.deleteTxs(ground(s), ['T-LEO'], false)); s.apply(write.addTx(ground(s), tx())); await s.send();
    expect(d.slots.S1.versions).toHaveLength(1);
    expect(titles(await open())).toEqual(['Ana row', 'Food']);
  });
  it('someone who only looks, or left, can not save', async () => {
    const copy = await readGroup(record, 'k', () => {}, d.fetch), row = [...copy.tables.group_members.values()].find((r) => r.uid === 'leo')!;
    row.permissions = '{}'; expect(memberOf(copy, G, 'leo', 'x')).toBeUndefined();
    row.permissions = JSON.stringify(OWN); row.is_removed = true; expect(memberOf(copy, G, 'leo', 'x')).toBeUndefined();
    expect(memberOf(copy, G, 'nobody', 'x')).toBeUndefined();
  });
  it('takes back what this person did on the web, also on another day, and leaves the people alone', async () => {
    const s = await open();
    s.apply(write.addTx(ground(s), tx({ mode: 'monthly' }))); s.apply(write.editTx(ground(s), 'T-LEO', { cents: -700 })); s.apply(write.deleteTxs(ground(s), ['T-ANA'], false)); await s.send();
    const later = await open();
    await later.takeBack();
    for (const x of [later, await open()]) {
      expect(titles(x)).toEqual(['Ana row', 'Leo row']);
      expect(x.tables.transactions.get('T-LEO')!.amount).toBe(1000);
      expect(x.tables.transactions.get('T-ANA')).toMatchObject({ title: 'Ana row', created_by_uid: 'ana' });
    }
    expect((await open()).member!.hello).toEqual([]);
  });
});
