import { dicts, type Lang } from '@/lib/content';
import { HideProvider } from '@/components/Hide';
import { Header } from '@/components/Header';
import { Hero } from '@/components/Hero';
import { HowItWorks } from '@/components/HowItWorks';
import { Installments } from '@/components/Installments';
import { V2 } from '@/components/V2';
import { Features } from '@/components/Features';
import { Footer } from '@/components/Closing';
import { PrivacyHero } from '@/components/PrivacyHero';
import { Download } from '@/components/Download';
import { Thread } from '@/components/Thread';

export default async function Page({ params }: { params: Promise<{ lang: string }> }) {
  const { lang } = await params;
  const d = dicts[lang as Lang];
  return (
    <HideProvider>
      <Header d={d} />
      <main>
        <Hero d={d} />
        <HowItWorks d={d} />
        <PrivacyHero d={d} />
        <Installments d={d} />
        <V2 d={d} />
        <Features d={d} />
        <Download d={d} />
        <Thread />
      </main>
      <Footer d={d} />
    </HideProvider>
  );
}
