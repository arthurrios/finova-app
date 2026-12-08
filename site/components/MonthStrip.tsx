'use client';
import { motion } from 'motion/react';
import { ChevronLeft, ChevronRight } from './icons';

/** The app's month selector: muted months, the current one bold with a magenta underline. */
export function MonthStrip({ months, active, onSelect, id, className }: { months: string[]; active: number; onSelect?: (i: number) => void; id: string; className?: string }) {
  const go = (i: number) => onSelect?.(Math.max(0, Math.min(months.length - 1, i)));
  return (
    <div className={`months ${className ?? ''}`}>
      <button className="months-arrow" onClick={() => go(active - 1)} aria-label="Previous month" tabIndex={onSelect ? 0 : -1} disabled={!onSelect}>
        <ChevronLeft size={16} />
      </button>
      <div className="months-track" role="group">
        {months.map((m, i) => (
          <button key={m} className="month-btn" aria-pressed={i === active} onClick={() => go(i)} tabIndex={onSelect ? 0 : -1} disabled={!onSelect}>
            {m}
            {i === active && (
              <motion.span layoutId={`underline-${id}`} className="month-underline" style={{ left: '30%', right: '30%' }} transition={{ type: 'tween', duration: 0.4, ease: [0.22, 1, 0.36, 1] }} />
            )}
          </button>
        ))}
      </div>
      <button className="months-arrow" onClick={() => go(active + 1)} aria-label="Next month" tabIndex={onSelect ? 0 : -1} disabled={!onSelect}>
        <ChevronRight size={16} />
      </button>
    </div>
  );
}
