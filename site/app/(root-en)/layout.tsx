import type { Metadata } from 'next';
import type { ReactNode } from 'react';
import '../globals.css';
import { lato } from '@/lib/fonts';
import { SITE_URL } from '@/lib/content';

// Root pages whose text is English (only /delete-account, which Google Play links to). Same as (root), but lang="en".
export const metadata: Metadata = { metadataBase: new URL(SITE_URL) };

export default function RootEnLayout({ children }: { children: ReactNode }) {
  return (
    <html lang="en" className={lato.variable}>
      <body>{children}</body>
    </html>
  );
}
