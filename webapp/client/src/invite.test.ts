// Inviting from the web and joining on the web, with two people and a made-up Google Drive.
import { beforeEach, describe, expect, it } from 'vitest';
import type { Row } from './drive';
import { readGroup, readRecords, type GroupRecord, type Slot } from './group';
import { groupBox, lastSeq, memberOf, seal } from './groupsave';
import { closedFiles, invite, join, readInvite } from './invite';
import { realData } from './real';
import { rightsOf, rightsText } from './rights';
import { isEmpty, Saver } from './save';
import * as write from './write';

const G = '11111111-2222-4333-8444-555555555555', KEY = new Uint8Array(32).fill(251), keys = new Map([[0, KEY]]), b64 = btoa(String.fromCharCode(...KEY));
const record: GroupRecord = { group: G, name: 'Sample', place: 'slots:F,S1,S2,S3', owner: '1001', keys: { 0: b64 }, current: 0 };
const line = (t: string, id: string, v: Row) => JSON.stringify({ t, id, v, c: Object.fromEntries(Object.keys(v).map((k) => [k, `${String(Date.parse('2026-12-01')).padStart(16, '0')}-0000-aaaaaaaa`])), s: 1 });
interface File { props: Record<string, string>; versions: { id: string; writer: string; text: string }[]; name?: string; hidden?: string }

/** Google: who a token is, which files it opens, and who the folder is shared with. */
class Drive {
  files: Record<string, File> = {};
  shared = new Map([['1001', 'owner']]);
  accounts: Record<string, string> = { 'bo@example.com': '1002', 'cy@example.com': '1003' };
  ticked = new Set<string>();
  owner = '1001'; n = 0;
  fetch = async (url: string, init?: RequestInit) => {
    const who = String((init?.headers as Record<string, string>).authorization).slice(7), u = new URL(url), m = init?.method ?? 'GET', ok = (x: unknown) => new Response(JSON.stringify(x)), no = (s: number, reason: string) => new Response(`{"reason": "${reason}"}`, { status: s });
    if (u.pathname.endsWith('/about')) return ok({ user: { permissionId: who } });
    const people = /permissions(?:\/(\w+))?$/.exec(u.pathname);
    if (people) {
      if (m === 'DELETE') { this.shared.delete(people[1]); return new Response(null, { status: 204 }); }
      if (m === 'GET') return ok({ permissions: [...this.shared.keys()].map((id) => ({ id })) });
      const id = this.accounts[(JSON.parse(String(init!.body)) as { emailAddress: string }).emailAddress];
      if (!id) return no(400, 'invalidSharingRequest');
      if (!this.shared.has(id)) this.shared.set(id, 'writer');
      return ok({ id });
    }
    const id = /files\/(\w+)/.exec(u.pathname)?.[1];
    if (!id && m === 'POST') {
      const body = String(init!.body), multi = url.includes('multipart'), meta = JSON.parse(multi ? body.split('\r\n\r\n')[1].split('\r\n--')[0] : body) as { name: string; appProperties: Record<string, string> }, made = `N${++this.n}`;
      this.files[made] = { props: meta.appProperties, name: meta.name, versions: multi ? [{ id: `v${++this.n}`, writer: who, text: body.split('\r\n\r\n')[2].split('\r\n--')[0] }] : [], ...(multi ? { hidden: who } : {}) };
      return ok({ id: made });
    }
    if (!id) return ok({ files: Object.entries(this.files).filter(([, f]) => f.hidden === who).map(([k, f]) => ({ id: k, name: f.name, createdTime: '1', appProperties: f.props })) });
    const f = this.files[id];
    if (f.hidden ? f.hidden !== who : who !== '1001' && id !== 'S3' && !(this.shared.has(who) && this.ticked.has(`${who} ${id}`))) return no(404, 'notFound');
    if (m === 'PATCH' && url.includes('/upload/')) { f.versions.push({ id: `v${++this.n}`, writer: who, text: String(init!.body) }); return ok({ id, headRevisionId: `v${this.n}` }); }
    if (m === 'PATCH') { Object.assign(f.props, (JSON.parse(String(init!.body)) as { appProperties: object }).appProperties); return ok({ id }); }
    const v = /revisions\/(\w+)/.exec(u.pathname)?.[1];
    if (v) return new Response(f.versions.find((x) => x.id === v)!.text);
    if (u.pathname.endsWith('/revisions')) return ok({ revisions: f.versions.map((x) => ({ id: x.id, modifiedTime: new Date(Date.UTC(2027, 0, 1, 0, 0, Number(x.id.slice(1)))).toISOString(), lastModifyingUser: { permissionId: x.writer } })) });
    if (u.searchParams.get('alt') === 'media') return new Response(f.versions.at(-1)!.text);
    return ok({ id, appProperties: f.props, owners: [{ permissionId: this.owner }] });
  };
}
let d: Drive;
const member = (uid: string, cloud: string, over: Row = {}): Row => ({ uid, name: uid, role: 'member', permissions: '{}', device_ids: '["aaaaaaaa"]', cloud_id: cloud, is_removed: false, _deleted: false, ...over });
const fill = async (extra: string[] = []) => {
  const lines = [line('groups', G, { name: 'Sample family', currency: 'BRL', balance_offset: 0, owner_uid: 'ana', _deleted: false }), line('group_members', 'M-ANA', member('ana', '_icloud', { role: 'owner' })), ...extra];
  const slot: Slot = { version: 1, entries: [{ id: 'e1', name: 'e1', properties: { space: `group-${G}`, kind: 'changes', device: 'aaaaaaaa', seq: '1' }, data: await seal(lines.join('\n'), G, keys) }] };
  d.files.S1.versions = [{ id: `v${++d.n}`, writer: '1001', text: JSON.stringify(slot) }];
};
beforeEach(async () => { d = new Drive(); d.files = { S1: { props: { person: '1001' }, versions: [] }, S2: { props: { person: '' }, versions: [{ id: 'v0', writer: '1001', text: '' }] }, S3: { props: { person: '1009' }, versions: [{ id: 'v0', writer: '1001', text: '' }] } }; await fill(); });
const give = async (email: string) => readInvite(`https://nituva.com/join#${await invite(record, await readGroup(record, '1001', () => {}, d.fetch), email, 'Ana', '1001', d.fetch)}`)!;
const bo = { id: 'bo', name: 'Bo' };

describe('inviting and joining on the web', () => {
  it('reads the link of the phone apps, and nothing else', () => {
    const code = btoa(JSON.stringify({ g: G, f: 'slots:F,S1,S2', o: '1001', e: 3, k: b64.replace(/\+/g, '-').replace(/\//g, '_').replace(/=/g, ''), n: 'Casa', on: 'Ana' })).replace(/=/g, '');
    expect(readInvite(`nituva://join#d2.${code}`)).toEqual({ from: 'Ana', record: { group: G, name: 'Casa', place: 'slots:F,S1,S2', owner: '1001', keys: { 3: b64 }, current: 3 } });
    for (const bad of ['', 'https://nituva.com', `#d1.${code}`, `#d2.${code.slice(9)}`]) expect(readInvite(bad)).toBeNull();
  });

  it('gives a file, lets the person in after they tick the files, and both see each other’s changes', async () => {
    const inv = await give('bo@example.com');
    expect(d.files.S2.props.person).toBe('1002');
    expect(await closedFiles(inv.record, '1002', d.fetch)).toEqual(['S1', 'S2']);
    d.ticked.add('1002 S1');
    expect(await closedFiles(inv.record, '1002', d.fetch)).toEqual(['S2']);
    d.ticked.add('1002 S2');
    expect(await closedFiles(inv.record, '1002', d.fetch)).toEqual([]);
    const full = await join(inv, bo, 'bbbbbbbb', '1002', d.fetch), versions = d.files.S2.versions.length;
    await join(inv, bo, 'bbbbbbbb', '1002', d.fetch);
    expect([d.files.S2.versions.length, full.name]).toEqual([versions, 'Sample family']);
    // The next visit finds the group by itself, and it does not count as own data.
    const hidden = (JSON.parse(await (await d.fetch('https://x/files', { headers: { authorization: 'Bearer 1002' } })).text()) as { files: never[] }).files;
    expect(await readRecords(hidden, 'bo', '1002', d.fetch)).toMatchObject([{ group: G, place: 'slots:F,S1,S2,S3', owner: '1001' }]);
    expect(isEmpty(hidden, 'bo')).toBe(true);
    const copy = await readGroup(full, '1002', () => {}, d.fetch), m = memberOf(copy, G, 'bo', 'bbbbbbbb')!, s = new Saver(copy.tables, 'bo', groupBox(full, copy, d.fetch), '1002', m, 'bbbbbbbb', 1e9, lastSeq(copy, 'bbbbbbbb'));
    expect([m.hello, m.may('transactions', 'create', 'bo'), m.may('transactions', 'edit', 'ana'), m.may('wallets', 'create', 'bo')]).toEqual([[], true, false, false]);
    s.apply(write.addTx({ tables: s.tables, space: 'bo', group: G, today: '2027-01-10', keyOf: () => 'market' }, { title: 'Bread', cat: 'Market', cents: -500, date: '2027-01-10', mode: 'once', parts: 1, wallet: 'main' }));
    await s.send();
    const seen = realData((await readGroup(record, '1001', () => {}, d.fetch)).tables, 'BRL', G);
    expect([seen.people.map((p) => p.name), seen.data.txs.map((t) => t.title)]).toEqual([['ana', 'Bo'], ['Bread']]);
  });

  it('makes one more file when none is free, and the link has it', async () => {
    await give('bo@example.com');
    const inv = await give('cy@example.com');
    expect(inv.record.place).toMatch(/^slots:F,S1,S2,S3,N\d+$/);
    expect(d.files[inv.record.place.split(',')[4]].props).toEqual({ kind: 'later', person: '1003' });
    expect((await give('bo@example.com')).record.place).toBe(inv.record.place);
  });

  it('takes the access back when the group is full, and stops on an unknown address or a wrong owner', async () => {
    for (const p of ['a', 'b', 'c', 'd', 'e']) d.shared.set(p, 'writer');
    await expect(give('bo@example.com')).rejects.toMatchObject({ why: 'crowd' });
    expect([d.shared.has('1002'), d.files.S2.props.person]).toEqual([false, '']);
    await expect(give('no@example.com')).rejects.toMatchObject({ why: 'share' });
    await expect(invite(record, await readGroup(record, '1001', () => {}, d.fetch), 'bo@example.com', '', '1003', d.fetch)).rejects.toMatchObject({ why: 'owner' });
  });

  it('does not open files of someone else, and keeps out who was removed', async () => {
    const inv = await give('bo@example.com');
    d.ticked.add('1002 S1').add('1002 S2');
    await fill([line('group_members', 'M-BO', member('bo', '1002', { is_removed: true }))]);
    await expect(join(inv, bo, 'bbbbbbbb', '1002', d.fetch)).rejects.toMatchObject({ why: 'removed' });
    await fill([line('group_members', 'M-BO', member('bo', '_icloud2'))]);
    // Someone in it through iCloud opens it to look. Nothing is written, because the phones would refuse it.
    const before = d.files.S2.versions.length;
    const r = await join(inv, bo, 'bbbbbbbb', '1002', d.fetch), seen = await readGroup(r, '1002', () => {}, d.fetch);
    expect([seen.tables.group_members?.get('M-BO')?.device_ids, memberOf(seen, G, 'bo', 'bbbbbbbb'), d.files.S2.versions.length]).toEqual(['["aaaaaaaa"]', undefined, before]);
    await fill([line('group_members', 'M-BO', member('bo', '_icloud2', { access: rightsText(rightsOf('teen')) }))]);
    await expect(join(inv, bo, 'bbbbbbbb', '1002', d.fetch)).rejects.toMatchObject({ why: 'icloud' });
    d.owner = '6666';
    await expect(closedFiles(inv.record, '1002', d.fetch)).rejects.toMatchObject({ why: 'stranger' });
  });
});
