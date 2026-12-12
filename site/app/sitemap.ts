import type { MetadataRoute } from 'next';
import { SITE_URL } from '@/lib/content';
import { PAGES } from '@/lib/features';
import { SEARCH_HOLD } from '@/lib/seo';

export const dynamic = 'force-static';

/** Every page that has a Portuguese and an English version. `path` is after the language, '' for home. */
const PATHS: { path: string; priority: number }[] = [
  { path: '', priority: 1 },
  ...Object.keys(PAGES).map((slug) => ({ path: `/features/${slug}`, priority: 0.8 })),
  { path: '/your-data', priority: 0.7 },
  { path: '/android', priority: 0.6 },
  { path: '/clean-pdf', priority: 0.5 },
  { path: '/privacy', priority: 0.3 },
  { path: '/delete-account', priority: 0.2 },
];

export default function sitemap(): MetadataRoute.Sitemap {
  const lastModified = new Date();
  return PATHS.filter(({ path }) => !SEARCH_HOLD.includes(path)).flatMap(({ path, priority }) => {
    const languages = { 'pt-BR': `${SITE_URL}/pt${path}`, en: `${SITE_URL}/en${path}`, 'x-default': `${SITE_URL}/pt${path}` };
    return (['pt', 'en'] as const).map((l) => ({
      url: `${SITE_URL}/${l}${path}`,
      lastModified,
      changeFrequency: 'monthly' as const,
      priority: l === 'pt' ? priority : Math.round(priority * 90) / 100,
      alternates: { languages },
    }));
  });
}
