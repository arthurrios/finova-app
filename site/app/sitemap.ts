import type { MetadataRoute } from 'next';
import { SITE_URL } from '@/lib/content';

export const dynamic = 'force-static';

export default function sitemap(): MetadataRoute.Sitemap {
  const languages = { 'pt-BR': `${SITE_URL}/pt`, en: `${SITE_URL}/en` };
  return [
    { url: `${SITE_URL}/pt`, changeFrequency: 'monthly', priority: 1, alternates: { languages } },
    { url: `${SITE_URL}/en`, changeFrequency: 'monthly', priority: 0.9, alternates: { languages } },
    ...(['pt', 'en'] as const).map((l) => ({
      url: `${SITE_URL}/${l}/your-data`, changeFrequency: 'monthly' as const, priority: 0.7,
      alternates: { languages: { 'pt-BR': `${SITE_URL}/pt/your-data`, en: `${SITE_URL}/en/your-data` } },
    })),
    ...(['pt', 'en'] as const).map((l) => ({
      url: `${SITE_URL}/${l}/android`, changeFrequency: 'monthly' as const, priority: 0.6,
      alternates: { languages: { 'pt-BR': `${SITE_URL}/pt/android`, en: `${SITE_URL}/en/android` } },
    })),
  ];
}
