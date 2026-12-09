import type { Metadata } from 'next';
import { dicts, SITE_PUBLIC, type Lang } from '@/lib/content';
import { POLICY, CONTACT_EMAIL } from '@/lib/privacy';
import { Header } from '@/components/Header';
import { Footer } from '@/components/Closing';
import { MeshGradient } from '@/components/MeshGradient';

// The hero's "night" colours (PALETTES.night). Copied: a server page cannot read a value from a client file.
const NIGHT = { base: '#0F0F0F', colors: ['#DA4BDD', '#6E1F70', '#2D2D2D', '#B23BB5', '#160816'] };

export async function generateMetadata({ params }: { params: Promise<{ lang: string }> }): Promise<Metadata> {
  const { lang } = await params;
  const pt = lang === 'pt';
  return {
    title: pt ? 'Política de privacidade · Nituva' : 'Privacy policy · Nituva',
    alternates: { canonical: `/${lang}/privacidade`, languages: { 'pt-BR': '/pt/privacidade', en: '/en/privacidade' } },
    robots: SITE_PUBLIC ? { index: true, follow: true } : { index: false, follow: false },
  };
}

const id = (t: string) => t.normalize('NFD').replace(/[\u0300-\u036f]/g, '').toLowerCase().replace(/^\d+\.\s*/, '').replace(/[^a-z0-9]+/g, '-').replace(/(^-|-$)/g, '');

/** "Term: text" list items get the term in bold, as a definition. */
function Item({ text }: { text: string }) {
  const i = text.indexOf(': ');
  if (i < 0 || i > 40) return <li>{text}</li>;
  return <li><b>{text.slice(0, i)}</b>{text.slice(i)}</li>;
}

export default async function PrivacyPage({ params }: { params: Promise<{ lang: string }> }) {
  const { lang } = await params;
  const d = dicts[lang as Lang];
  const pt = lang === 'pt';
  const P = POLICY[pt ? 'pt' : 'en'];
  return (
    <>
      <Header d={d} home={`/${lang}`} scrollAt={220} />
      <main className="policy">
        <section className="policy-hero">
          <MeshGradient {...NIGHT} speed={0.6} />
          <div className="wrap policy-hero-inner">
            <p className="kicker">{pt ? 'Privacidade' : 'Privacy'}</p>
            <h1 className="h2">{pt ? 'Política de privacidade' : 'Privacy policy'}</h1>
            <p className="lead">{pt ? 'Seus dados financeiros ficam no seu aparelho. Aqui está, em detalhes, o que sai dele e por quê.' : 'Your financial data stays on your device. Here is, in detail, what leaves it and why.'}</p>
            <p className="policy-dates">{pt ? 'Atualizada em' : 'Last updated'} {P.updated}</p>
            {P.draft && <p className="policy-draft">{pt ? 'Rascunho: este texto ainda não foi aprovado.' : 'Draft: this text is not approved yet.'}</p>}
          </div>
        </section>
        <div className="wrap policy-body">
          <nav className="policy-toc" aria-label={pt ? 'Seções' : 'Sections'}>
            <p className="policy-toc-title">{pt ? 'Nesta página' : 'On this page'}</p>
            <ol>
              {P.sections.map((s) => (
                <li key={s.title}><a href={`#${id(s.title)}`}>{s.title.replace(/^\d+\.\s*/, '')}</a></li>
              ))}
            </ol>
          </nav>
          <article className="policy-text">
            <h2 className="policy-doc-title">{P.title}</h2>
            {P.sections.map((s) => (
              <section key={s.title} id={id(s.title)} className="policy-section">
                <h2>{s.title}</h2>
                {s.blocks.map((b, i) =>
                  b.t === 'ul' ? (
                    <ul key={i}>{b.items.map((x) => <Item key={x} text={x} />)}</ul>
                  ) : b.t === 'h3' ? (
                    <h3 key={i}>{b.text}</h3>
                  ) : b.text.endsWith(CONTACT_EMAIL) ? (
                    <p key={i}>{b.text.slice(0, -CONTACT_EMAIL.length)}<a href={`mailto:${CONTACT_EMAIL}`}>{CONTACT_EMAIL}</a></p>
                  ) : (
                    <p key={i}>{b.text}</p>
                  ),
                )}
              </section>
            ))}
          </article>
        </div>
      </main>
      <Footer d={d} />
    </>
  );
}
