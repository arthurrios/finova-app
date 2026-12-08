import type { MetadataRoute } from 'next';
import { SITE_URL } from '@/lib/content';

export const dynamic = 'force-static';

export default function sitemap(): MetadataRoute.Sitemap {
  const languages = { 'pt-BR': `${SITE_URL}/pt`, en: `${SITE_URL}/en` };
  return [
    { url: `${SITE_URL}/pt`, changeFrequency: 'monthly', priority: 1, alternates: { languages } },
    { url: `${SITE_URL}/en`, changeFrequency: 'monthly', priority: 0.9, alternates: { languages } },
  ];
}
