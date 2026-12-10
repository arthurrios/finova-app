'use client';
import { motion, useReducedMotion } from 'motion/react';
import type { Dict } from '@/lib/content';
import { SAFETY } from '@/lib/dataSafety';
import { MeshGradient, PALETTES } from './MeshGradient';
import { Mark } from './Logo';
import { Cloud, File, X, Check } from './icons';

const ease = [0.22, 1, 0.36, 1] as const;

/**
 * Privacy as a headline (home): a dark section with the three promises, a small map of where the
 * data goes (the PDF comes in and is read on the phone; there is no Nituva server; your own cloud
 * comes later), and an honest line on what does leave the phone.
 */
export function PrivacyHero({ d }: { d: Dict }) {
  const c = SAFETY[d.lang];
  const reduce = useReducedMotion();
  const rise = (i: number) => ({
    initial: reduce ? false : { opacity: 0, y: 16 },
    whileInView: { opacity: 1, y: 0 },
    viewport: { once: true, margin: '-80px' },
    transition: { duration: 0.6, ease, delay: i * 0.08 },
  });

  return (
    <section className="safe is-light" id="privacy">
      <MeshGradient {...PALETTES.blush} speed={0.5} />
      <div className="wrap safe-inner">
        <div className="safe-top">
          <motion.div className="safe-copy" {...rise(0)}>
            <p className="kicker">{c.kicker}</p>
            <h2 className="h2">{c.title}</h2>
            <p className="lead">{c.body}</p>
          </motion.div>

          <motion.div {...rise(1)}><SafeMap lang={d.lang} /></motion.div>
        </div>

        <ul className="safe-pillars">
          {c.pillars.map((p, i) => (
            <motion.li key={p.title} {...rise(i + 2)}>
              <span className="safe-check"><Check size={16} /></span>
              {p.tag && <span className="safe-tag">{p.tag}</span>}
              <h3>{p.title}</h3>
              <p>{p.body}</p>
            </motion.li>
          ))}
        </ul>

        <motion.div className="safe-soon" {...rise(5)}>
          <span className="safe-badge">{c.soon.badge}</span>
          <div>
            <h3>{c.soon.title}</h3>
            <p>{c.soon.body}</p>
          </div>
        </motion.div>

        <motion.p className="safe-leaves" {...rise(6)}>
          {c.leaves} <a href={`/${d.lang}/your-data`}>{c.more}</a>
        </motion.p>
      </div>
    </section>
  );
}

/** Where the data goes: the PDF comes in and is read on the phone; no Nituva server; your own cloud later. */
export function SafeMap({ lang }: { lang: 'pt' | 'en' }) {
  const c = SAFETY[lang];
  return (
    <div className="safe-map" aria-hidden="true">
      <div className="sm-node sm-pdf">
        <div className="sm-box"><File size={22} /></div>
        <span>{c.diagram.bank}</span>
      </div>
      <div className="sm-link sm-in"><i /><b className="sm-packet" /><em>{c.diagram.pdf}</em></div>
      <div className="sm-node sm-phone">
        <div className="sm-box on"><Mark size={36} tone="dark" /></div>
        <span>{c.diagram.phone}</span>
      </div>
      <div className="sm-link sm-cut"><i /><b className="sm-packet" /><X size={16} /></div>
      <div className="sm-node sm-server">
        <div className="sm-box off" />
        <span>{c.diagram.server}<br /><small>{c.diagram.none}</small></span>
      </div>
      <div className="sm-link sm-down"><i /></div>
      <div className="sm-node sm-cloud">
        <div className="sm-box soon"><Cloud size={22} /></div>
        <span>{c.diagram.cloud}<br /><small className="sm-soon">{c.diagram.soon}</small></span>
      </div>
    </div>
  );
}
