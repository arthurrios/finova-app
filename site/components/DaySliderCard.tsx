'use client';
import { useEffect, useRef, useState } from 'react';
import { animate, motion, useMotionValue, useMotionValueEvent, useReducedMotion, useTransform } from 'motion/react';
import type { Dict } from '@/lib/content';
import { formatMoney } from '@/lib/content';
import { useHide } from './Hide';

/**
 * The month card from the app's dashboard (MonthBudgetCard + DaySlider): drag the slider to any day
 * and the card shows the balance on that day. The entries below make December end on the same
 * figure as the screenshot (R$ 82.897,62 / $19,309.62); the card bill is the one in step 3.
 */
type Month = { start: number; used: number; limit: number; title: string; year: string; label: (d: number) => string; usedL: string; limitL: string; moves: [number, number][] };

const MONTH: Record<'pt' | 'en', Month> = {
  pt: {
    start: 79512.4, used: 10807.19, limit: 16000, title: 'DEZ', year: '/ 2026',
    label: (d: number) => `Saldo no dia ${d}`, usedL: 'Usado', limitL: 'Limite',
    moves: [[3, -1719.62], [5, 12400], [10, -3200], [15, -1150], [18, -890.4], [22, -2054.76]],
  },
  en: {
    start: 18412.3, used: 5051.38, limit: 8600, title: 'DEC', year: '/ 2026',
    label: (d: number) => `Balance on the ${d}${ord(d)}`, usedL: 'Used', limitL: 'Limit',
    moves: [[3, -948.79], [5, 4800], [10, -1850], [15, -620], [18, -286.91], [22, -196.98]],
  },
};

function ord(d: number) {
  if (d % 100 >= 11 && d % 100 <= 13) return 'th';
  return ['th', 'st', 'nd', 'rd'][d % 10] ?? 'th';
}

const DAYS = 31;

export function DaySliderCard({ d }: { d: Dict }) {
  const m = MONTH[d.lang];
  const reduce = useReducedMotion();
  const { hidden } = useHide();
  const track = useRef<HTMLDivElement>(null);
  const pos = useMotionValue(1); // 0..1 along the track; day = 1 + pos * 30
  const [day, setDay] = useState(DAYS);
  const [shown, setShown] = useState(balanceOn(DAYS));
  const [drag, setDrag] = useState(false);
  const [tip, setTip] = useState(false);
  const user = useRef(false);

  function balanceOn(x: number) {
    return m.moves.reduce((b: number, [at, v]) => (at <= x ? b + v : b), m.start);
  }

  useMotionValueEvent(pos, 'change', (v) => {
    const x = Math.round(v * (DAYS - 1)) + 1;
    setDay((old) => (old === x ? old : x));
  });

  // The number rolls to the new balance, like the app's AnimatedNumberLabel.
  useEffect(() => {
    const target = balanceOn(day);
    if (reduce) { setShown(target); return; }
    const c = animate(shown, target, { duration: 0.35, ease: [0.22, 1, 0.36, 1], onUpdate: setShown });
    return () => c.stop();
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [day]);

  // A short demo, as a thumb would do it: back to the 1st, stop on payday, then on to the 31st.
  useEffect(() => {
    if (reduce) return;
    let stop = false;
    const steps: [number, number, number][] = [[1, 1.4, 700], [5, 0.7, 900], [15, 0.9, 700], [31, 1.1, 2200]];
    (async () => {
      await wait(900);
      while (!stop && !user.current) {
        for (const [to, dur, pause] of steps) {
          if (stop || user.current) return;
          setTip(true);
          await animate(pos, (to - 1) / (DAYS - 1), { duration: dur, ease: [0.45, 0, 0.2, 1] });
          setTip(false);
          await wait(pause);
        }
      }
    })();
    return () => { stop = true; };
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [reduce]);

  function fromPointer(clientX: number) {
    const r = track.current!.getBoundingClientRect();
    const v = Math.min(1, Math.max(0, (clientX - r.left) / r.width));
    pos.set(Math.round(v * (DAYS - 1)) / (DAYS - 1));
  }
  function down(e: React.PointerEvent) {
    user.current = true;
    pos.stop();
    setDrag(true); setTip(true);
    (e.currentTarget as HTMLElement).setPointerCapture(e.pointerId);
    fromPointer(e.clientX);
  }
  function move(e: React.PointerEvent) { if (drag) fromPointer(e.clientX); }
  function up() {
    setDrag(false); setTip(false);
    // Snaps to the last day when close, as the app does.
    if (pos.get() * (DAYS - 1) + 1 >= DAYS - 1) animate(pos, 1, { duration: 0.3 });
  }
  function key(e: React.KeyboardEvent) {
    const step = e.key === 'ArrowRight' || e.key === 'ArrowUp' ? 1 : e.key === 'ArrowLeft' || e.key === 'ArrowDown' ? -1 : 0;
    if (!step) return;
    e.preventDefault();
    user.current = true;
    pos.stop();
    pos.set(Math.min(DAYS - 1, Math.max(0, day - 1 + step)) / (DAYS - 1));
  }

  const left = useTransform(pos, (v) => `${v * 100}%`);
  const usedShare = Math.min(1, m.used / m.limit);
  const mask = hidden ? '••••••' : null;

  return (
    <div className="dcard">
      <div className="dcard-head">
        <span className="dcard-month">{m.title} <i>{m.year}</i></span>
      </div>
      <div className="dcard-label">{m.label(day)}</div>
      <div className="dcard-value num">{mask ?? formatMoney(shown, d)}</div>
      <div
        className="dslider"
        ref={track}
        role="slider"
        tabIndex={0}
        aria-label={d.lang === 'pt' ? 'Dia do mês' : 'Day of the month'}
        aria-valuemin={1}
        aria-valuemax={DAYS}
        aria-valuenow={day}
        aria-valuetext={`${m.label(day)}: ${formatMoney(balanceOn(day), d)}`}
        data-drag={drag}
        onPointerDown={down}
        onPointerMove={move}
        onPointerUp={up}
        onPointerCancel={up}
        onKeyDown={key}
      >
        <span className="dslider-track" />
        <motion.span className="dslider-fill" style={{ width: left }} />
        <span className="dslider-ticks" aria-hidden="true">
          {Array.from({ length: DAYS }, (_, i) => (
            <i key={i} data-on={i + 1 === day} style={{ left: `${(i / (DAYS - 1)) * 100}%` }} />
          ))}
        </span>
        <motion.span className="dslider-thumb" style={{ left }}>
          <motion.span
            className="dslider-tip"
            initial={false}
            animate={{ opacity: tip ? 1 : 0, y: tip ? 0 : 4 }}
            transition={{ duration: 0.18 }}
          >
            {day}
          </motion.span>
        </motion.span>
      </div>
      <div className="dcard-foot">
        <div><span>{m.usedL}</span><b className="num">{mask ?? formatMoney(m.used, d)}</b></div>
        <div className="dcard-r"><span>{m.limitL}</span><b className="num">{mask ?? formatMoney(m.limit, d)}</b></div>
      </div>
      <span className="dcard-bar" aria-hidden="true"><i style={{ width: `${usedShare * 100}%` }} /></span>
    </div>
  );
}

function wait(ms: number) {
  return new Promise((r) => setTimeout(r, ms));
}
