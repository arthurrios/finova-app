// The other place of this person while one is open: their Personal next to a family group, or the group next to Personal.
// Money that moves between them has a row in both, and a person's own choices for a group are kept with their Personal.
import { DriveError, listFiles, readSpace, spacesOf, type Fetch, type Tables } from './drive';
import type { Place } from './door';
import { readGroup } from './group';
import { browserDevice, groupBox, lastSeq, memberOf } from './groupsave';
import { renewing } from './key';
import { isPart, readPart } from './private';
import { personalBox, Saver } from './save';
import type { View } from './model';
import { readView } from './views';
import { derived, make, settingFor, type Change } from './write';

const FETCH: Fetch = (u, i) => fetch(u, i);
export interface Beside { place: Place; tables: Tables; saver: Saver }
type Login = { id?: string; name: string; email: string; connect?: boolean };

/** Reads it now, whole. It can only be used when this person may save there. */
export async function openBeside(place: Place, me: Login, token: string, fetcher: Fetch = FETCH): Promise<Beside> {
  const none = () => {};
  if (place.kind === 'personal') {
    const space = spacesOf(await listFiles(token, fetcher)).find((s) => s.id === place.space.id);
    if (!space || space.waiting || space.missing) throw new DriveError('waiting');
    const tables = await readSpace(space, token, none, fetcher);
    return { place, tables, saver: new Saver(tables, space.id, renewing(personalBox(space.id, space.generation, fetcher), me), token, undefined, undefined, 1e9) };
  }
  const { record } = place, copy = isPart(record) ? await readPart(record, token, fetcher) : await readGroup(record, token, none, fetcher), device = await browserDevice(me.id!);
  const member = copy.missing ? undefined : memberOf(copy, record.group, me.id!, device);
  if (!member) throw new DriveError('permission');
  return { place, tables: copy.tables, saver: new Saver(copy.tables, me.id!, renewing(groupBox(record, copy, fetcher), me), token, member, device, 1e9, lastSeq(copy, device)) };
}

/** What people say about money is on their own row, which the switches of the group do not cover. Gives back what undoes it. */
export function put(saver: Saver, changes: Change[]) {
  const own = changes.filter((c) => c.t === 'group_members'), rest = changes.filter((c) => c.t !== 'group_members');
  if (rest.length) saver.apply(rest);
  if (own.length) saver.relay(saver.stamp(own));
}
/** Into the place that is not open, and only done when Google has it. */
export async function putBeside(b: Beside, changes: Change[], token?: string) {
  if (changes.length) put(b.saver, changes);
  if (b.saver.unsent) await b.saver.send(token);
  if (b.saver.status.state === 'stopped') throw new DriveError(b.saver.status.why as DriveError['why']);
}

/** A person's own choices for one family group, which are kept with their Personal. */
export function choicesFor(personal: Tables, group: string): { views: View[]; out?: string; split?: string; /** No transaction reminders for this group, on any device. */ quiet: boolean } {
  const text = (name: string) => { const r = personal.settings?.get(settingFor(name, group)); return r ? String(r.value ?? '') : undefined; };
  return { views: [...(personal.settings ?? [])].flatMap(([id, r]) => readView(id, r.value, group) ?? []), out: text('allWalletsOut'), split: text('walletSplit'), quiet: isQuiet(personal, group) };
}
/** The "Reminders" switch of Personal or of a group (SpaceReminders.swift): it follows the login to every device. */
const quietRow = (group?: string) => derived(`setting|remindersOff.${group ? `group.${group}` : 'personal'}`);
export const setQuiet = (on: boolean, group?: string): Change[] => [make('settings', quietRow(group), { value: on ? 1 : 0 })];
export function isQuiet(personal: Tables, group?: string): boolean {
  const v = personal.settings?.get(quietRow(group))?.value; return v === true || Number(v) === 1;
}
