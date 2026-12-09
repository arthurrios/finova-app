import { AutoLang } from '@/components/AutoLang';

// "/" picks the language by itself (see AutoLang); there is no language choice to make.
export default function Home() {
  return <AutoLang pt="/pt" en="/en" />;
}
