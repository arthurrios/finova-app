import { APP_STORE_URL, SITE_URL, type Lang } from '@/lib/content';
import { CONTACT_EMAIL } from '@/lib/privacy';

/**
 * Structured data for Google: who makes Nituva, the site, and the app itself.
 * Facts only. No rating block: the App Store has too few ratings to show (see proposal-facts notes).
 * Android is left out of operatingSystem while it is a closed test.
 */
export function JsonLd({ lang, description }: { lang: Lang; description: string }) {
  const org = { '@type': 'Organization', '@id': `${SITE_URL}/#org`, name: 'Nituva', url: SITE_URL, logo: `${SITE_URL}/icon.png`, email: CONTACT_EMAIL };
  const data = {
    '@context': 'https://schema.org',
    '@graph': [
      org,
      { '@type': 'WebSite', '@id': `${SITE_URL}/#site`, name: 'Nituva', url: SITE_URL, inLanguage: ['pt-BR', 'en'], publisher: { '@id': `${SITE_URL}/#org` } },
      {
        '@type': 'MobileApplication',
        name: 'Nituva',
        description,
        url: `${SITE_URL}/${lang}`,
        inLanguage: lang === 'pt' ? 'pt-BR' : 'en',
        applicationCategory: 'FinanceApplication',
        operatingSystem: 'iOS',
        installUrl: APP_STORE_URL,
        downloadUrl: APP_STORE_URL,
        image: `${SITE_URL}/og/${lang}/home.png`,
        offers: { '@type': 'Offer', price: '0', priceCurrency: lang === 'pt' ? 'BRL' : 'USD' },
        publisher: { '@id': `${SITE_URL}/#org` },
      },
    ],
  };
  return <script type="application/ld+json" dangerouslySetInnerHTML={{ __html: JSON.stringify(data).replace(/</g, '\\u003c') }} />;
}
