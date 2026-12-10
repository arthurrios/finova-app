import type { Metadata } from 'next';
import { dicts, SITE_PUBLIC, type Lang } from '@/lib/content';
import { SAFETY_PAGE, BANK_COUNT_LIVE, BANK_COUNT_ROW } from '@/lib/dataSafety';
import { Header } from '@/components/Header';
import { Footer } from '@/components/Closing';
import { MeshGradient } from '@/components/MeshGradient';
import { Check, Cloud } from '@/components/icons';

// The hero's "night" colours (PALETTES.night). Copied: a server page cannot read a value from a client file.
const NIGHT = { base: '#0F0F0F', colors: ['#DA4BDD', '#6E1F70', '#2D2D2D', '#B23BB5', '#160816'] };

export async function generateMetadata({ params }: { params: Promise<{ lang: string }> }): Promise<Metadata> {
  const { lang } = await params;
  const P = SAFETY_PAGE[lang === 'pt' ? 'pt' : 'en'];
  return {
    title: P.metaTitle,
    description: P.lead,
    alternates: { canonical: `/${lang}/your-data`, languages: { 'pt-BR': '/pt/your-data', en: '/en/your-data' } },
    robots: SITE_PUBLIC ? { index: true, follow: true } : { index: false, follow: false },
  };
}

/** Privacy as a reason to pick Nituva: what stays on the phone, what leaves and why, sync (coming soon), FAQ. */
export default async function YourDataPage({ params }: { params: Promise<{ lang: string }> }) {
  const { lang } = await params;
  const d = dicts[lang as Lang];
  const P = SAFETY_PAGE[lang === 'pt' ? 'pt' : 'en'];
  return (
    <>
      <Header d={d} home={`/${lang}`} scrollAt={220} />
      <main className="policy yd">
        <section className="policy-hero yd-hero">
          <MeshGradient {...NIGHT} speed={0.6} />
          <div className="wrap policy-hero-inner">
            <p className="kicker">{lang === 'pt' ? 'Privacidade' : 'Privacy'}</p>
            <h1 className="h2">{P.h1}</h1>
            <p className="lead">{P.lead}</p>
          </div>
        </section>

        <div className="wrap yd-body">
          <section className="yd-card">
            <h2>{P.stays.title}</h2>
            <ul className="yd-stays">
              {P.stays.items.map((t) => <li key={t}><span className="safe-check"><Check size={14} /></span>{t}</li>)}
            </ul>
          </section>

          <section className="yd-card">
            <h2>{P.leaves.title}</h2>
            <p className="yd-intro">{P.leaves.intro}</p>
            <div className="yd-table" role="table">
              <div className="yd-row yd-head" role="row">{P.leaves.head.map((h) => <span key={h} role="columnheader">{h}</span>)}</div>
              {(BANK_COUNT_LIVE ? [...P.leaves.rows, BANK_COUNT_ROW[lang === 'pt' ? 'pt' : 'en']] : P.leaves.rows).map((r) => (
                <div className="yd-row" role="row" key={r[0]}>
                  {r.map((c, i) => <span key={i} role="cell" data-label={P.leaves.head[i]}>{c}</span>)}
                </div>
              ))}
            </div>
            <p className="yd-note">{P.leaves.note}</p>
          </section>

          <section className="yd-card yd-cloud">
            <span className="safe-badge">{P.cloud.badge}</span>
            <h2><Cloud size={24} /> {P.cloud.title}</h2>
            <ul>{P.cloud.items.map((t) => <li key={t}>{t}</li>)}</ul>
          </section>

          <section className="yd-card">
            <h2>{P.faq.title}</h2>
            <div className="yd-faq">
              {P.faq.items.map(([q, a]) => (
                <details key={q}>
                  <summary>{q}</summary>
                  <p>{a}</p>
                </details>
              ))}
            </div>
          </section>

          <p className="yd-policy">
            <a className="privacy-link" href={`/${lang}/privacy`}>{P.policy}</a>
            {' · '}
            <a className="privacy-link" href="/delete-account">{d.footer.deleteAccount}</a>
          </p>
        </div>
      </main>
      <Footer d={d} />
    </>
  );
}
