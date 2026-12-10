import { SYNC_LIVE } from '@/lib/flags';
import { Thread } from '@/components/Thread';
import { HeroIn } from '@/components/HeroIn';
import type { Metadata } from 'next';
import { dicts, SITE_PUBLIC, type Lang } from '@/lib/content';
import { SAFETY_PAGE, BANK_COUNT_LIVE, BANK_COUNT_ROW } from '@/lib/dataSafety';
import { CONTACT_EMAIL } from '@/lib/privacy';
import { Header } from '@/components/Header';
import { Footer } from '@/components/Closing';
import { MeshGradient } from '@/components/MeshGradient';
import { SafeMap } from '@/components/PrivacyHero';
import { Faq } from '@/components/Faq';
import { Mark } from '@/components/Logo';
import { Arrow, Check, Cloud } from '@/components/icons';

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

const sv = { width: 20, height: 20, viewBox: '0 0 24 24', fill: 'none', stroke: 'currentColor', strokeWidth: 1.5, strokeLinecap: 'round' as const, strokeLinejoin: 'round' as const, 'aria-hidden': true };
/** One icon per row of "what leaves", in the order of SAFETY_PAGE.leaves.rows (+ the bank count). */
const LEAVE_ICONS = [
  ...(SYNC_LIVE ? [<svg key="cloud" {...sv}><path d="M7 18a5 5 0 0 1-.6-9.96A6 6 0 0 1 18 9a4.5 4.5 0 0 1-.5 9z" /></svg>] : []),
  <svg key="user" {...sv}><circle cx="12" cy="8" r="4" /><path d="M4 21a8 8 0 0 1 16 0" /></svg>,
  <svg key="ads" {...sv}><rect x="3" y="5" width="18" height="14" rx="2" /><path d="M7 15V9l3 6V9" /><path d="M14 9h3M14 12h2M14 15h3" /></svg>,
  <svg key="switch" {...sv}><rect x="2" y="7" width="20" height="10" rx="5" /><circle cx="16" cy="12" r="3" /></svg>,
  <svg key="fx" {...sv}><path d="M7 7h11l-3-3" /><path d="M17 17H6l3 3" /></svg>,
  <svg key="bell" {...sv}><path d="M6 8a6 6 0 0 1 12 0c0 7 3 9 3 9H3s3-2 3-9" /><path d="M10.3 21a1.9 1.9 0 0 0 3.4 0" /></svg>,
  <svg key="version" {...sv}><path d="M12 3v12" /><path d="m7 10 5 5 5-5" /><path d="M5 21h14" /></svg>,
  <svg key="count" {...sv}><path d="M4 19V5" /><path d="M4 19h16" /><path d="M8 15v-4M12 15V8M16 15v-6" /></svg>,
];

/** Privacy as a reason to pick Nituva: what stays on the phone, what leaves and why, sync (Nituva Plus, 2.0), FAQ. */
export default async function YourDataPage({ params }: { params: Promise<{ lang: string }> }) {
  const { lang } = await params;
  const d = dicts[lang as Lang];
  const l = lang === 'pt' ? 'pt' : 'en';
  const pt = l === 'pt';
  const P = SAFETY_PAGE[l];
  const rows = BANK_COUNT_LIVE ? [...P.leaves.rows, BANK_COUNT_ROW[l]] : P.leaves.rows;
  const [h0, h1] = P.leaves.head;

  return (
    <>
      <Header d={d} home={`/${lang}`} scrollAt={220} />
      <main className="yd">
        <section className="yd-hero">
          <MeshGradient {...NIGHT} speed={0.6} />
          <div className="wrap yd-hero-inner">
            <div className="yd-hero-copy">
              <HeroIn i={0}><p className="kicker" data-th-start>{pt ? 'Privacidade' : 'Privacy'}</p></HeroIn>
              <HeroIn i={1}><h1 className="h2">{P.h1}</h1></HeroIn>
              <HeroIn i={2}><p className="lead">{P.lead}</p></HeroIn>
            </div>
            <HeroIn i={3} drift><SafeMap lang={l} /></HeroIn>
          </div>
        </section>

        {/* What stays: the phone in the middle, the kinds of data pinned around it. */}
        <section className="wrap yd-stays">
          <div className="yd-stays-copy">
            <h2 className="h2" data-th>{P.stays.title}</h2>
            <p className="lead">{P.stays.intro}</p>
          </div>
          <div className="yd-stays-stage">
            <figure className="yd-phone" data-th-branch>
              {/* eslint-disable-next-line @next/next/no-img-element */}
              <img src={`/screens/${lang}-dashboard.webp`} alt="" width={640} height={1391} loading="lazy" />
              <span className="yd-lock" aria-hidden="true"><Mark size={22} tone="dark" /></span>
            </figure>
            <ul className="yd-chips">
              {P.stays.items.map((t, i) => (
                <li key={t} className={`yd-chip c${i}`}><span className="safe-check"><Check size={12} /></span>{t}</li>
              ))}
            </ul>
          </div>
        </section>

        {/* What leaves: one card per service, the reason under it. */}
        <section className="yd-leaves">
          <div className="wrap">
            <div className="yd-head">
              <h2 className="h2" data-th>{P.leaves.title}</h2>
              <p className="lead">{P.leaves.intro}</p>
            </div>
            <ul className="yd-cards">
              {rows.map((r, i) => (
                <li key={r[0]} className="yd-leave">
                  <span className="yd-leave-icon">{LEAVE_ICONS[i] ?? LEAVE_ICONS[0]}</span>
                  <p className="yd-leave-what"><span className="sr-only">{h0}: </span>{r[0]}</p>
                  <p className="yd-leave-to"><span className="yd-to">{h1}</span> {r[1]}</p>
                  <p className="yd-leave-why">{r[2]}</p>
                </li>
              ))}
            </ul>
            <p className="yd-note"><Check size={16} /> {P.leaves.note}</p>
          </div>
        </section>

        {/* Sync (Nituva Plus, 2.0): two phones, one cloud that is yours. */}
        <section className="wrap yd-cloud-wrap">
          <div className="yd-cloud">
            <MeshGradient {...NIGHT} speed={0.4} />
            <div className="yd-cloud-copy">
              <span className="safe-badge">{P.cloud.badge}</span>
              <h2 className="h2" data-th>{P.cloud.title}</h2>
              <ul>{P.cloud.items.map((t) => <li key={t}>{t}</li>)}</ul>
            </div>
            <div className="yd-sync" aria-hidden="true">
              <div className="yd-sync-phone"><span>iPhone</span></div>
              <div className="yd-sync-cloud"><Cloud size={30} /><small>{pt ? 'Sua conta' : 'Your account'}</small></div>
              <div className="yd-sync-phone android"><span>Android</span></div>
            </div>
          </div>
        </section>

        {/* FAQ: intro on the left (sticky), questions on the right. */}
        <section className="wrap yd-faq">
          <div className="yd-faq-intro">
            <h2 className="h2" data-th>{P.faq.title}</h2>
            <p className="lead">{P.faq.intro}</p>
            <p className="yd-faq-contact">{P.faq.contact} <a href={`mailto:${CONTACT_EMAIL}`}>{CONTACT_EMAIL}</a></p>
          </div>
          <Faq items={P.faq.items} />
        </section>

        <section className="wrap yd-links">
          <a className="yd-link" href={`/${lang}/privacy`} data-th-end>
            <span>{P.policy}</span><Arrow size={20} />
          </a>
          <a className="yd-link" href="/delete-account">
            <span>{d.footer.deleteAccount}</span><Arrow size={20} />
          </a>
        </section>
        <Thread kind="page" />
      </main>
      <Footer d={d} />
    </>
  );
}
