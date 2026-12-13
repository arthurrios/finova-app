import { pageMeta, fitSentences } from '@/lib/seo';
import type { Metadata } from 'next';
import { notFound } from 'next/navigation';
import { dicts, LANGS, SITE_PUBLIC, type Lang } from '@/lib/content';
import { ALL_FEATURES, FEATURES, PAGES, STATUS_LABEL, type L } from '@/lib/features';
import { Header } from '@/components/Header';
import { Footer } from '@/components/Closing';
import { Download } from '@/components/Download';
import { HideProvider } from '@/components/Hide';
import { MeshGradient } from '@/components/MeshGradient';
import { InstallmentsCard } from '@/components/Installments';
import { FeatureIcon } from '@/components/FeatureIcon';
import { Check } from '@/components/icons';
import { Reveal } from '@/components/Reveal';
import { FeatureVisual } from '@/components/FeatureVisuals';
import { Thread } from '@/components/Thread';
import { HeroIn } from '@/components/HeroIn';
import { ShotAnim, type ShotAnimName } from '@/components/ShotAnim';

// The hero's "night" colours (PALETTES.night). Copied: a server page cannot read a value from a client file.
const NIGHT = { base: '#0F0F0F', colors: ['#DA4BDD', '#6E1F70', '#2D2D2D', '#B23BB5', '#160816'] };

export const dynamicParams = false;
export function generateStaticParams() {
  return LANGS.flatMap((lang) => Object.keys(PAGES).map((slug) => ({ lang, slug })));
}

export async function generateMetadata({ params }: { params: Promise<{ lang: string; slug: string }> }): Promise<Metadata> {
  const { lang, slug } = await params;
  const P = PAGES[slug]?.[lang as L];
  if (!P) return {};
  return pageMeta({ lang, path: `/features/${slug}`, title: `${P.kicker} · Nituva`, description: P.metaDescription ?? fitSentences(`${P.title}. ${P.problem}`), og: slug });
}

function Shot({ lang, name, alt, className = '', callouts = [], crop, anim }: { lang: string; name: string; alt: string; className?: string; callouts?: string[]; crop?: boolean; anim?: ShotAnimName }) {
  return (
    <figure className={`fp-phone ${crop ? 'fp-crop' : ''} ${className}`}>
      {/* eslint-disable-next-line @next/next/no-img-element */}
      <div className="fp-screen">
        <img src={`/screens/${lang}-${name}.webp`} alt={alt} width={640} height={1391} loading="lazy" />
        {anim && <ShotAnim name={anim} lang={lang as 'pt' | 'en'} />}
      </div>
      {callouts.map((c, i) => <span key={c} className={`fp-callout k${i}`} aria-hidden="true">{c}</span>)}
    </figure>
  );
}

/** One feature: the problem, a real-life case, three steps with the app's own screens, then download. */
export default async function FeaturePage({ params }: { params: Promise<{ lang: string; slug: string }> }) {
  const { lang, slug } = await params;
  const l = lang as L;
  const P = PAGES[slug]?.[l];
  const meta = ALL_FEATURES.find((f) => f.slug === slug);
  if (!P || !meta) notFound();
  const d = dicts[lang as Lang];
  const pt = l === 'pt';
  const status = STATUS_LABEL[meta.status][l];
  const others = FEATURES.filter((f) => f.slug !== slug && (f.ready || f.href)).slice(0, 3);

  return (
    <HideProvider>
      <Header d={d} home={`/${lang}`} scrollAt={220} />
      <main className="fp">
        <section className="fp-hero">
          <MeshGradient {...NIGHT} speed={0.6} />
          <div className={`wrap fp-hero-inner ${P.heroShot || P.heroVisual ? '' : 'fp-hero-text'}`}>
            <div className="fp-hero-copy">
              <HeroIn i={0}><p className="kicker" data-th-start><FeatureIcon name={meta.icon} size={16} /> {P.kicker}{status && <span className="safe-badge">{status}</span>}</p></HeroIn>
              <HeroIn i={1}><h1 className="h2">{P.title}</h1></HeroIn>
              <HeroIn i={2}><p className="lead">{P.problem}</p></HeroIn>
            </div>
            {P.heroShot && <HeroIn i={3} drift className="fp-hero-shot-wrap"><Shot lang={lang} name={P.heroShot} alt={P.heroAlt ?? ''} className="fp-hero-shot" anim={P.heroAnim} /></HeroIn>}
            {P.heroVisual && <HeroIn i={3} drift className="fp-hero-visual"><FeatureVisual name={P.heroVisual} lang={l} /></HeroIn>}
          </div>
        </section>

        <Reveal className="wrap fp-story">
          <p className="kicker" data-th>{P.story.title}</p>
          {P.story.body.map((t) => <p key={t} className="fp-story-text">{t}</p>)}
        </Reveal>

        <section className="wrap fp-steps" aria-labelledby="fp-steps-title">
          <h2 className="h2" id="fp-steps-title" data-th>{P.stepsTitle}</h2>
          <ol>
            {P.steps.map((s, i) => (
              <Reveal as="li" key={s.title} className="fp-step">
                <div className="fp-step-copy">
                  <span className="fp-num" aria-hidden="true" data-th>{i + 1}</span>
                  <h3>{s.title}</h3>
                  <p>{s.body}</p>
                </div>
                <div className="fp-step-visual" data-th-branch>
                  {s.visual === 'installments' ? <InstallmentsCard d={d} />
                    : s.visual === 'drawn' ? <div className="fp-drawn"><FeatureVisual name={s.drawn!} lang={l} /></div>
                    : <Shot lang={lang} name={s.shot!} alt={s.alt ?? ''} callouts={s.callouts} crop={s.crop} anim={s.anim} />}
                </div>
              </Reveal>
            ))}
          </ol>
        </section>

        {P.banks && (
          <section className="wrap fp-banks" aria-labelledby="fp-banks-title">
            <h2 className="h2" id="fp-banks-title" data-th>{P.banks.title}</h2>
            <p className="fp-banks-body">{P.banks.body}</p>
            <ul className="fp-banks-list">{P.banks.names.map((n) => <li key={n}>{n}</li>)}</ul>
            <p className="fp-banks-note">{P.banks.note}</p>
            <div className="fp-banks-invite">
              <p>{P.banks.invite}</p>
              <a className="fp-banks-cta" href={pt ? '/pt/clean-pdf' : '/en/clean-pdf'}>{P.banks.cta}</a>
            </div>
          </section>
        )}

        <section className="fp-extras">
          <MeshGradient {...NIGHT} speed={0.4} />
          <div className="wrap">
            <h2 className="h2" data-th>{P.extras.title}</h2>
            <ul>{P.extras.items.map((t, i) => <Reveal as="li" key={t} delay={i * 0.06}><span className="safe-check"><Check size={14} /></span>{t}</Reveal>)}</ul>
          </div>
        </section>

        {others.length > 0 && (
          <nav className="wrap fp-more" aria-label={pt ? 'Outros recursos' : 'Other features'}>
            <p className="kicker" data-th>{pt ? 'Veja também' : 'See also'}</p>
            <div className="fp-more-grid">
              {others.map((f) => (
                <a key={f.slug} href={f.href ? `/${lang}/${f.href}` : `/${lang}/features/${f.slug}`} className="fp-more-card">
                  <span className="fm-icon"><FeatureIcon name={f.icon} /></span>
                  <span className="fm-title">{f.title[l]}</span>
                  <span className="fm-blurb">{f.blurb[l]}</span>
                </a>
              ))}
            </div>
          </nav>
        )}

        <Download d={d} screen={P.closing} />
        <Thread kind="page" />
      </main>
      <Footer d={d} />
    </HideProvider>
  );
}
