import type { Metadata } from 'next';
import { SITE_PUBLIC } from '@/lib/content';

/** Keeps whole sentences until the text is at most `max` characters (search results cut near 155–160). */
export function fitSentences(text: string, max = 160): string {
  const parts = text.match(/[^.!?]+[.!?]+(\s|$)/g) ?? [text];
  let out = '';
  for (const p of parts) {
    if ((out + p).trim().length > max) break;
    out += p;
  }
  return (out || parts[0]).trim();
}

/**
 * Title, description, canonical, languages and the share card for one page.
 * `path` is after the language, '' for home. `og` is the image key in public/og/{lang}/ (made by scripts/og.mjs).
 */
export function pageMeta({ lang, path, title, description, og }: { lang: string; path: string; title: string; description: string; og: string }): Metadata {
  const url = `/${lang}${path}`;
  const image = { url: `/og/${lang}/${og}.png`, width: 1200, height: 630, alt: title };
  return {
    title,
    description,
    alternates: { canonical: url, languages: { 'pt-BR': `/pt${path}`, en: `/en${path}`, 'x-default': `/pt${path}` } },
    openGraph: { title, description, url, siteName: 'Nituva', locale: lang === 'pt' ? 'pt_BR' : 'en_US', type: 'website', images: [image] },
    twitter: { card: 'summary_large_image', title, description, images: [image.url] },
    robots: SITE_PUBLIC ? { index: true, follow: true } : { index: false, follow: false },
  };
}
