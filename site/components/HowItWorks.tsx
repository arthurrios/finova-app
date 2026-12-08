'use client';
import { useRef, useState } from 'react';
import { AnimatePresence, motion, useMotionValueEvent, useReducedMotion, useScroll, useTransform, type MotionValue } from 'motion/react';
import type { Dict } from '@/lib/content';
import { MonthStrip } from './MonthStrip';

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
      <div className="wrap how-intro">
        <p className="kicker">{d.how.kicker}</p>
        <h2 className="h2">{d.how.title}</h2>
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
            <div className="phone">
              <div className="phone-screen">
                <div className="phone-island" aria-hidden="true" />
                {steps.map((x, i) => (
                  <motion.img
                    key={x.key}
                    src={`/screens/${d.lang}-${x.screen}.webp`}
                    alt={i === step ? x.alt : ''}
                    aria-hidden={i !== step}
                    width={640}
                    height={1391}
                    loading={i === 0 ? 'eager' : 'lazy'}
                    initial={false}
                    animate={{ opacity: i === step ? 1 : 0, scale: i === step || reduce ? 1 : 1.03, y: reduce ? 0 : i === step ? 0 : i < step ? -16 : 16 }}
                    transition={{ duration: dur + 0.1, ease }}
                  />
                ))}
              </div>
            </div>
          </div>
        </div>
      </div>
    </section>
  );
}
