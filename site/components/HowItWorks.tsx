'use client';
import { useMemo, useRef, useState } from 'react';
import { AnimatePresence, motion, useMotionValueEvent, useReducedMotion, useScroll, useTransform, type MotionValue } from 'motion/react';
import type { Dict } from '@/lib/content';
import { MonthStrip } from './MonthStrip';
import dynamic from 'next/dynamic';
import { MeshGradient, PALETTES } from './MeshGradient';
import { PillReveal, BudgetRing } from './PillReveal';
import { useHide } from './Hide';
import { liveDashboard, dayText, type LiveControl } from './three/liveDashboard';
import { liveCategories } from './three/liveCategories';

const PhoneCanvas = dynamic(() => import('./three/Phone3D').then((m) => m.PhoneCanvas), { ssr: false });

// One detail per step, taken from the screen it sits next to.
const CALLOUTS = {
  pt: [['Saldo no dia 31', 'R$ 71.718,30'], ['Essenciais', 'R$ 8.2k alocados'], ['Vence 13/12', 'R$ 1.799,49'], ['Celular novo', '4/12'], ['Fevereiro previsto', 'R$ 68.183,96']],
  en: [['Balance on the 31st', '$14,575.69'], ['Essentials', '$5.3k allocated'], ['Due 12/13', '$1,184.41'], ['New phone', '4/12'], ['February projected', '$9,000.59']],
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
  // Steps 1 and 2 are drawn live inside the phone: the day slider, and the budget ring picking slices.
  const control = useRef<LiveControl>({ day: null });
  const [kbDay, setKbDay] = useState(31);
  const live = useMemo(() => ({ 0: liveDashboard(d.lang, !!reduce, control.current), 1: liveCategories(d.lang, !!reduce) }), [d.lang, reduce]);

  return (
    <section className="how" id="how">
      <MeshGradient {...PALETTES.dawn} speed={0.6} />
      <div className="wrap how-intro">
        <div className="how-intro-copy">
          <p className="kicker">{d.how.kicker}</p>
          <h2 className="h2">{d.how.title}</h2>
        </div>
        <PillReveal>{(open) => <BudgetRing open={open} hidden={hidden} lang={d.lang} />}</PillReveal>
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
            {step === 0 && (
              // The day slider for keyboards and screen readers; the phone shows what it picks.
              <input
                type="range"
                className="how-day"
                min={1}
                max={31}
                value={kbDay}
                aria-label={d.lang === 'pt' ? 'Dia do mês no cartão' : 'Day of the month on the card'}
                aria-valuetext={dayText(d.lang, kbDay)}
                onChange={(e) => { const v = Number(e.target.value); setKbDay(v); control.current.day = v; }}
                onFocus={() => { control.current.day = kbDay; }}
                onBlur={() => { control.current.day = null; }}
              />
            )}
            <PhoneCanvas
              className="how-canvas"
              fov={27}
              screens={steps.map((x) => `/screens/${d.lang}-${x.screen}.webp`)}
              live={live}
              screen={step}
              progress={scrollYProgress}
              pose={(p) => ({ rx: 0.06, ry: Math.sin(p * Math.PI * 2.5) * 0.32, rz: Math.sin(p * Math.PI * 1.5) * 0.04, x: 0, y: 0, s: 1.02 })}
              tint="#DA4BDD"
              shadow
            />
            <AnimatePresence mode="wait" initial={false}>
              {step > 0 && <motion.div
                key={s.key}
                className={`callout callout-${step % 2 ? 'left' : 'right'}`}
                initial={{ opacity: 0, y: reduce ? 0 : 16, scale: reduce ? 1 : 0.94 }}
                animate={{ opacity: 1, y: 0, scale: 1 }}
                exit={{ opacity: 0, y: reduce ? 0 : -10 }}
                transition={{ duration: dur + 0.1, delay: reduce ? 0 : 0.25, ease }}
              >
                <span className="callout-label">{CALLOUTS[d.lang][step][0]}</span>
                <b className="num">{CALLOUTS[d.lang][step][1]}</b>
              </motion.div>}
            </AnimatePresence>
          </div>
        </div>
      </div>
    </section>
  );
}
