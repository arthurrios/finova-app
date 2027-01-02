import { expect, it } from 'vitest';
import { backupText, planRestore, readBackup } from './backup';
import type { Tables } from './drive';
import { Saver } from './save';

const row = (title: string, amount: number, over = {}) => ({ title, amount, date: 1767225600, type: 'expense', ...over });
const start = (): Tables => ({ transactions: new Map([['A', row('Rent', 100)], ['B', row('Bread', 5)], ['C', row('Bus', 3)]]), settings: new Map([['S', { value: 'BRL' }]]) });
const plain = (t: Tables) => Object.fromEntries(Object.entries(t).map(([k, m]) => [k, Object.fromEntries([...m].sort())]));
const box = { key: '', send: async () => {}, texts: async () => [] } as never;

it('brings every row back to how it was, and nothing else moves', () => {
  const now = start(), file = backupText(now, 'ana', 'BRL', 5), before = plain(start()), s = new Saver(now, 'ana', box, 't', undefined, 'aaaaaaaa', 1e9);
  s.apply([{ t: 'transactions', id: 'A', v: { amount: 200, note: 'new' } }, { t: 'transactions', id: 'B', v: { _deleted: true } }, { t: 'transactions', id: 'D', v: { ...row('Later', 9), _deleted: false } }]);
  const p = planRestore(s.tables, readBackup(file, 'ana').tables);
  expect([p.back, p.changed, p.gone, p.changes.length]).toEqual([1, 1, 1, 3]);
  const undo = s.apply(p.changes);
  expect(JSON.parse(JSON.stringify(plain(s.tables)).replace(',"note":null', ''))).toEqual(before);
  expect(planRestore(s.tables, readBackup(file, 'ana').tables).changes).toEqual([]);
  s.apply(undo);
  expect([s.tables.transactions!.has('D'), s.tables.transactions!.has('B'), s.tables.transactions!.get('A')!.amount]).toEqual([true, false, 200]);
});
it('takes only a backup of this account, made by this app', () => {
  const why = (text: string, who = 'ana') => { try { readBackup(text, who); return 'ok'; } catch (e) { return (e as { why: string }).why; } }, good = backupText(start(), 'ana', 'BRL');
  expect([why(good), why(good, 'bo'), why('x'), why('{}'), why(good.replace('"version":1', '"version":2')), why(backupText({}, 'ana', 'BRL')), why(good.replace('"amount":100', '"amount":{"a":1}'))]).toEqual(['ok', 'other', 'file', 'file', 'newer', 'file', 'file']);
});
