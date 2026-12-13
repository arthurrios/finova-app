import type { Metadata } from 'next';
import { pageMeta } from '@/lib/seo';
import { DELETE_ACCOUNT } from '@/lib/deleteAccount';
import { DeleteAccount } from '@/components/DeleteAccount';

// Google Play links to "/delete-account" (and /excluir-conta redirects here). It shows the steps
// itself, in English as before, so the page works without a language redirect or JavaScript.
export const metadata: Metadata = {
  ...pageMeta({ lang: 'en', path: '/delete-account', title: DELETE_ACCOUNT.en.metaTitle, description: DELETE_ACCOUNT.en.lead, og: 'privacy' }),
  alternates: { canonical: '/en/delete-account', languages: { 'pt-BR': '/pt/delete-account', en: '/en/delete-account', 'x-default': '/en/delete-account' } },
};

export default function DeleteAccountRoot() {
  return <DeleteAccount lang="en" />;
}
