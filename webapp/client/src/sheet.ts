// The first sheet with rows of an Excel file, .xlsx and the older .xls. Loaded only when someone picks one.
import { BankFileError, type Line } from './bank-file';

const bad = () => new BankFileError('read');
export async function sheetRows(d: Uint8Array, kind: 'zip' | 'ole'): Promise<Line[]> {
  const rows = kind === 'zip' ? await xlsx(d) : xls(d), width = Math.max(...rows.map((r) => r.cells.length));
  return rows.map((r) => ({ ...r, cells: [...r.cells, ...Array<string>(width - r.cells.length).fill('')] }));
}

// ---- Numbers and days ----
const DATES = new Set([14, 15, 16, 17, 18, 19, 20, 21, 22, 45, 46, 47]);
const temporal = (code: string) => /[ymdhs]/i.test(code.replace(/"[^"]*"|\[[^\]]*\]|\\./g, ''));
function day(serial: number, from1904: boolean) {
  const n = Math.floor(serial);
  if (n < (from1904 ? 0 : 1) || n > 2_958_465) return undefined;
  const d = new Date(from1904 ? Date.UTC(1904, 0, 1 + n) : Date.UTC(1899, 11, 31 + n - (n >= 60 ? 1 : 0)));
  return d.toISOString().slice(0, 10).split('-').reverse().join('/');
}
const show = (v: number) => (Number.isInteger(v) ? String(v) : String(Number(v.toPrecision(12))));
type Cells = Map<number, { v: string; n: boolean }>;
const cell = (v: number, dated: boolean, from1904: boolean) => { const d = dated ? day(v, from1904) : undefined; return d ? { v: d, n: false } : { v: show(v), n: true }; };
const lineOf = (line: number, c: Cells): Line => ({ line, cells: Array.from({ length: Math.max(-1, ...c.keys()) + 1 }, (_, i) => c.get(i)?.v ?? ''), numbers: new Set([...c].filter(([, x]) => x.n).map(([i]) => i)) });

// ---- .xlsx: a zip of XML files ----
const u16 = (d: Uint8Array, o: number) => (d[o] ?? 0) | ((d[o + 1] ?? 0) << 8), u32 = (d: Uint8Array, o: number) => u16(d, o) + u16(d, o + 2) * 65536;
/** At most this much from one file inside the zip: a small file can hold a huge one. */
const MOST = 80 * 1024 * 1024;
async function unzip(d: Uint8Array, want: (name: string) => boolean): Promise<Map<string, string>> {
  let end = d.length - 22;
  while (end >= 0 && u32(d, end) !== 0x06054b50) end--;
  if (end < 0) throw bad();
  const out = new Map<string, string>();
  for (let n = u16(d, end + 10), o = u32(d, end + 16); n-- && u32(d, o) === 0x02014b50; o += 46 + u16(d, o + 28) + u16(d, o + 30) + u16(d, o + 32)) {
    const name = new TextDecoder().decode(d.subarray(o + 46, o + 46 + u16(d, o + 28))), at = u32(d, o + 42), from = at + 30 + u16(d, at + 26) + u16(d, at + 28), part = d.subarray(from, from + u32(d, o + 20));
    if (!want(name)) { out.set(name, ''); continue; }
    if (u16(d, o + 8) & 1) throw new BankFileError('locked');
    if (!u16(d, o + 10)) { out.set(name, new TextDecoder().decode(part)); continue; }
    const r = new Blob([part as BlobPart]).stream().pipeThrough(new DecompressionStream('deflate-raw')).getReader(), text = new TextDecoder();
    let s = '', size = 0;
    for (let x = await r.read(); !x.done; x = await r.read()) { if ((size += x.value.length) > MOST) throw new BankFileError('big', 10); s += text.decode(x.value, { stream: true }); }
    out.set(name, s + text.decode());
  }
  return out;
}
const CODES: Record<string, string> = { amp: '&', lt: '<', gt: '>', quot: '"', apos: "'" };
const plain = (s: string) => s.replace(/&(?:#x([0-9a-f]+)|#(\d+)|(\w+));/gi, (all, h?: string, n?: string, k?: string) => (h ? String.fromCodePoint(parseInt(h, 16)) : n ? String.fromCodePoint(Number(n)) : CODES[k!] ?? all));
const attr = (tag: string, name: string) => { const m = new RegExp(`\\s${name}="([^"]*)"`).exec(tag); return m ? plain(m[1]) : undefined; };
const texts = (xml: string) => [...xml.replace(/<(?:\w+:)?rPh\b[\s\S]*?<\/(?:\w+:)?rPh>/g, '').matchAll(/<(?:\w+:)?t(?:\s[^>]*)?>([\s\S]*?)<\/(?:\w+:)?t>/g)].map((m) => plain(m[1])).join('');
const columnAt = (ref: string) => [...ref.toUpperCase()].reduce((n, c) => (c >= 'A' && c <= 'Z' ? n * 26 + c.charCodeAt(0) - 64 : n), 0) - 1;
async function xlsx(d: Uint8Array): Promise<Line[]> {
  const isSheet = (n: string) => /^xl\/worksheets\/[^/]+\.xml$/.test(n);
  let files: Map<string, string>;
  try { files = await unzip(d, (n) => isSheet(n) || ['xl/sharedStrings.xml', 'xl/styles.xml', 'xl/workbook.xml'].includes(n)); } catch (e) { throw e instanceof BankFileError ? e : bad(); }
  const sheets = [...files.keys()].filter(isSheet).sort((a, b) => (Number(/\d+/.exec(a)?.[0]) || 0) - (Number(/\d+/.exec(b)?.[0]) || 0));
  if (!sheets.length) throw new BankFileError('format');
  const shared = [...(files.get('xl/sharedStrings.xml') ?? '').matchAll(/<(?:\w+:)?si\b[^>]*?(?:\/>|>([\s\S]*?)<\/(?:\w+:)?si>)/g)].map((m) => texts(m[1] ?? ''));
  const styles = files.get('xl/styles.xml') ?? '', own = new Set([...styles.matchAll(/<(?:\w+:)?numFmt\b[^>]*>/g)].filter((m) => temporal(attr(m[0], 'formatCode') ?? '')).map((m) => Number(attr(m[0], 'numFmtId'))));
  const dated = [...(/<(?:\w+:)?cellXfs\b[\s\S]*?<\/(?:\w+:)?cellXfs>/.exec(styles)?.[0] ?? '').matchAll(/<(?:\w+:)?xf\b[^>]*>/g)].map((m) => Number(attr(m[0], 'numFmtId') ?? 0)).map((f) => DATES.has(f) || own.has(f));
  const from1904 = /date1904="(1|true)"/i.test(files.get('xl/workbook.xml') ?? '');
  for (const name of sheets) {
    const rows: Line[] = [];
    for (const r of files.get(name)!.matchAll(/<(?:\w+:)?row\b[^>]*?(?:\/>|>([\s\S]*?)<\/(?:\w+:)?row>)/g)) {
      const cells: Cells = new Map();
      for (const c of (r[1] ?? '').matchAll(/<((?:\w+:)?c\b[^>]*?)(?:\/>|>([\s\S]*?)<\/(?:\w+:)?c>)/g)) {
        const ref = attr(c[1], 'r'), i = ref ? columnAt(ref) : Math.max(-1, ...cells.keys()) + 1, type = attr(c[1], 't'), v = /<(?:\w+:)?v\b[^>]*>([\s\S]*?)<\/(?:\w+:)?v>/.exec(c[2] ?? '')?.[1];
        // Nobody has a statement this wide, and a wrong place would make millions of empty cells.
        if (i < 0 || i > 500) continue;
        if (type === 'inlineStr') cells.set(i, { v: texts(c[2] ?? ''), n: false });
        else if (v === undefined) continue;
        else if (type === 's') cells.set(i, { v: shared[Number(v)] ?? '', n: false });
        else if (type === 'b') cells.set(i, { v: v === '1' ? 'TRUE' : 'FALSE', n: false });
        else if (type === 'str' || type === 'e' || type === 'd' || Number.isNaN(Number(v))) cells.set(i, { v: plain(v), n: false });
        else cells.set(i, cell(Number(v), !!dated[Number(attr(c[1], 's') ?? 0)], from1904));
      }
      rows.push(lineOf(rows.length + 1, cells));
    }
    if (rows.filter((x) => x.cells.some(Boolean)).length >= 2) return rows;
  }
  throw new BankFileError('empty');
}

// ---- .xls: small sectors in chains, with records inside ----
const END = 0xfffffffe;
function streamOf(d: Uint8Array): Uint8Array {
  const size = 1 << u16(d, 30), small = 1 << u16(d, 32);
  if (size < 512 || size > 65536 || small < 64) throw bad();
  const chain = (start: number, from: Uint8Array, unit: number, next: number[], base: number, limit = Infinity) => {
    const parts: Uint8Array[] = [];
    let n = 0;
    for (let s = start, guard = 0; s < END && guard < 1_048_576; s = next[s] ?? END, guard++) { const o = base + s * unit; if (o + unit > from.length || n >= limit) break; parts.push(from.subarray(o, o + unit)); n += unit; }
    const all = new Uint8Array(n);
    let o = 0;
    for (const p of parts) { all.set(p, o); o += unit; }
    return all.subarray(0, Math.min(n, limit));
  };
  const fat: number[] = [], words = (b: Uint8Array) => Array.from({ length: b.length >> 2 }, (_, i) => u32(b, i * 4));
  for (let i = 0; i < Math.min(u32(d, 44), 109); i++) { const s = u32(d, 76 + i * 4), o = 512 + s * size; if (s < END && o + size <= d.length) fat.push(...words(d.subarray(o, o + size))); }
  const dir = chain(u32(d, 48), d, size, fat, 512), entries = Array.from({ length: dir.length >> 7 }, (_, i) => i * 128).map((o) => ({ name: new TextDecoder('utf-16le').decode(dir.subarray(o, o + Math.max(0, u16(dir, o + 64) - 2))), type: dir[o + 66], start: u32(dir, o + 116), size: u32(dir, o + 120) }));
  const e = entries.find((x) => x.type === 2 && x.name === 'Workbook') ?? entries.find((x) => x.type === 2 && x.name === 'Book'), root = entries.find((x) => x.type === 5);
  // A locked .xlsx is also this kind of file, with the book inside under another name.
  if (!e) throw new BankFileError(entries.some((x) => x.name === 'EncryptedPackage') ? 'locked' : 'format');
  if (e.size >= 4096 || !root) return chain(e.start, d, size, fat, 512, e.size);
  return chain(e.start, chain(root.start, d, size, fat, 512, root.size), small, words(chain(u32(d, 60), d, size, fat, 512)), 0, e.size);
}
const latin = new TextDecoder('windows-1252'), wide = new TextDecoder('utf-16le');
function unicode(b: Uint8Array, o: number) { const n = u16(b, o), f = b[o + 2], from = o + 3 + (f & 8 ? 2 : 0) + (f & 4 ? 4 : 0); return f & 1 ? wide.decode(b.subarray(from, from + n * 2)) : latin.decode(b.subarray(from, from + n)); }
/** The list of texts goes over several records, and a text can be cut between two of them. */
function strings(parts: Uint8Array[]): string[] {
  const out: string[] = [], n = u32(parts[0], 4);
  let p = 0, o = 8;
  const byte = () => { while (p < parts.length && o >= parts[p].length) { p++; o = 0; } return p < parts.length ? parts[p][o++] : 0; }, word = () => byte() | (byte() << 8);
  while (out.length < n && p < parts.length) {
    const len = word(), f = byte(), runs = f & 8 ? word() : 0, far = f & 4 ? word() + word() * 65536 : 0;
    let s = '', w = f & 1;
    for (let k = 0; k < len; k++) {
      if (o >= parts[p]?.length) { p++; o = 0; if (p >= parts.length) break; w = parts[p][o++] & 1; }
      s += w ? String.fromCharCode(word()) : latin.decode(Uint8Array.of(byte()));
    }
    for (let k = runs * 4 + far; k > 0 && p < parts.length; k--) byte();
    out.push(s);
  }
  return out;
}
function xls(d: Uint8Array): Line[] {
  const b = streamOf(d), formats: number[] = [], own = new Set<number>();
  let shared: string[] = [], from1904 = false, rows = new Map<number, Cells>(), only: Map<number, Cells> | undefined, waiting: [number, number] | undefined;
  const put = (r: number, c: number, v: { v: string; n: boolean }) => { if (!rows.has(r)) rows.set(r, new Map()); rows.get(r)!.set(c, v); };
  const real = (x: Uint8Array, o: number) => new DataView(x.buffer, x.byteOffset + o, 8).getFloat64(0, true), number = (v: number, xf: number) => cell(v, DATES.has(formats[xf]) || own.has(formats[xf]), from1904);
  const rk = (raw: number) => { let v: number; if (raw & 2) v = (raw | 0) >> 2; else { const x = new DataView(new ArrayBuffer(8)); x.setUint32(4, (raw & 0xfffffffc) >>> 0, true); v = x.getFloat64(0, true); } return raw & 1 ? v / 100 : v; };
  const done = (m: Map<number, Cells>) => [...m].sort((x, y) => x[0] - y[0]).map(([r, c]) => lineOf(r + 1, c));
  for (let o = 0; o + 4 <= b.length; ) {
    const type = u16(b, o), x = b.subarray(o + 4, o + 4 + u16(b, o + 2)), r = u16(x, 0), c = u16(x, 2);
    o += 4 + x.length;
    if (type === 0x2f) throw new BankFileError('locked');
    else if (type === 0x22) from1904 = u16(x, 0) === 1;
    else if (type === 0xfc) { const parts = [x]; while (u16(b, o) === 0x3c) { parts.push(b.subarray(o + 4, o + 4 + u16(b, o + 2))); o += 4 + u16(b, o + 2); } shared = strings(parts); }
    else if (type === 0x41e) { if (temporal(unicode(x, 2))) own.add(r); }
    else if (type === 0xe0) formats.push(c);
    else if (type === 0xfd) put(r, c, { v: shared[u32(x, 6)] ?? '', n: false });
    else if (type === 0x204) put(r, c, { v: unicode(x, 6), n: false });
    else if (type === 0x203 && x.length >= 14) put(r, c, number(real(x, 6), u16(x, 4)));
    else if (type === 0x27e) put(r, c, number(rk(u32(x, 6)), u16(x, 4)));
    else if (type === 0xbd) for (let k = 0; k < Math.floor((x.length - 6) / 6); k++) put(r, c + k, number(rk(u32(x, 6 + k * 6)), u16(x, 4 + k * 6)));
    else if (type === 0x06 && x.length >= 14) { if (u16(x, 12) !== 0xffff) put(r, c, number(real(x, 6), u16(x, 4))); else if (!x[6]) waiting = [r, c]; }
    else if (type === 0x207) { if (waiting) put(...waiting, { v: unicode(x, 0), n: false }); waiting = undefined; }
    else if (type === 0x0a && rows.size) { if (rows.size >= 2) return done(rows); only ??= rows; rows = new Map(); }
  }
  if (rows.size || only) return done(rows.size ? rows : only!);
  throw new BankFileError('empty');
}
