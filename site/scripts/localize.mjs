// After `next build`: copies the Portuguese pages into Firebase Hosting's i18n folders, so "/" and
// "/privacy" answer in Portuguese for visitors in Brazil or Portugal, or with a Portuguese browser,
// before any script runs. Everyone else gets out/index.html, which picks by itself (AutoLang).
// Docs: https://firebase.google.com/docs/hosting/i18n-rewrites
import { cpSync, existsSync, mkdirSync, rmSync } from 'node:fs';
import { join } from 'node:path';

const out = new URL('../out/', import.meta.url).pathname;
const pages = { 'index.html': 'pt.html', 'privacy.html': join('pt', 'privacy.html'), 'your-data.html': join('pt', 'your-data.html'), '404.html': '404.html' };
const root = join(out, 'localized');
rmSync(root, { recursive: true, force: true });
for (const folder of ['ALL_br', 'ALL_pt', 'pt_ALL']) {
  for (const [to, from] of Object.entries(pages)) {
    const src = join(out, from);
    if (!existsSync(src)) throw new Error(`localize: missing ${src}`);
    mkdirSync(join(root, folder), { recursive: true });
    cpSync(src, join(root, folder, to));
  }
}
console.log('localize: Portuguese pages copied to out/localized/{ALL_br,ALL_pt,pt_ALL}');
