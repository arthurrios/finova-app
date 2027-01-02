// Writes src/icons.json: the app's own category icons (from the iPhone asset catalog) and the web-only
// ones from the same Lucide set. Run `npm run icons` after adding a name here; the JSON is committed.
import fs from 'node:fs';
import path from 'node:path';
import { execFileSync } from 'node:child_process';

const root = path.resolve(import.meta.dirname, '../../..');
const catalog = path.join(root, 'Finova/Resources/Assets.xcassets');
const byName = {};
for (const file of execFileSync('find', [catalog, '-name', '*.svg']).toString().trim().split('\n')) {
  byName[path.basename(file, '.svg').replace(/^lucide_icon|^lucide_/, '')] = file;
}
// Every category icon a person can choose on the phone.
const APP = [...new Set([...Object.keys(byName).filter((n) => /^[A-Z]/.test(n) && byName[n].includes('lucide_icon')).sort(), 'Dollar', 'Euro', 'Tag'])];
const WEB = ['bell', 'bell-ring', 'undo-2', 'triangle-alert', 'alarm-clock', 'layout-grid', 'minus', 'cloud-off', 'shield-check', 'log-in', 'arrow-down-up', 'arrow-left-right', 'arrow-right-left', 'calendar', 'chart-column', 'chart-line', 'chart-pie', 'check', 'chevron-down', 'chevron-left', 'chevron-right', 'chevron-up', 'cloud', 'command', 'copy', 'credit-card', 'eye', 'eye-off', 'flask-conical', 'house', 'info', 'languages', 'log-out', 'pencil', 'plus', 'refresh-cw', 'repeat', 'search', 'settings', 'sliders-horizontal', 'sun-moon', 'tag', 'trash-2', 'user', 'users', 'wallet', 'x', 'history', 'circle-user', 'layers', 'user-plus', 'file-up', 'file-text', 'upload'];
const inner = (file) => fs.readFileSync(file, 'utf8')
  .replace(/<!--[\s\S]*?-->/g, '').replace(/^[\s\S]*?<svg[^>]*>/, '').replace(/<\/svg>\s*$/, '').replace(/\s*\n\s*/g, ' ').trim();
// Filled shapes of the app with their own size: [asset, view box].
const FILLED = { up: ['caret-up-fill', 32], down: ['caret-down-fill', 32], gear: ['settingsIcon', 32], reload: ['iconReload', 24] };
const out = {};
for (const [name, [asset, box]] of Object.entries(FILLED)) {
  out[name] = `<svg viewBox="0 0 ${box} ${box}" fill="none">${inner(byName[asset]).replace(/(fill|stroke)="(black|#[0-9A-Fa-f]{6})"/g, '$1="currentColor"')}</svg>`;
}
for (const name of APP) {
  if (!byName[name]) throw new Error(`no app icon ${name}`);
  out[name] = inner(byName[name]);
}
for (const name of WEB) out[name] = inner(path.join(import.meta.dirname, '../node_modules/lucide-static/icons', `${name}.svg`));
fs.writeFileSync(path.join(import.meta.dirname, '../src/icons.json'), JSON.stringify(out, null, 1) + '\n');
console.log(Object.keys(out).length, 'icons');
