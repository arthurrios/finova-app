import type { MetadataRoute } from 'next';
import { SITE_PUBLIC, SITE_URL } from '@/lib/content';

export const dynamic = 'force-static';

// Private until the 2.0 release: SITE_PUBLIC in lib/content.ts turns indexing on.
export default function robots(): MetadataRoute.Robots {
  if (!SITE_PUBLIC) return { rules: { userAgent: '*', disallow: '/' } };
  return { rules: { userAgent: '*', allow: '/' }, sitemap: `${SITE_URL}/sitemap.xml` };
}
