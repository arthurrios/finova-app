'use client';
import { useRef } from 'react';
import { motion, useInView, useReducedMotion } from 'motion/react';
import type { Dict } from '@/lib/content';
import { useHide } from './Hide';
import { AnimatedAmount } from './AnimatedAmount';
import { Eye, EyeOff } from './icons';
import { Mark } from './Logo';
import { PillReveal, HistoryBars } from './PillReveal';

const ease = [0.22, 1, 0.36, 1] as const;

/** Three balance cards stacked like the app's month cards; the eye hides every amount on the page. */
function HideArt({ d }: { d: Dict }) {
  const { hidden, toggle } = useHide();
  return (
    <div className="fart fart-hide">
      <div className="stack-card s3" />
      <div className="stack-card s2" />
      <div className="stack-card s1">
        <div className="sc-top">
          <span className="sc-period">{d.months[1].label.split(' / ')[0]} <i>/ {d.months[1].label.split(' / ')[1]}</i></span>
          <button className="bc-icon-btn" onClick={toggle} aria-pressed={hidden} aria-label={hidden ? d.hero.show : d.hero.hide}>
            {hidden ? <Eye size={18} /> : <EyeOff size={18} />}
          </button>
        </div>
        <span className="sc-label">{d.hero.cardBalance} 31</span>
        <b className={`sc-amt ${hidden ? 'is-hidden' : ''}`}><AnimatedAmount value={d.months[1].balance} d={d} duration={0} /></b>
        <span className="sc-bar"><i /></span>
      </div>
    </div>
  );
}

/** Two coins and the market line between them. The line draws itself, the amount counts in. */
function FxArt({ d }: { d: Dict }) {
  const ref = useRef<HTMLDivElement>(null);
  const seen = useInView(ref, { once: true, amount: 0.6 });
  const reduce = useReducedMotion();
  const pt = d.lang === 'pt';
  return (
    <div className="fart fart-fx" ref={ref}>
      <div className="coin coin-eur"><span>€</span></div>
      <svg className="fx-line" viewBox="0 0 200 80" aria-hidden="true">
        <path d="M0 60 C 20 58, 30 40, 50 44 S 80 62, 100 46 S 140 20, 160 26 S 190 14, 200 10" fill="none" stroke="rgba(15,15,15,0.12)" strokeWidth="1" />
        <motion.path d="M0 60 C 20 58, 30 40, 50 44 S 80 62, 100 46 S 140 20, 160 26 S 190 14, 200 10" fill="none" stroke="#DA4BDD" strokeWidth="2.5" strokeLinecap="round" initial={{ pathLength: reduce ? 1 : 0 }} animate={seen ? { pathLength: 1 } : {}} transition={{ duration: 1.4, ease }} />
      </svg>
      <div className="coin coin-local"><span>{pt ? 'R$' : '$'}</span></div>
      <div className="fx-result">
        <span className="fx-from num">{d.features.fx.from} →</span>
        <b className="fx-to">≈ <AnimatedAmount value={seen ? (pt ? 25942.95 : 4864.5) : 0} d={d} duration={1.4} /></b>
        <span className="fx-rate num">{d.features.fx.rateLabel}</span>
      </div>
    </div>
  );
}

/** The real app on iPad and iPhone. */
function DevicesArt({ d }: { d: Dict }) {
  const reduce = useReducedMotion();
  const ref = useRef<HTMLDivElement>(null);
  const seen = useInView(ref, { once: true, amount: 0.4 });
  return (
    <div className="fart fart-dev" ref={ref}>
      <motion.div className="ipad" initial={reduce ? false : { rotateX: 18, rotateZ: -6, y: 20, opacity: 0 }} animate={seen ? { rotateX: 8, rotateZ: -4, y: 0, opacity: 1 } : {}} transition={{ duration: 0.9, ease }}>
        <img src={`/screens/${d.lang}-ipad-dashboard.webp`} alt={d.lang === 'pt' ? 'O app no iPad' : 'The app on iPad'} width={900} height={1172} />
      </motion.div>
      <motion.div className="iphone" initial={reduce ? false : { y: 40, opacity: 0 }} animate={seen ? { y: 0, opacity: 1 } : {}} transition={{ duration: 0.9, delay: 0.15, ease }}>
        <img src={`/screens/${d.lang}-dashboard.webp`} alt={d.lang === 'pt' ? 'O app no iPhone' : 'The app on iPhone'} width={640} height={1391} />
      </motion.div>
      <motion.div className="duo-closed" initial={reduce ? false : { y: 40, opacity: 0 }} animate={seen ? { y: 0, opacity: 1 } : {}} transition={{ duration: 0.9, delay: 0.3, ease }}>
        <img src={`/screens/${d.lang}-duo-closed.webp`} alt={d.lang === 'pt' ? 'O app no iPhone Duo fechado' : 'The app on iPhone Duo, closed'} width={520} height={757} />
      </motion.div>
      <motion.div className="duo-open" initial={reduce ? false : { y: 50, rotateX: 20, opacity: 0 }} animate={seen ? { y: 0, rotateX: 6, opacity: 1 } : {}} transition={{ duration: 1, delay: 0.45, ease }}>
        <img src={`/screens/${d.lang}-duo-open.webp`} alt={d.lang === 'pt' ? 'O app no iPhone Duo aberto' : 'The app on iPhone Duo, open'} width={1100} height={774} />
        <span className="duo-crease" aria-hidden="true" />
      </motion.div>
    </div>
  );
}

export function Features({ d }: { d: Dict }) {
  const t = d.features;
  return (
    <section className="feats">
      <div className="wrap">
        <div className="feats-top">
          <div className="feats-head">
            <Mark size={28} />
            <h2 className="h2">{t.title}</h2>
          </div>
          <PillReveal>{(open) => <HistoryBars open={open} months={d.lang === 'pt' ? ['Dez', 'Jan', 'Fev', 'Mar', 'Abr', 'Mai', 'Jun', 'Jul', 'Ago', 'Set', 'Out', 'Nov'] : ['Dec', 'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov']} label={d.lang === 'pt' ? 'Histórico: gastos de 12 meses comparados ao plano' : 'History: 12 months of spending against the plan'} />}</PillReveal>
        </div>
        <div className="feats-grid">
          <div className="feat">
            <HideArt d={d} />
            <h3 className="h3">{t.hide.title}</h3>
            <p className="body">{t.hide.body}</p>
          </div>
          <div className="feat">
            <FxArt d={d} />
            <h3 className="h3">{t.fx.title}</h3>
            <p className="body">{t.fx.body}</p>
          </div>
          <div className="feat">
            <DevicesArt d={d} />
            <h3 className="h3">{t.devices.title}</h3>
            <p className="body">{t.devices.body}</p>
          </div>
        </div>
      </div>
    </section>
  );
}
