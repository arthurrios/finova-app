'use client';
import { useRef } from 'react';
import { motion, useReducedMotion, useScroll, useSpring, useTransform, type MotionValue } from 'motion/react';
import type { Dict } from '@/lib/content';
import { formatMoney } from '@/lib/content';
import { Amount } from './Hide';

// First installment Sep 13, 2026; December is 4/12; the last is Aug 13, 2027.
const PT = ['SET', 'OUT', 'NOV', 'DEZ', 'JAN', 'FEV', 'MAR', 'ABR', 'MAI', 'JUN', 'JUL', 'AGO'];
const EN = ['SEP', 'OCT', 'NOV', 'DEC', 'JAN', 'FEB', 'MAR', 'APR', 'MAY', 'JUN', 'JUL', 'AUG'];

const NOW = 3; // 4/12

function Pip({ p, i, now }: { p: MotionValue<number>; i: number; now: boolean }) {
  const scaleY = useTransform(p, [i / 12, (i + 1) / 12], [0, 1], { clamp: true });
  return (
    <div className={`inst-pip ${now ? 'now' : ''}`}>
      <motion.i style={{ scaleY, opacity: i <= NOW ? 1 : 0.45 }} />
    </div>
  );
}

/** One purchase in 12 installments: the twelve months fill one by one as the section scrolls past. */
export function Installments({ d }: { d: Dict }) {
  const track = useRef<HTMLDivElement>(null);
  const reduce = useReducedMotion();
  const { scrollYProgress } = useScroll({ target: track, offset: ['start 90%', 'end 70%'] });
  // The card pins in the middle of the screen for a while (the spacer below it), so the months fill
  // slowly, one by one. A soft spring smooths the fill.
  const smooth = useSpring(scrollYProgress, { stiffness: 140, damping: 30, restDelta: 0.001 });
  const full = useTransform(smooth, (v) => (reduce ? 1 : v));
  const months = d.lang === 'pt' ? PT : EN;
  const total = d.installments.total;

  return (
    <section className="inst">
      <div className="inst-track" ref={track}>
      <div className="wrap inst-row">
        <div>
          <h2 className="h2">{d.installments.caption}</h2>
        </div>
        <div className="inst-card">
          <div className="inst-head">
            <div>
              <div className="inst-title">{d.installments.title}</div>
              <div className="inst-note">
                <Amount text={formatMoney(total, d)} /> {d.installments.note}
              </div>
            </div>
            <div className="inst-amount">
              <Amount value={d.installments.amount} d={d} />
              <span style={{ color: 'var(--gray500)', fontWeight: 400 }}>{d.lang === 'pt' ? ' / mês' : ' / month'}</span>
            </div>
          </div>
          <div className="inst-grid">
            {months.map((m, i) => (
              <div className="inst-cell" key={m}>
                <span className="inst-frac">{i + 1}/12</span>
                <Pip p={full} i={i} now={i === NOW} />
                <span className="inst-month">{m}</span>
              </div>
            ))}
          </div>
        </div>
      </div>
      <div className="inst-spacer" aria-hidden="true" />
      </div>
    </section>
  );
}

/** The same 12-month card on its own (feature page): it fills as it scrolls into view. */
export function InstallmentsCard({ d }: { d: Dict }) {
  const ref = useRef<HTMLDivElement>(null);
  const reduce = useReducedMotion();
  const { scrollYProgress } = useScroll({ target: ref, offset: ['start 85%', 'center 45%'] });
  const smooth = useSpring(scrollYProgress, { stiffness: 140, damping: 30, restDelta: 0.001 });
  const full = useTransform(smooth, (v) => (reduce ? 1 : v));
  const months = d.lang === 'pt' ? PT : EN;
  return (
    <div className="inst-card" ref={ref}>
      <div className="inst-head">
        <div>
          <div className="inst-title">{d.installments.title}</div>
          <div className="inst-note"><Amount text={formatMoney(d.installments.total, d)} /> {d.installments.note}</div>
        </div>
        <div className="inst-amount">
          <Amount value={d.installments.amount} d={d} />
          <span style={{ color: 'var(--gray500)', fontWeight: 400 }}>{d.lang === 'pt' ? ' / mês' : ' / month'}</span>
        </div>
      </div>
      <div className="inst-grid">
        {months.map((m, i) => (
          <div className="inst-cell" key={m}>
            <span className="inst-frac">{i + 1}/12</span>
            <Pip p={full} i={i} now={i === NOW} />
            <span className="inst-month">{m}</span>
          </div>
        ))}
      </div>
    </div>
  );
}
