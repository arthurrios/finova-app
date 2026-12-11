import type { Metadata } from 'next';
import { pageMeta } from '@/lib/seo';
import { DELETE_ACCOUNT } from '@/lib/deleteAccount';
import { DeleteAccount } from '@/components/DeleteAccount';

export async function generateMetadata({ params }: { params: Promise<{ lang: string }> }): Promise<Metadata> {
  const { lang } = await params;
  const P = DELETE_ACCOUNT[lang === 'pt' ? 'pt' : 'en'];
  return pageMeta({ lang, path: '/delete-account', title: P.metaTitle, description: P.lead, og: 'privacy' });
}

export default async function DeleteAccountPage({ params }: { params: Promise<{ lang: string }> }) {
  const { lang } = await params;
  return <DeleteAccount lang={lang === 'pt' ? 'pt' : 'en'} />;
}
