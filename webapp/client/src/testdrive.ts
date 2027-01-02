// Google Drive for the tests: folders that are shared with people, versions of files, and the trash.
import type { DriveFile } from './drive';

export interface File { owner: string; props: Record<string, string>; parent?: string; name?: string; hidden?: boolean; trashed?: boolean; versions: { id: string; writer: string; text: string }[]; shared: Set<string> }
export const MAIL: Record<string, string> = { 'bo@example.com': '1002', 'cy@example.com': '1003' };
/** Google: each folder is shared on its own, and every answer is kept, so a test can say what a person ever got. */
export class Drive {
  files: Record<string, File> = {}; n = 0; got: Record<string, string[]> = {};
  put(id: string, owner: string, props: Record<string, string>, parent?: string) { this.files[id] = { owner, props, parent, versions: [], shared: new Set([owner]) }; }
  may(who: string, f: File): boolean { return f.owner === who || (!f.hidden && !f.trashed && f.shared.has(who)) || (!f.hidden && !f.trashed && !!f.parent && this.files[f.parent].shared.has(who) && !this.files[f.parent].trashed); }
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
