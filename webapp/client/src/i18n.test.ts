import { readdirSync, readFileSync } from 'node:fs';
import { afterEach, expect, it, vi } from 'vitest';
import { PT as LOGIN } from '../login/pt';
import { PT } from './pt';

const here = new URL('.', import.meta.url), code = readdirSync(here).filter((f) => /\.tsx?$/.test(f) && !/\.test\.|^pt\.ts$/.test(f)).map((f) => [f, readFileSync(new URL(f, here), 'utf8')] as const);
const keys = (text: string) => [...text.matchAll(/\btrx?\(\s*'((?:[^'\\]|\\.)*)'/g)].map((m) => m[1].replace(/\\'/g, "'").trim());
const gaps = (text: string) => [...new Set(text.match(/\{\d\}/g))].sort().join();

it('has Portuguese for every text, with the same gaps to fill', () => {
  const used = new Set(code.flatMap(([, text]) => keys(text)));
  expect(used.size).toBeGreaterThan(900);
  expect([...used].filter((k) => !PT[k])).toEqual([]);
  expect(Object.entries(PT).filter(([k, v]) => gaps(k) !== gaps(v))).toEqual([]);
  const status = ['Open', 'Awaiting Payment', 'Overdue', 'Paid', 'Scheduled'];
  expect(Object.keys(PT).filter((k) => !used.has(k) && !status.includes(k))).toEqual([]);
  expect(keys(readFileSync(new URL('../login/login.tsx', here), 'utf8')).filter((k) => !LOGIN[k])).toEqual([]);
});
it('leaves no words in the page that are not in the list', () => {
  const bare = code.filter(([f]) => f.endsWith('x')).flatMap(([f, text]) => [...text.matchAll(/<(?:b|p|h1|h2|span|button|div|th|dt|label)(?: [^<>{}]*)?>([^<>{}]*[a-z]{2}[^<>{}]*)</g)].map((m) => `${f}: ${m[1].trim()}`)).filter((x) => !x.endsWith(': Nituva'));
  expect(bare).toEqual([]);
});

const inPortuguese = async () => { vi.resetModules(); vi.stubGlobal('navigator', { language: 'pt-BR' }); return { ...(await import('./i18n')), ...(await import('./model')), ...(await import('./sample')), ...(await import('./family')) }; };
afterEach(() => { vi.unstubAllGlobals(); vi.resetModules(); });
it('follows the browser, and writes dates and months the Portuguese way', async () => {
  const m = await inPortuguese();
  expect(m.LANG).toBe('pt');
  expect(m.dateLabel('2027-01-02')).toBe('2 jan 2027');
  expect(m.monthLabel('2027-02')).toBe('Fev 2027');
  expect(m.tr('Income in {0}', m.monthName('2027-03'))).toBe('Entrou em março');
  expect(m.tr('{0} limit', 'Mercado')).toBe('Limite de Mercado');
  expect(m.tr('Open#do')).toBe('Abrir');
  expect(m.repeatText('1|x|m2|15,W|x|20271231|x', '2027-01-15')).toBe('A cada 2 meses · dia 15 e último dia útil · até 31 dez 2027');
});
it('keeps the numbers of the made-up data, with every category on the list', async () => {
  const en = (await import('./sample')).sample('2027-01-02'), m = await inPortuguese(), pt = m.sample('2027-01-02');
  expect(pt.txs.map((t) => [t.id, t.cents, t.date])).toEqual(en.txs.map((t) => [t.id, t.cents, t.date]));
  expect(pt.txs.filter((t) => !t.transfer && !(t.cat in m.CATEGORIES)).map((t) => t.cat)).toEqual([]);
  expect(pt.txs.some((t) => t.cat === 'Salário')).toBe(true);
});
it('has no two built-in categories with one Portuguese name', async () => {
  const en = Object.keys((await import('./sample')).CATEGORIES).length, m = await inPortuguese();
  expect(Object.keys(m.CATEGORIES)).toHaveLength(en);
  const real = (await import('./real')).realData({}, 'BRL').categories;
  expect(new Set(real.map((c) => c.name)).size).toBe(27);
  expect(real.find((c) => c.key === 'personalCare')?.name).toBe('Cuidados pessoais');
});
