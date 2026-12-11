import { pageMeta, fitSentences } from '@/lib/seo';
import { HeroIn } from '@/components/HeroIn';
import type { Metadata } from 'next';
import { dicts, SITE_PUBLIC, type Lang } from '@/lib/content';
import { POLICY, CONTACT_EMAIL } from '@/lib/privacy';
import { Header } from '@/components/Header';
import { Footer } from '@/components/Closing';
import { MeshGradient } from '@/components/MeshGradient';
import { PolicyToc } from '@/components/PolicyToc';
import { Mark } from '@/components/Logo';
import { Arrow } from '@/components/icons';

// The hero's "night" colours (PALETTES.night). Copied: a server page cannot read a value from a client file.
const NIGHT = { base: '#0F0F0F', colors: ['#DA4BDD', '#6E1F70', '#2D2D2D', '#B23BB5', '#160816'] };

export async function generateMetadata({ params }: { params: Promise<{ lang: string }> }): Promise<Metadata> {
  const { lang } = await params;
  const pt = lang === 'pt';
  return pageMeta({
    lang, path: '/privacy', og: 'privacy',
    title: pt ? 'Política de privacidade · Nituva' : 'Privacy policy · Nituva',
    description: pt ? 'O que o app Nituva coleta, por que coleta e quais são os seus direitos.' : 'What the Nituva app collects, why it collects it and what your rights are.',
  });
}

const n = (t: string) => Number(/^(\d+)\./.exec(t)?.[1] ?? 0);
const id = (t: string) => t.normalize('NFD').replace(/[\u0300-\u036f]/g, '').toLowerCase().replace(/^\d+\.\s*/, '').replace(/[^a-z0-9]+/g, '-').replace(/(^-|-$)/g, '');

/** "Term: text" list items get the term in bold, as a definition. */
/** Turns [label](https://…) in policy text into a link; everything else stays plain text. */
function Linked({ text }: { text: string }) {
  const parts = text.split(/(\[[^\]]+\]\(https:\/\/[^)\s]+\))/);
  return <>{parts.map((p, i) => {
    const m = /^\[([^\]]+)\]\((https:\/\/[^)\s]+)\)$/.exec(p);
    return m ? <a key={i} href={m[2]} target="_blank" rel="noopener noreferrer">{m[1]}</a> : p;
  })}</>;
}

function Item({ text }: { text: string }) {
  const i = text.indexOf(': ');
  if (i < 0 || i > 40) return <li><Linked text={text} /></li>;
  return <li><b>{text.slice(0, i)}</b><Linked text={text.slice(i)} /></li>;
}

export default async function PrivacyPage({ params }: { params: Promise<{ lang: string }> }) {
  const { lang } = await params;
  const d = dicts[lang as Lang];
  const pt = lang === 'pt';
  const P = POLICY[pt ? 'pt' : 'en'];
  // The policy's own one-paragraph summary (section 1, "In short" / "Em resumo"), shown again in the hero.
  const first = P.sections[0]?.blocks.find((b) => b.t === 'p' && /^(In short|Em resumo)/.test(b.text));
  const summary = first && first.t === 'p' ? first.text : null;
  return (
    <>
      <Header d={d} home={`/${lang}`} scrollAt={220} />
      <main className="policy">
        <section className="policy-hero">
          <MeshGradient {...NIGHT} speed={0.6} />
          <div className="wrap policy-hero-inner">
            <div className="policy-hero-copy">
              <HeroIn i={0}><p className="kicker">{pt ? 'Privacidade' : 'Privacy'}</p></HeroIn>
              <HeroIn i={1}><h1 className="h2">{pt ? 'Política de privacidade' : 'Privacy policy'}</h1></HeroIn>
              <p className="lead">{pt ? 'Seus dados financeiros ficam no seu aparelho. Aqui está, em detalhes, o que sai dele e por quê.' : 'Your financial data stays on your device. Here is, in detail, what leaves it and why.'}</p>
              <div className="policy-meta">
                <p className="policy-dates">{pt ? 'Atualizada em' : 'Last updated'} {P.updated}</p>
                {P.draft && <p className="policy-draft">{pt ? 'Rascunho: este texto ainda não foi aprovado.' : 'Draft: this text is not approved yet.'}</p>}
              </div>
            </div>
            {summary && (
              <HeroIn i={3} drift className="policy-summary-wrap"><aside className="policy-summary">
                <span className="policy-summary-mark" aria-hidden="true"><Mark size={26} tone="dark" /></span>
                <p>{summary}</p>
                <a href={`/${lang}/your-data`}>{pt ? 'Ver o resumo visual' : 'See the visual summary'} <Arrow size={16} /></a>
              </aside></HeroIn>
            )}
          </div>
        </section>
        <div className="wrap policy-body">
          <PolicyToc title={pt ? 'Nesta página' : 'On this page'} items={P.sections.map((s) => ({ id: id(s.title), label: s.title.replace(/^\d+\.\s*/, '') }))} />
          <article className="policy-text">
            <h2 className="policy-doc-title">{P.title}</h2>
            {P.sections.map((s) => (
              <section key={s.title} id={id(s.title)} className="policy-section">
                <h2><span className="policy-num" aria-hidden="true">{String(n(s.title)).padStart(2, '0')}</span><span className="sr-only">{n(s.title)}. </span>{s.title.replace(/^\d+\.\s*/, '')}</h2>
                {s.blocks.map((b, i) =>
                  b.t === 'ul' ? (
                    <ul key={i}>{b.items.map((x) => <Item key={x} text={x} />)}</ul>
                  ) : b.t === 'h3' ? (
                    <h3 key={i}>{b.text}</h3>
                  ) : b.text.endsWith(CONTACT_EMAIL) ? (
                    <p key={i}>{b.text.slice(0, -CONTACT_EMAIL.length)}<a href={`mailto:${CONTACT_EMAIL}`}>{CONTACT_EMAIL}</a></p>
                  ) : (
                    <p key={i}><Linked text={b.text} /></p>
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
