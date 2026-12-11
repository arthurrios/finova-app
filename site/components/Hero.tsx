'use client';
import dynamic from 'next/dynamic';
import { useEffect, useRef, useState } from 'react';
import { motion, useReducedMotion, useScroll, useTransform, useSpring, useMotionValue, type MotionValue } from 'motion/react';
import type { Dict } from '@/lib/content';
import { APP_STORE_URL, formatMoney } from '@/lib/content';
import { MeshGradient, PALETTES } from './MeshGradient';
import { Amount } from './Hide';
import { AppleLogo, Check, Phone } from './icons';
import { Orbit } from './Orbit';

const PhoneCanvas = dynamic(() => import('./three/Phone3D').then((m) => m.PhoneCanvas), { ssr: false });
const ease = [0.22, 1, 0.36, 1] as const;

/** True below 980px, where the phone sits under the text: there nothing may drift up, or it covers the buttons. */
function useStacked() {
  const [stacked, setStacked] = useState(false);
  useEffect(() => {
    const mq = window.matchMedia('(max-width: 979px)');
    const on = () => setStacked(mq.matches);
    on();
    mq.addEventListener('change', on);
    return () => mq.removeEventListener('change', on);
  }, []);
  return stacked;
}

/** A floating app part. Depth sets how far it drifts with scroll and pointer, so cards sit at different distances. */
function Float({ children, className, depth, scroll, mx, my, delay, stacked }: { children: React.ReactNode; className: string; depth: number; scroll: MotionValue<number>; mx: MotionValue<number>; my: MotionValue<number>; delay: number; stacked: boolean }) {
  const reduce = useReducedMotion();
  const y = useTransform(scroll, [0, 1], [0, stacked ? 0 : -260 * depth]);
  const px = useTransform(mx, (v) => v * 18 * depth);
  const py = useTransform(my, (v) => v * 12 * depth);
  const yy = useTransform([y, py] as MotionValue<number>[], ([a, b]) => (a as number) + (b as number));
  return (
    <motion.div
      className={`float ${className}`}
      style={reduce ? undefined : { x: px, y: yy }}
      initial={reduce ? false : { opacity: 0, scale: 0.92, filter: 'blur(6px)' }}
      animate={{ opacity: 1, scale: 1, filter: 'blur(0px)' }}
      transition={{ duration: 0.8, delay, ease }}
    >
      {children}
    </motion.div>
  );
}

export function Hero({ d }: { d: Dict }) {
  const ref = useRef<HTMLElement>(null);
  const reduce = useReducedMotion();
  const { scrollYProgress } = useScroll({ target: ref, offset: ['start start', 'end start'] });
  const progress = useSpring(scrollYProgress, { stiffness: 120, damping: 30 });
  const mx = useMotionValue(0);
  const my = useMotionValue(0);
  const pt = d.lang === 'pt';
  const stacked = useStacked();
  const copyY = useTransform(scrollYProgress, [0, 1], [0, stacked ? 0 : 120]);
  const copyO = useTransform(scrollYProgress, [0, 0.7], [1, 0]);

  const rise = (i: number) => (reduce ? {} : { initial: { opacity: 0, y: 16 }, animate: { opacity: 1, y: 0 }, transition: { duration: 0.7, delay: 0.1 + i * 0.08, ease } });

  return (
    <section
      className="hero"
      ref={ref}
      onPointerMove={(e) => {
        const r = e.currentTarget.getBoundingClientRect();
        mx.set(((e.clientX - r.left) / r.width) * 2 - 1);
        my.set(((e.clientY - r.top) / r.height) * 2 - 1);
      }}
    >
      <MeshGradient {...PALETTES.night} speed={1} />
      <div className="hero-fade" aria-hidden="true" />
      <div className="wrap hero-grid">
        <motion.div className="hero-copy" style={reduce ? undefined : { y: copyY, opacity: copyO }}>
          <motion.p className="eyebrow" {...rise(0)}>
            <span className="eyebrow-dot" />
            {d.hero.eyebrow}
          </motion.p>
          <motion.h1 className="h1" {...rise(1)}>{d.hero.title}</motion.h1>
          <motion.p className="lead" {...rise(2)}>{d.hero.body}</motion.p>
          <motion.div className="hero-actions" {...rise(3)}>
            <a className="btn btn-light" href={APP_STORE_URL}>
              <AppleLogo className="apple" />
              {d.hero.primary}
            </a>
            <a className="btn btn-glass" href="#how">{d.hero.secondary}</a>
          </motion.div>
          <motion.a className="hero-android" href={`/${d.lang}/android`} {...rise(4)}>
            <span className="hero-android-badge">Android</span>
            {d.lang === 'pt' ? 'Entre no teste no Google Play' : 'Join the closed test on Google Play'}
            <svg width="14" height="14" viewBox="0 0 24 24" aria-hidden="true" fill="none" stroke="currentColor" strokeWidth="2" strokeLinecap="round" strokeLinejoin="round"><path d="M5 12h14" /><path d="m13 6 6 6-6 6" /></svg>
          </motion.a>
        </motion.div>

        <div className="hero-stage">
          <Orbit className="hero-orbit" />
          <PhoneCanvas
            className="hero-canvas"
            screens={[`/screens/${d.lang}-dashboard.webp`]}
            screen={0}
            progress={progress}
            pose={(p) => ({ rx: 0.1 - p * 0.5, ry: -0.42 + p * 0.9, rz: 0.06 - p * 0.1, x: 0, y: stacked ? -0.02 : -0.02 + p * 0.5, s: 1 - p * 0.12 })}
            tint="#DA4BDD"
            logo={{ position: [0.62, 0.5, -2.4], scale: 0.42 }}
          />
          <Float className="f-inst" depth={1.2} scroll={scrollYProgress} mx={mx} my={my} stacked={stacked} delay={0.7}>
            <span className="f-icon"><Phone size={18} /></span>
            <span className="f-main">
              <b>{d.installments.title}</b>
              <small>{pt ? 'Parcela' : 'Installment'} 4/12</small>
            </span>
            <span className="f-amt"><Amount value={d.installments.amount} d={d} /><i className="tri down" /></span>
          </Float>
          <Float className="f-paid" depth={0.7} scroll={scrollYProgress} mx={mx} my={my} stacked={stacked} delay={0.85}>
            <span className="f-check"><Check size={14} /></span>
            {pt ? 'Fatura paga' : 'Statement paid'}
          </Float>
          <Float className="f-budget" depth={1.6} scroll={scrollYProgress} mx={mx} my={my} stacked={stacked} delay={1}>
            <span className="f-row"><b>{pt ? 'Lazer' : 'Fun'}</b><span className="num">{pt ? '62%' : '62%'}</span></span>
            <span className="f-bar"><motion.i initial={{ width: 0 }} animate={{ width: '62%' }} transition={{ duration: 1.1, delay: 1.2, ease }} /></span>
            <small><Amount text={formatMoney(pt ? 1178 : 248, d)} /> / <Amount text={formatMoney(pt ? 1900 : 400, d)} /></small>
          </Float>
          <Float className="f-wallet" depth={0.9} scroll={scrollYProgress} mx={mx} my={my} stacked={stacked} delay={1.15}>
            <span className="f-badge">{pt ? 'US$' : '€'}</span>
            <span className="f-main">
              <b>{d.v2.wallets.wallet}</b>
              <small><Amount text={pt ? 'US$ 1.945,00' : '€1,945.00'} /></small>
            </span>
            <span className="f-new">2.0</span>
          </Float>
        </div>
      </div>
    </section>
  );
}
