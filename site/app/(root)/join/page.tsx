import type { Metadata } from 'next';
import { JoinInvite } from '@/components/JoinInvite';

// A family-group invite link: https://nituva.com/join#d1.<payload>. The key is in the part after "#".
// Browsers never send that part to a server, and this page never sends it anywhere: no analytics,
// no fetch, no referrer. The app opens these links itself (public/.well-known/apple-app-site-association).
// Link previews (WhatsApp, iMessage) cannot know the reader's language, so they show only the
// brand name and the app icon: no words in Portuguese or English. The page itself picks one language (JoinInvite).
export const metadata: Metadata = {
  title: 'Nituva',
  description: null,
  alternates: { canonical: '/join', languages: {} },
  openGraph: { title: 'Nituva', description: undefined, url: '/join', siteName: 'Nituva', type: 'website', images: [{ url: '/icon.png', width: 512, height: 512, alt: 'Nituva' }] },
  twitter: { card: 'summary', title: 'Nituva', description: undefined, images: ['/icon.png'] },
  robots: { index: false, follow: false },
  referrer: 'no-referrer',
};

export default function JoinPage() {
  return <JoinInvite />;
}
