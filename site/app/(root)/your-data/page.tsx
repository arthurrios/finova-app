import { AutoLang } from '@/components/AutoLang';

// "/your-data" opens the data page in the visitor's language.
export default function YourDataAuto() {
  return <AutoLang pt="/pt/your-data" en="/en/your-data" />;
}
