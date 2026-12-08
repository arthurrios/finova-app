'use client';
import { useRef, useState } from 'react';
import { AnimatePresence, motion, useMotionValueEvent, useReducedMotion, useScroll, useTransform, type MotionValue } from 'motion/react';
import type { Dict } from '@/lib/content';
import { MonthStrip } from './MonthStrip';
import dynamic from 'next/dynamic';
import { MeshGradient, PALETTES } from './MeshGradient';
import { PillReveal, BudgetRing } from './PillReveal';
import { useHide } from './Hide';

const PhoneCanvas = dynamic(() => import('./three/Phone3D').then((m) => m.PhoneCanvas), { ssr: false });

// One detail per step, taken from the screen it sits next to.
const CALLOUTS = {
  pt: [['Saldo no dia 31', 'R$ 82.897,62'], ['Essenciais', 'R$ 8.2k alocados'], ['Vence 03/12', 'R$ 1.719,62'], ['Celular novo', '5/12'], ['Fevereiro previsto', 'R$ 75.541,13']],
  en: [['Balance on the 31st', '$19,309.62'], ['Essentials', '$5.3k allocated'], ['Due 12/03', '$948.79'], ['New phone', '5/12'], ['February projected', '$11,269.26']],
} as const;

const ease = [0.22, 1, 0.36, 1] as const;

function ProgressBar({ progress, i, n }: { progress: MotionValue<number>; i: number; n: number }) {
  const scaleX = useTransform(progress, [i / n, (i + 1) / n], [0, 1], { clamp: true });
  return (
    <span>
      <motion.i style={{ scaleX }} />
    </span>
  );
}

/** Pinned phone. Scrolling walks through five real app screens; the month strip moves with them. */
export function HowItWorks({ d }: { d: Dict }) {
  const ref = useRef<HTMLDivElement>(null);
  const reduce = useReducedMotion();
  const { hidden } = useHide();
  const steps = d.how.steps;
  const n = steps.length;
  const [step, setStep] = useState(0);
  const { scrollYProgress } = useScroll({ target: ref, offset: ['start start', 'end end'] });

  useMotionValueEvent(scrollYProgress, 'change', (v) => {
    const i = Math.min(n - 1, Math.max(0, Math.floor(v * n)));
    if (i !== step) setStep(i);
  });

  // Months shown in the strip: the five around the story, current one from the step.
  const strip = d.months.map((m) => m.short);
  const activeMonth = Math.max(0, strip.indexOf(steps[step].month));
  const s = steps[step];
  const dur = reduce ? 0 : 0.45;

  return (
    <section className="how" id="how">
      <MeshGradient {...PALETTES.dawn} speed={0.6} />
      <div className="wrap how-intro">
        <div className="how-intro-copy">
          <p className="kicker">{d.how.kicker}</p>
          <h2 className="h2">{d.how.title}</h2>
        </div>
        <PillReveal>{(open) => <BudgetRing open={open} hidden={hidden} {...(d.lang === 'pt'
          ? { total: 'R$23.0k', used: { share: 15522.22 / 23000, text: 'R$15.5k' }, unallocated: 'R$10.4k', allocated: 1 - 10396 / 23000, labels: { total: 'Orçamento total', used: 'Usado', unallocated: 'Não alocado' } }
          : { total: '$11.0k', used: { share: 7643.21 / 11000, text: '$7.6k' }, unallocated: '$3.4k', allocated: 1 - 3361 / 11000, labels: { total: 'Total budget', used: 'Used', unallocated: 'Unallocated' } })} />}</PillReveal>
      </div>
      <div className="how-track" ref={ref} style={{ height: `${n * 90}vh` }}>
        <div className="how-sticky wrap">
          <div className="how-left">
            <MonthStrip id="how" months={strip} active={activeMonth} className="how-months" />
            <div className="how-steps" aria-live="polite">
              <AnimatePresence mode="wait" initial={false}>
                <motion.div
                  key={s.key}
                  className="how-step"
                  initial={{ opacity: 0, y: reduce ? 0 : 12 }}
                  animate={{ opacity: 1, y: 0 }}
                  exit={{ opacity: 0, y: reduce ? 0 : -8 }}
                  transition={{ duration: dur, ease }}
                >
                  <p className="how-step-index">
                    {String(step + 1).padStart(2, '0')} / {String(n).padStart(2, '0')}
                  </p>
                  <h3 className="h2">{s.title}</h3>
                  <p className="body" style={{ maxWidth: '30rem' }}>{s.body}</p>
                </motion.div>
              </AnimatePresence>
            </div>
            <div className="how-progress" aria-hidden="true">
              {steps.map((x, i) => (
                <ProgressBar key={x.key} progress={scrollYProgress} i={i} n={n} />
              ))}
            </div>
          </div>
          <div className="how-right">
            <PhoneCanvas
              className="how-canvas"
              fov={27}
              screens={steps.map((x) => `/screens/${d.lang}-${x.screen}.webp`)}
              screen={step}
              progress={scrollYProgress}
              pose={(p) => ({ rx: 0.06, ry: Math.sin(p * Math.PI * 2.5) * 0.32, rz: Math.sin(p * Math.PI * 1.5) * 0.04, x: 0, y: 0, s: 1.02 })}
              tint="#DA4BDD"
              shadow
            />
            <AnimatePresence mode="wait" initial={false}>
              <motion.div
                key={s.key}
                className={`callout callout-${step % 2 ? 'left' : 'right'}`}
                initial={{ opacity: 0, y: reduce ? 0 : 16, scale: reduce ? 1 : 0.94 }}
                animate={{ opacity: 1, y: 0, scale: 1 }}
                exit={{ opacity: 0, y: reduce ? 0 : -10 }}
                transition={{ duration: dur + 0.1, delay: reduce ? 0 : 0.25, ease }}
              >
                <span className="callout-label">{CALLOUTS[d.lang][step][0]}</span>
                <b className="num">{CALLOUTS[d.lang][step][1]}</b>
              </motion.div>
            </AnimatePresence>
          </div>
        </div>
      </div>
    </section>
  );
}
