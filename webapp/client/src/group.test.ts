// The made-up group that the phone side wrote, with its keys and the rows it must give (docs/samples/group-in-drive.json).
import { describe, expect, it } from 'vitest';
import sample from './group-in-drive.test.json';
import type { DriveFile } from './drive';
import { readGroup, readRecords, type GroupRecord } from './group';
import { realData } from './real';

type Slot = { id: string; appProperties: Record<string, string>; lastWriter: string; content: unknown };
const record = sample.record as unknown as GroupRecord;
/** A Drive that only answers reads. `status` refuses some files. */
function drive(slots: Slot[], status: Record<string, number> = {}) {
  const asked: string[] = [];
  const fetcher = async (url: string, init?: RequestInit) => {
    expect(init?.method).toBeUndefined();
    asked.push(url);
    const id = /files\/([\w-]+)/.exec(url)![1], slot = slots.find((s) => s.id === id);
    if (status[id] || !slot) return new Response('{}', { status: status[id] ?? 404 });
    if (url.includes('/revisions/')) { expect(url).toContain('/revisions/new?'); return new Response(JSON.stringify(slot.content)); }
    if (url.includes('/revisions')) return new Response(JSON.stringify({ revisions: [{ id: 'old', modifiedTime: '2027-01-01T08:00:00Z', lastModifyingUser: { permissionId: '9' } }, { id: 'new', modifiedTime: '2027-01-01T09:00:00Z', lastModifyingUser: { permissionId: slot.lastWriter } }] }));
    return new Response(JSON.stringify({ id, appProperties: slot.appProperties }));
  };
  return { fetcher, asked };
}
const slots = () => structuredClone(sample.slots) as unknown as Slot[];
const open = (s = slots(), status = {}, r = record) => readGroup(r, 'k', () => {}, drive(s, status).fetcher);
const plain = (t: Map<string, object> | undefined) => Object.fromEntries([...(t ?? [])].map(([k, v]) => [k, { ...v }]));

describe('a family group in Drive', () => {
  it('gives the rows the phone expects, and skips a file whose last writer is not its person', async () => {
    const g = await open();
    for (const [table, rows] of Object.entries(sample.expected)) {
      const got = plain(g.tables[table]);
      expect(Object.keys(got).sort()).toEqual(Object.keys(rows).sort());
      for (const [id, row] of Object.entries(rows)) expect(got[id]).toMatchObject(row);
    }
    expect([g.missing, g.last]).toEqual([1, '2027-01-01T09:00:00Z']);
  });
  it('finds a newer key in the owner’s file when the record does not have it yet', async () => {
    const old = { ...record, keys: { 0: record.keys[0] }, current: 0 };
    expect((await open(slots(), {}, old)).tables.transactions.size).toBe(2);
  });
  it('takes a key file only from the owner', async () => {
    const s = slots(), first = s[0].content as { entries: { properties: { kind: string } }[] }, second = s[1].content as typeof first;
    second.entries.push(...first.entries.filter((e) => e.properties.kind === 'key'));
    first.entries = first.entries.filter((e) => e.properties.kind !== 'key');
    await expect(open(s, {}, { ...record, keys: { 0: record.keys[0] } })).rejects.toMatchObject({ why: 'group' });
  });
  it('says so when Google does not open the owner’s file, and counts another person’s file as missing', async () => {
    await expect(open(slots(), { SLOT1: 404 })).rejects.toMatchObject({ why: 'group', detail: '404' });
    const g = await open(slots(), { SLOT2: 404 });
    expect([g.missing, g.tables.transactions.size]).toEqual([2, 1]);
  });
  it('a changed file or a newer version stops the reading', async () => {
    const s = slots(), c = s[0].content as { version: number; entries: { data: string }[] };
    c.entries[0].data = c.entries[0].data.slice(0, -8) + 'AAAAAAA=';
    await expect(open(s)).rejects.toMatchObject({ why: 'file' });
    const v = slots(); (v[0].content as typeof c).version = 2;
    await expect(open(v)).rejects.toMatchObject({ why: 'update' });
  });
  it('reads files added later, named in the owner’s file', async () => {
    const s = slots(); s[0].appProperties.more1 = 'SLOT2';
    const g = await open(s, {}, { ...record, place: 'slots:FOLDER,SLOT1' });
    expect(g.tables.transactions.size).toBe(2);
  });
  it('one record per group, of this login, the newest', async () => {
    const f = (id: string, space: string, createdTime: string): DriveFile => ({ id, name: '', createdTime, appProperties: { kind: 'group-access', space, group: record.group } });
    const answer = async (url: string) => new Response(JSON.stringify({ ...sample.record, name: /files\/(\w+)/.exec(url)![1] }));
    expect((await readRecords([f('a', 'me', '1'), f('b', 'me', '2'), f('c', 'you', '3')], 'me', 'k', answer)).map((r) => r.name)).toEqual(['b']);
  });
  it('currency and adjusted balance come from the group, not from Personal', () => {
    const r = realData({ groups: new Map([['G', { name: 'x', currency: 'BRL', balance_offset: 500 }]]) }, 'USD', 'G');
    expect([r.currency, r.currencyKnown, r.data.wallets[0].opening]).toEqual(['BRL', true, 500]);
  });
});
