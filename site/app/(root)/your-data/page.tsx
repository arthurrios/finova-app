import { AutoLang } from '@/components/AutoLang';
import { SAFETY_PAGE } from '@/lib/dataSafety';
import { fitSentences, pageMeta } from '@/lib/seo';

export const metadata = pageMeta({ lang: 'pt', path: '/your-data', title: SAFETY_PAGE.pt.metaTitle, description: fitSentences(SAFETY_PAGE.pt.lead), og: 'your-data' });

// "/your-data" opens the data page in the visitor's language.
export default function YourDataAuto() {
  return <AutoLang pt="/pt/your-data" en="/en/your-data" />;
}
