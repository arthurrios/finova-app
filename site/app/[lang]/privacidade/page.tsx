import type { Metadata } from 'next';
import { dicts, SITE_PUBLIC, type Lang } from '@/lib/content';
import { POLICY } from '@/lib/privacy';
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

const id = (t: string) => t.toLowerCase().replace(/^\d+\.\s*/, '').replace(/[^a-z0-9]+/g, '-').replace(/(^-|-$)/g, '');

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
  return (
    <>
      <Header d={d} home={`/${lang}`} scrollAt={220} />
      <main className="policy">
        <section className="policy-hero">
          <MeshGradient {...NIGHT} speed={0.6} />
          <div className="wrap policy-hero-inner">
            <p className="kicker">{pt ? 'Privacidade' : 'Privacy'}</p>
            <h1 className="h2">{pt ? 'Política de privacidade' : 'Privacy policy'}</h1>
            <p className="lead">{pt ? 'Seus dados financeiros ficam no seu telefone. Esta é a política completa do app.' : 'Your financial data stays on your phone. This is the app’s full policy.'}</p>
            <p className="policy-dates">
              {pt ? 'Atualizada em' : 'Last updated'} {POLICY.updated} · {pt ? 'Em vigor desde' : 'Effective'} {POLICY.effective}
              {pt && <><br />O texto da política está em inglês.</>}
            </p>
          </div>
        </section>
        <div className="wrap policy-body">
          <nav className="policy-toc" aria-label={pt ? 'Seções' : 'Sections'}>
            <p className="policy-toc-title">{pt ? 'Nesta página' : 'On this page'}</p>
            <ol>
              {POLICY.sections.map((s) => (
                <li key={s.title}><a href={`#${id(s.title)}`}>{s.title.replace(/^\d+\.\s*/, '')}</a></li>
              ))}
            </ol>
          </nav>
          <article className="policy-text" lang="en">
            <h2 className="policy-doc-title">{POLICY.title}</h2>
            {POLICY.sections.map((s) => (
              <section key={s.title} id={id(s.title)} className="policy-section">
                <h2>{s.title}</h2>
                {s.blocks.map((b, i) =>
                  b.t === 'ul' ? (
                    <ul key={i}>{b.items.map((x) => <Item key={x} text={x} />)}</ul>
                  ) : b.t === 'h3' ? (
                    <h3 key={i}>{b.text}</h3>
                  ) : b.text.startsWith('Email: ') ? (
                    <p key={i}>Email: <a href={`mailto:${POLICY.email}`}>{POLICY.email}</a></p>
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
