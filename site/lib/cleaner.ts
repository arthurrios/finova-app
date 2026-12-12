import { readFileSync } from 'node:fs';
import { join } from 'node:path';
import type { Lang } from '@/lib/content';

/**
 * The PDF cleaner's own page (public/clean-pdf/index.html, built by tools/pdf-cleaner/build.mjs --site; en.html is
 * made from it by scripts/clean-pdf-en.mjs) is the single source of the tool. The site page /[lang]/clean-pdf takes
 * its words, its step cards and its scripts from that file at build time and puts them inside the site's layout.
 * The cleaning code is not changed. Relative paths become absolute, because the site page lives at /pt/clean-pdf.
 */
export type Cleaner = {
  kicker: string; h1: string; lede: string; promise: string;
  steps: string[];
  sections: string;
  importmap: string;
  pdfLib: { src: string; integrity: string };
  module: string;
};

const one = (h: string, re: RegExp, what: string) => {
  const m = re.exec(h);
  if (!m) throw new Error(`clean-pdf page: ${what} not found`);
  return m[1];
};
const text = (s: string) => s.replace(/<[^>]+>/g, '').replace(/\s+/g, ' ').trim();

export function loadCleaner(lang: Lang): Cleaner {
  const file = join(process.cwd(), 'public', 'clean-pdf', lang === 'pt' ? 'index.html' : 'en.html');
  const h = readFileSync(file, 'utf8');
  const main = one(h, /<main>([\s\S]*?)<\/main>/, '<main>');
  const hero = one(main, /<header class="hero">([\s\S]*?)<\/header>/, 'hero');
  let sections = main.replace(/<header class="hero">[\s\S]*?<\/header>/, '').trim();
  // The source-code picker fetches "source/…" relative to the old page; make it absolute.
  sections = sections.replace(/value="source\//g, 'value="/clean-pdf/source/');
  if (/(src|href|value)="(?!\/|https?:|mailto:|#)[^"]+\.(mjs|html|txt|wasm)"/.test(sections)) throw new Error('clean-pdf page: a relative file path is left');
  let module = one(h, /<script type="module">([\s\S]*?)<\/script>/, 'module script');
  module = module.replace('fetch("mupdf-wasm.wasm")', 'fetch("/clean-pdf/mupdf-wasm.wasm")');
  if (!module.includes('/clean-pdf/mupdf-wasm.wasm')) throw new Error('clean-pdf page: wasm path not found');
  const steps = [...sections.matchAll(/<h2 id="s[0-9]b?">(\d\.[^<]*)<\/h2>/g)].map((m) => m[1].replace(/^\d\.\s*/, ''));
  return {
    kicker: text(one(hero, /<p class="kicker">([\s\S]*?)<\/p>/, 'kicker')),
    h1: text(one(hero, /<h1>([\s\S]*?)<\/h1>/, 'h1')),
    lede: text(one(hero, /<p class="lede">([\s\S]*?)<\/p>/, 'lede')),
    promise: text(one(hero, /<p class="promise">([\s\S]*?)<\/p>/, 'promise')),
    steps,
    sections,
    importmap: one(h, /<script type="importmap">([\s\S]*?)<\/script>/, 'importmap'),
    pdfLib: {
      src: one(h, /<script src="(https:\/\/cdn\.jsdelivr\.net\/npm\/pdf-lib[^"]+)"/, 'pdf-lib src'),
      integrity: one(h, /<script src="https:\/\/cdn\.jsdelivr\.net\/npm\/pdf-lib[^"]+" integrity="([^"]+)"/, 'pdf-lib integrity'),
    },
    module,
  };
}
