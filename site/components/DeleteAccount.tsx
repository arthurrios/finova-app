import { dicts } from '@/lib/content';
import { DELETE_ACCOUNT, DELETE_EMAIL } from '@/lib/deleteAccount';
import { Header } from './Header';
import { Footer } from './Closing';
import { MeshGradient } from './MeshGradient';
import { HeroIn } from './HeroIn';

// The hero's "night" colours (PALETTES.night). Copied: a server page cannot read a value from a client file.
const NIGHT = { base: '#0F0F0F', colors: ['#DA4BDD', '#6E1F70', '#2D2D2D', '#B23BB5', '#160816'] };

/** How to delete an account: in the app, by email, what goes, what stays. Google Play links to /delete-account. */
export function DeleteAccount({ lang }: { lang: 'pt' | 'en' }) {
  const d = dicts[lang];
  const P = DELETE_ACCOUNT[lang];
  const mail = `mailto:${DELETE_EMAIL}?subject=${encodeURIComponent(P.mailSubject)}`;
  return (
    <div lang={d.htmlLang}>
      <Header d={d} home={`/${lang}`} scrollAt={220} />
      <main className="yd da">
        <section className="yd-hero da-hero">
          <MeshGradient {...NIGHT} speed={0.6} />
          <div className="wrap yd-hero-inner">
            <div className="yd-hero-copy">
              <HeroIn i={0}><p className="kicker">{P.kicker}</p></HeroIn>
              <HeroIn i={1}><h1 className="h2">{P.h1}</h1></HeroIn>
              <HeroIn i={2}><p className="lead">{P.lead}</p></HeroIn>
            </div>
          </div>
        </section>

        <section className="wrap da-body">
          <div className="da-grid">
            <article className="an-step">
              <h2>{P.appTitle}</h2>
              <ol className="da-steps">
                {P.appSteps.map((parts, i) => (
                  <li key={i}>
                    <span className="da-num" aria-hidden="true">{i + 1}</span>
                    <span>{parts.map((t, j) => (j % 2 ? <strong key={j}>{t}</strong> : t))}</span>
                  </li>
                ))}
              </ol>
            </article>
            <article className="an-step">
              <h2>{P.mailTitle}</h2>
              <p>{P.mailBefore}<a href={mail}>{DELETE_EMAIL}</a>{P.mailAfter}</p>
            </article>
            <article className="an-step">
              <h2>{P.deletedTitle}</h2>
              <ul className="da-list">{P.deleted.map((t) => <li key={t}>{t}</li>)}</ul>
            </article>
            <article className="an-step">
              <h2>{P.keptTitle}</h2>
              <p>{P.kept}</p>
            </article>
          </div>
          <p className="da-foot">{P.seeAlso} <a href={`/${lang}/privacy`}>{P.policy}</a>.</p>
        </section>
      </main>
      <Footer d={d} />
    </div>
  );
}
