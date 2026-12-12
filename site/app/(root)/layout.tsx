import type { Metadata } from 'next';
import type { ReactNode } from 'react';
import '../globals.css';
import { lato } from '@/lib/fonts';
import { dicts, SITE_URL } from '@/lib/content';
import { pageMeta } from '@/lib/seo';

// "/" and the other language-picking pages share as the Portuguese home (Brazil is the main audience).
export const metadata: Metadata = {
  metadataBase: new URL(SITE_URL),
  ...pageMeta({ lang: 'pt', path: '', title: dicts.pt.meta.title, description: dicts.pt.meta.description, og: 'home' }),
  // "/" has no text without JavaScript (it only picks a language), so Google is pointed to the Portuguese home.
  alternates: { canonical: '/pt', languages: { 'pt-BR': '/pt', en: '/en', 'x-default': '/pt' } },
};

export default function RootLayout({ children }: { children: ReactNode }) {
  return (
    <html lang="pt-BR" className={lato.variable}>
      <body>{children}</body>
    </html>
  );
}
