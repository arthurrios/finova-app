import type { Metadata } from 'next';
import type { ReactNode } from 'react';
import '../globals.css';
import { lato } from '@/lib/fonts';
import { SITE_PUBLIC, SITE_URL } from '@/lib/content';

export const metadata: Metadata = {
  metadataBase: new URL(SITE_URL),
  title: 'Nituva',
  description: 'Seu dinheiro, mês a mês. Your money, month by month.',
  alternates: { canonical: '/', languages: { 'pt-BR': '/pt', en: '/en', 'x-default': '/pt' } },
  robots: SITE_PUBLIC ? { index: true, follow: true } : { index: false, follow: false },
};

export default function RootLayout({ children }: { children: ReactNode }) {
  return (
    <html lang="pt-BR" className={lato.variable}>
      <body>{children}</body>
    </html>
  );
}
