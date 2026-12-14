import type { Metadata } from 'next';
import { JoinInvite } from '@/components/JoinInvite';

// A family-group invite link: https://nituva.com/join#d1.<payload>. The key is in the part after "#".
// Browsers never send that part to a server, and this page never sends it anywhere: no analytics,
// no fetch, no referrer. The app opens these links itself (public/.well-known/apple-app-site-association).
export const metadata: Metadata = {
  title: 'Convite para um grupo · Nituva',
  description: 'Abra o convite no app Nituva. Open the invite in the Nituva app.',
  alternates: { canonical: '/join', languages: {} },
  openGraph: { title: 'Convite para um grupo no Nituva', description: 'Abra o convite no app Nituva.', url: '/join', siteName: 'Nituva', type: 'website', images: [{ url: '/og/pt/home.png', width: 1200, height: 630 }] },
  twitter: { card: 'summary_large_image', title: 'Convite para um grupo no Nituva', description: 'Abra o convite no app Nituva.', images: ['/og/pt/home.png'] },
  robots: { index: false, follow: false },
  referrer: 'no-referrer',
};

export default function JoinPage() {
  return <JoinInvite />;
}
