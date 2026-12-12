import { dicts, type Lang } from '@/lib/content';
import { HideProvider } from '@/components/Hide';
import { Header } from '@/components/Header';
import { Hero } from '@/components/Hero';
import { HowItWorks } from '@/components/HowItWorks';
import { V2 } from '@/components/V2';
import { Features } from '@/components/Features';
import { Footer } from '@/components/Closing';
import { PrivacyHero } from '@/components/PrivacyHero';
import { Download } from '@/components/Download';
import { Thread } from '@/components/Thread';
import { LogoLanding } from '@/components/LogoLanding';
import { JsonLd } from '@/components/JsonLd';

export default async function Page({ params }: { params: Promise<{ lang: string }> }) {
  const { lang } = await params;
  const d = dicts[lang as Lang];
  return (
    <HideProvider>
      <JsonLd lang={lang as Lang} description={d.meta.description} />
      <Header d={d} />
      <LogoLanding />
      <main>
        <Hero d={d} />
        <HowItWorks d={d} />
        <PrivacyHero d={d} />
        <V2 d={d} />
        <Features d={d} />
        {/* 'hidden': next month with the amounts hidden, a screen the rest of the home page does not use */}
        <Download d={d} screen="hidden" />
        <Thread />
      </main>
      <Footer d={d} />
    </HideProvider>
  );
}
