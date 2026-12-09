import { AutoLang } from '@/components/AutoLang';

// "/privacy" (and the old "/privacidade" link, redirected here) opens the policy in the visitor's language.
export default function PrivacyAuto() {
  return <AutoLang pt="/pt/privacy" en="/en/privacy" />;
}
