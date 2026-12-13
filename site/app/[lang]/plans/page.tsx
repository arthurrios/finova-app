import { pageMeta, fitSentences } from '@/lib/seo';
import type { Metadata } from 'next';
import { dicts, type Lang } from '@/lib/content';
import { PLANS_PAGE } from '@/lib/plans';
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
  const P = PLANS_PAGE[lang === 'pt' ? 'pt' : 'en'];
  return pageMeta({ lang, path: '/plans', title: P.metaTitle, description: fitSentences(P.lead), og: 'plans' });
}

const Check = () => (
  <svg width="16" height="16" viewBox="0 0 24 24" aria-hidden="true" fill="none" stroke="currentColor" strokeWidth="2" strokeLinecap="round" strokeLinejoin="round"><path d="m5 12.5 4.5 4.5L19 7.5" /></svg>
);

/** Plans: Free / Plus / Family with draft prices, how to subscribe in the app, what never changes, questions. */
export default async function PlansPage({ params }: { params: Promise<{ lang: string }> }) {
  const { lang } = await params;
  const d = dicts[lang as Lang];
  const P = PLANS_PAGE[lang === 'pt' ? 'pt' : 'en'];

  return (
    <>
      <Header d={d} home={`/${lang}`} scrollAt={220} />
      <main className="yd an pl">
        <section className="yd-hero pl-hero">
          <MeshGradient {...NIGHT} speed={0.6} />
          <div className="wrap yd-hero-inner">
            <div className="yd-hero-copy">
              <HeroIn i={0}><p className="kicker" data-th-start>{P.kicker}</p></HeroIn>
              <HeroIn i={1}><h1 className="h2">{P.h1}</h1></HeroIn>
              <HeroIn i={2}><p className="lead">{P.lead}</p></HeroIn>
              <HeroIn i={3}>
                <div className="an-actions">
                  <a className="btn btn-light" href="#plans">{P.plansTitle}<Arrow size={18} /></a>
                </div>
              </HeroIn>
              <HeroIn i={3}><p className="pl-soon">{P.soon}</p></HeroIn>
            </div>
          </div>
        </section>

        <section className="wrap pl-plans-wrap" id="plans">
          <div className="yd-head">
            <h2 className="h2" data-th>{P.plansTitle}</h2>
            <p className="lead">{P.plansLead}</p>
          </div>
          <div className="pl-plans">
            {P.plans.map((p) => (
              <article key={p.id} className={`pl-plan pl-${p.id}`}>
                <div className="pl-top">
                  <h3>{p.name}</h3>
                  {p.id === 'plus' && <span className="pl-badge">{P.popular}</span>}
                </div>
                <p className="pl-tag">{p.tagline}</p>
                <p className="pl-price"><b>{p.price}</b><span>{p.priceNote}</span></p>
                {p.extra && <p className="pl-extra">{p.extra}</p>}
                <ul>
                  {p.items.map((it) => <li key={it}><Check />{it}</li>)}
                </ul>
              </article>
            ))}
          </div>
          <p className="pl-note">{P.soon}</p>
        </section>

        <section className="wrap an-steps-wrap pl-steps" id="subscribe">
          <div className="yd-head">
            <h2 className="h2">{P.stepsTitle}</h2>
            <p className="lead">{P.stepsLead}</p>
          </div>
          <ol className="an-steps">
            {P.steps.map((s, i) => (
              <li key={s.title} className="an-step">
                <span className="an-step-num" aria-hidden="true">{String(i + 1).padStart(2, '0')}</span>
                <h3>{s.title}</h3>
                <p>{s.body}</p>
              </li>
            ))}
          </ol>
        </section>

        <section className="wrap pl-promises">
          <h2 className="h2">{P.promisesTitle}</h2>
          <div className="pl-promise-grid">
            {P.promises.map((s) => (
              <div key={s.title} className="pl-promise">
                <h3>{s.title}</h3>
                <p>{s.body}</p>
              </div>
            ))}
          </div>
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
