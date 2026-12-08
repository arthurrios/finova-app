import type { Metadata, Viewport } from 'next';
import type { ReactNode } from 'react';
import '../globals.css';
import { lato } from '@/lib/fonts';
import { dicts, LANGS, SITE_PUBLIC, SITE_URL, type Lang } from '@/lib/content';

export const dynamicParams = false;
export function generateStaticParams() {
  return LANGS.map((lang) => ({ lang }));
}

export const viewport: Viewport = { themeColor: '#F9FBF9', width: 'device-width', initialScale: 1 };

export async function generateMetadata({ params }: { params: Promise<{ lang: string }> }): Promise<Metadata> {
  const { lang } = await params;
  const d = dicts[lang as Lang];
  return {
    metadataBase: new URL(SITE_URL),
    title: d.meta.title,
    description: d.meta.description,
    alternates: { canonical: `/${lang}`, languages: { 'pt-BR': '/pt', en: '/en', 'x-default': '/pt' } },
    openGraph: { title: d.meta.title, description: d.meta.description, url: `/${lang}`, siteName: 'Nituva', locale: d.htmlLang.replace('-', '_'), type: 'website' },
    robots: SITE_PUBLIC ? { index: true, follow: true } : { index: false, follow: false },
  };
}

export default async function LangLayout({ children, params }: { children: ReactNode; params: Promise<{ lang: string }> }) {
  const { lang } = await params;
  const d = dicts[lang as Lang];
  return (
    <html lang={d.htmlLang} className={lato.variable}>
      <body>{children}</body>
    </html>
  );
}
