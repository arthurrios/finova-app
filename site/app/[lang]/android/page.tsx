import type { Metadata } from 'next';
import { dicts, SITE_PUBLIC, type Lang } from '@/lib/content';
import { ANDROID_PAGE } from '@/lib/android';
import { CONTACT_EMAIL } from '@/lib/privacy';
import { Header } from '@/components/Header';
import { Footer } from '@/components/Closing';
import { MeshGradient } from '@/components/MeshGradient';
import { HeroIn } from '@/components/HeroIn';
import { Faq } from '@/components/Faq';
import { Thread } from '@/components/Thread';
import { Arrow } from '@/components/icons';

// The hero's "night" colours (PALETTES.night). Copied: a server page cannot read a value from a client file.
const NIGHT = { base: '#0F0F0F', colors: ['#DA4BDD', '#6E1F70', '#2D2D2D', '#B23BB5', '#160816'] };

export async function generateMetadata({ params }: { params: Promise<{ lang: string }> }): Promise<Metadata> {
  const { lang } = await params;
  const P = ANDROID_PAGE[lang === 'pt' ? 'pt' : 'en'];
  return {
    title: P.metaTitle,
    description: P.lead,
    alternates: { canonical: `/${lang}/android`, languages: { 'pt-BR': '/pt/android', en: '/en/android' } },
    robots: SITE_PUBLIC ? { index: true, follow: true } : { index: false, follow: false },
  };
}

/** Android closed test: why Google needs testers, the four steps (group, opt-in, install, 14 days), questions. */
export default async function AndroidPage({ params }: { params: Promise<{ lang: string }> }) {
  const { lang } = await params;
  const d = dicts[lang as Lang];
  const l = lang === 'pt' ? 'pt' : 'en';
  const P = ANDROID_PAGE[l];
  const pt = l === 'pt';

  return (
    <>
      <Header d={d} home={`/${lang}`} scrollAt={220} />
      <main className="yd an">
        <section className="yd-hero">
          <MeshGradient {...NIGHT} speed={0.6} />
          <div className="wrap yd-hero-inner">
            <div className="yd-hero-copy">
              <HeroIn i={0}><p className="kicker" data-th-start>{P.kicker}</p></HeroIn>
              <HeroIn i={1}><h1 className="h2">{P.h1}</h1></HeroIn>
              <HeroIn i={2}><p className="lead">{P.lead}</p></HeroIn>
              <HeroIn i={3}>
                <div className="an-actions">
                  <a className="btn btn-light" href="#steps">{P.stepsTitle}<Arrow size={18} /></a>
                </div>
              </HeroIn>
            </div>
            {/* What Google asks for: 12 testers, 14 days in a row. A diagram, not a live count. */}
            <HeroIn i={3} drift>
              <div className="an-rule" aria-hidden="true">
                <div className="an-rule-row"><b>12+</b><span>{pt ? 'pessoas no teste' : 'people in the test'}</span></div>
                <div className="an-rule-row"><b>14</b><span>{pt ? 'dias seguidos' : 'days in a row'}</span></div>
                <ol className="an-days">{Array.from({ length: 14 }, (_, i) => <li key={i}>{i + 1}</li>)}</ol>
                <p className="an-rule-end">{pt ? 'Depois: Nituva no Google Play para todos' : 'Then: Nituva on Google Play for everyone'}</p>
              </div>
            </HeroIn>
          </div>
        </section>

        <section className="wrap an-steps-wrap" id="steps">
          <div className="yd-head">
            <h2 className="h2" data-th>{P.stepsTitle}</h2>
            <p className="lead">{P.why}</p>
          </div>
          <ol className="an-steps">
            {P.steps.map((s, i) => (
              <li key={s.title} className="an-step">
                <span className="an-step-num" aria-hidden="true">{String(i + 1).padStart(2, '0')}</span>
                <h3>{s.title}</h3>
                <p>{s.body}</p>
                {s.cta && (
                  <a className="btn btn-dark an-step-cta" href={s.cta.href} target="_blank" rel="noopener noreferrer">
                    {s.cta.label}<Arrow size={18} />
                  </a>
                )}
              </li>
            ))}
          </ol>
        </section>

        <section className="wrap yd-faq">
          <div className="yd-faq-intro">
            <h2 className="h2" data-th>{P.faqTitle}</h2>
            <p className="lead">{P.faqIntro}</p>
            <p className="yd-faq-contact" data-th-end>{P.contact} <a href={`mailto:${CONTACT_EMAIL}`}>{CONTACT_EMAIL}</a></p>
          </div>
          <Faq items={P.faq.map((f) => [f.q, f.a] as [string, string])} />
        </section>
        <Thread kind="page" />
      </main>
      <Footer d={d} />
    </>
  );
}
