// Two languages: English, which is what the code says, and Portuguese (pt.ts). The English text is the
// key, so a text with no Portuguese shows in English. A
// word with two meanings has a note after it, as in 'Open#do', that is never shown. `npm test` checks that none is missing.
import { createElement, Fragment, type ReactNode } from 'react';
import { PT } from './pt';

export type Lang = 'en' | 'pt';
const KEY = 'lang';
/** What the person chose here, else the browser's language. */
export const chosenLang = (): Lang | '' => { try { const v = localStorage.getItem(KEY); return v === 'en' || v === 'pt' ? v : ''; } catch { return ''; } };
const browsers = (): Lang => (typeof navigator !== 'undefined' && /^pt\b/i.test(navigator.language ?? '') ? 'pt' : 'en');
/** Fixed while the page is open: names made at the start, like the categories, are in it too. Changing it loads the page again. */
export const LANG: Lang = chosenLang() || browsers();
/** For dates and plain counts. Money follows its currency, not the language (ui.tsx). */
export const LOCALE = LANG === 'pt' ? 'pt-BR' : 'en-US';
if (typeof document !== 'undefined') document.documentElement.lang = LOCALE;

export function chooseLang(to: Lang | '') {
  try { if (to) localStorage.setItem(KEY, to); else localStorage.removeItem(KEY); } catch { /* private window: it stays in the browser's language */ }
  location.reload();
}

const look = (text: string): string => {
  const key = text.trim(), plain = text.replace(/#\w+$/, '');
  return LANG === 'en' ? plain : text.replace(key, () => PT[key] ?? plain.trim());
};
/** Inside a sentence Portuguese writes months, weekdays and "you" small: "em janeiro", "por você". */
const SMALL = /^(janeiro|fevereiro|março|abril|maio|junho|julho|agosto|setembro|outubro|novembro|dezembro|jan|fev|mar|abr|mai|jun|jul|ago|set|out|nov|dez|domingo|sábado|(segunda|terça|quarta|quinta|sexta)-feira|você)$/i;
const inside = <T>(x: T, at: number): T => (LANG === 'pt' && at > 0 && typeof x === 'string' && SMALL.test(x) ? (x.toLowerCase() as T) : x);
/** A text, with {0}, {1}… filled in. */
export const tr = (text: string, ...args: (string | number | undefined)[]): string => look(text).replace(/\{(\d)\}/g, (_, i: string, at: number) => String(inside(args[Number(i)] ?? '', at)));
/** The same for the page, where a part can be bold, a number that moves, or nothing. */
export const trx = (text: string, ...args: ReactNode[]): ReactNode => createElement(Fragment, null, ...look(text).split(/(\{\d\})/).filter(Boolean).map((p, at) => (/^\{\d\}$/.test(p) ? inside(args[Number(p[1])], at) : p)));
