import { AutoLang } from '@/components/AutoLang';
import { pageMeta } from '@/lib/seo';

export const metadata = pageMeta({ lang: 'pt', path: '/privacy', title: 'Política de privacidade · Nituva', description: 'O que o app Nituva coleta, por que coleta e quais são os seus direitos.', og: 'privacy' });

// "/privacy" (and the old "/privacidade" link, redirected here) opens the policy in the visitor's language.
export default function PrivacyAuto() {
  return <AutoLang pt="/pt/privacy" en="/en/privacy" />;
}
