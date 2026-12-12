import type { Metadata } from 'next';
import { pageMeta, fitSentences } from '@/lib/seo';
import { dicts, type Lang } from '@/lib/content';
import { loadCleaner } from '@/lib/cleaner';
import { Header } from '@/components/Header';
import { Footer } from '@/components/Closing';
import { MeshGradient } from '@/components/MeshGradient';
import { HeroIn } from '@/components/HeroIn';
import { Mark } from '@/components/Logo';

// The hero's "night" colours (PALETTES.night). Copied: a server page cannot read a value from a client file.
const NIGHT = { base: '#0F0F0F', colors: ['#DA4BDD', '#6E1F70', '#2D2D2D', '#B23BB5', '#160816'] };

export async function generateMetadata({ params }: { params: Promise<{ lang: string }> }): Promise<Metadata> {
  const { lang } = await params;
  const c = loadCleaner(lang as Lang);
  return pageMeta({ lang, path: '/clean-pdf', og: 'clean-pdf', title: `${c.h1} · Nituva`, description: fitSentences(c.lede) });
}

/**
 * The PDF cleaner inside the site's layout. The tool's cards and scripts come from public/clean-pdf (see lib/cleaner.ts)
 * and are server-rendered, so the browser runs the scripts once on load. Links to this page must be plain <a>
 * (a full page load), never client-side navigation, or the scripts would not run.
 */
export default async function CleanPdfPage({ params }: { params: Promise<{ lang: string }> }) {
  const { lang } = await params;
  const d = dicts[lang as Lang];
  const pt = lang === 'pt';
  const c = loadCleaner(lang as Lang);
  return (
    <>
      <Header d={d} home={`/${lang}`} scrollAt={220} />
      <main className="policy cl">
        <section className="policy-hero">
          <MeshGradient {...NIGHT} speed={0.6} />
          <div className="wrap policy-hero-inner">
            <div className="policy-hero-copy">
              <HeroIn i={0}><p className="kicker">{c.kicker}</p></HeroIn>
              <HeroIn i={1}><h1 className="h2">{c.h1}</h1></HeroIn>
              <p className="lead">{c.lede}</p>
            </div>
            <HeroIn i={3} drift className="policy-summary-wrap"><aside className="policy-summary cl-summary">
              <span className="policy-summary-mark" aria-hidden="true"><Mark size={26} tone="dark" /></span>
              <p className="cl-promise">{c.promise}</p>
              <ol className="cl-steps">{c.steps.map((s) => <li key={s}>{s}</li>)}</ol>
              <a href="#s1">{pt ? 'Começar' : 'Start'}</a>
            </aside></HeroIn>
          </div>
        </section>
        <div className="wrap cl-body">
          <div className="cleaner" dangerouslySetInnerHTML={{ __html: c.sections }} />
        </div>
      </main>
      <Footer d={d} />
      <script type="importmap" dangerouslySetInnerHTML={{ __html: c.importmap }} />
      <script src={c.pdfLib.src} integrity={c.pdfLib.integrity} crossOrigin="anonymous" />
      <script type="module" dangerouslySetInnerHTML={{ __html: c.module }} />
    </>
  );
}
