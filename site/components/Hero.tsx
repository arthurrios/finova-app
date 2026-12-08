'use client';
import { useEffect, useState } from 'react';
import { motion, useReducedMotion } from 'motion/react';
import type { Dict } from '@/lib/content';
import { APP_STORE_URL } from '@/lib/content';
import { MonthStrip } from './MonthStrip';
import { AnimatedAmount } from './AnimatedAmount';
import { Amount, useHide } from './Hide';
import { AppleLogo, Eye, EyeOff, Phone, Repeat, Briefcase } from './icons';

const ease = [0.22, 1, 0.36, 1] as const;

export function Hero({ d }: { d: Dict }) {
  const reduce = useReducedMotion();
  const [active, setActive] = useState(reduce ? 1 : 0);
  const { hidden, toggle } = useHide();

  // On load the strip moves from last month to this month, like opening the app.
  useEffect(() => {
    if (reduce) return;
    const t = setTimeout(() => setActive(1), 650);
    return () => clearTimeout(t);
  }, [reduce]);

  const m = d.months[active];
  const ratio = Math.min(1, m.used / m.limit);
  const lastDay = [30, 31, 31, 28, 31][active];
  const inst = 3 + active; // the phone bought in October shows 3/12 in November
  const rise = (i: number) =>
    reduce ? {} : { initial: { opacity: 0, y: 12 }, animate: { opacity: 1, y: 0 }, transition: { duration: 0.5, delay: 0.05 + i * 0.06, ease } };

  return (
    <section className="hero">
      <div className="wrap hero-grid">
        <div className="hero-copy">
          <motion.p className="eyebrow" {...rise(0)}>
            <span className="eyebrow-dot" />
            {d.hero.eyebrow}
          </motion.p>
          <motion.h1 className="h1" {...rise(1)}>{d.hero.title}</motion.h1>
          <motion.p className="lead" {...rise(2)}>{d.hero.body}</motion.p>
          <motion.div className="hero-actions" {...rise(3)}>
            <a className="btn btn-dark" href={APP_STORE_URL}>
              <AppleLogo className="apple" />
              {d.hero.primary}
            </a>
            <a className="btn btn-ghost" href="#how">{d.hero.secondary}</a>
          </motion.div>
        </div>

        <motion.div className="stage" initial={reduce ? false : { opacity: 0, y: 16 }} animate={{ opacity: 1, y: 0 }} transition={{ duration: 0.6, delay: 0.15, ease }}>
          <MonthStrip id="hero" months={d.months.map((x) => x.short)} active={active} onSelect={setActive} />
          <div className="balance-card" style={{ marginTop: 12 }}>
            <div className="bc-top">
              <div className="bc-period">
                {m.label.split(' / ')[0]} <span>/ {m.label.split(' / ')[1]}</span>
              </div>
              <div className="bc-icons">
                {m.projected && <span className="bc-tag">{d.hero.projected}</span>}
                <button className="bc-icon-btn" onClick={toggle} aria-label={hidden ? d.hero.show : d.hero.hide} aria-pressed={hidden}>
                  {hidden ? <Eye size={18} /> : <EyeOff size={18} />}
                </button>
              </div>
            </div>
            <div className="bc-body">
              <p className="bc-label">
                {d.hero.cardBalance} {lastDay}
              </p>
              <p className="bc-balance">
                <AnimatedAmount value={m.balance} d={d} from={0} duration={active === 1 && !reduce ? 1.2 : 0.7} />
              </p>
            </div>
            <div className="bc-slider" aria-hidden="true">
              {/* The app's day slider: the balance shown is for the last day, so the knob sits at the end. */}
              <motion.div className="bc-slider-fill" initial={reduce ? false : { width: '0%' }} animate={{ width: '100%' }} transition={{ duration: 1.2, delay: 0.3, ease }} />
              <motion.div className="bc-knob" initial={reduce ? false : { left: '0%' }} animate={{ left: '100%' }} transition={{ duration: 1.2, delay: 0.3, ease }} />
            </div>
            <dl className="bc-foot">
              <div>
                <dt>{d.hero.used}</dt>
                <dd><AnimatedAmount value={m.used} d={d} duration={0.7} /></dd>
              </div>
              <div className="right">
                <dt>{d.hero.limit}</dt>
                <dd><AnimatedAmount value={m.limit} d={d} duration={0.7} /></dd>
              </div>
            </dl>
            <div className="bc-bar">
              <motion.div className={`bc-bar-fill ${ratio > 0.95 ? 'over' : ''}`} initial={{ width: 0 }} animate={{ width: `${ratio * 100}%` }} transition={{ duration: 0.8, ease }} />
            </div>
          </div>

          <div className="entries" aria-label="Lançamentos">
            <div className="entries-head">
              <span>{d.lang === 'pt' ? 'LANÇAMENTOS' : 'TRANSACTIONS'}</span>
              <span className="entries-count num">{18 + active * 2}</span>
            </div>
            <div className="entry">
              <span className="entry-icon"><Phone size={18} /></span>
              <div>
                <div className="entry-title">{d.installments.title}</div>
                <div className="entry-sub num">03/{['11', '12', '01', '02', '03'][active]}</div>
              </div>
              <div className="entry-amount">
                <Amount value={d.installments.amount} d={d} />
                <i className="tri down" />
                <small className="num">({inst}/12)</small>
              </div>
            </div>
            <div className="entry">
              <span className="entry-icon"><Repeat size={18} /></span>
              <div>
                <div className="entry-title">{d.lang === 'pt' ? 'Academia' : 'Gym membership'}</div>
                <div className="entry-sub num">05/{['11', '12', '01', '02', '03'][active]}</div>
              </div>
              <div className="entry-amount">
                <Amount value={d.lang === 'pt' ? 129.9 : 24.99} d={d} />
                <i className="tri down" />
              </div>
            </div>
            <div className="entry">
              <span className="entry-icon"><Briefcase size={18} /></span>
              <div>
                <div className="entry-title">{d.lang === 'pt' ? 'Salário – Acme Inc.' : 'Salary – Acme GmbH'}</div>
                <div className="entry-sub num">01/{['11', '12', '01', '02', '03'][active]}</div>
              </div>
              <div className="entry-amount">
                <Amount value={d.lang === 'pt' ? 28825.5 : 4864.5} d={d} />
                <i className="tri up" />
              </div>
            </div>
          </div>
          <p className="hero-hint">{d.hero.hint}</p>
        </motion.div>
      </div>
    </section>
  );
}
