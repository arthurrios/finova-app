'use client';
import { useId, useState } from 'react';

/**
 * Questions and answers: each question is a button (Enter or Space opens it), the answer
 * slides open with a grid-rows transition, and a plus turns into a minus. One open at a time.
 */
export function Faq({ items, first = 0 }: { items: [string, string][]; first?: number }) {
  const [open, setOpen] = useState<number>(first);
  const base = useId();
  return (
    <div className="faq">
      {items.map(([q, a], i) => {
        const on = open === i;
        const id = `${base}-${i}`;
        return (
          <div className="faq-item" data-open={on} key={q}>
            <h3 className="faq-q">
              <button type="button" aria-expanded={on} aria-controls={id} onClick={() => setOpen(on ? -1 : i)}>
                <span>{q}</span>
                <span className="faq-plus" aria-hidden="true"><i /><i /></span>
              </button>
            </h3>
            <div className="faq-a" id={id} role="region" aria-label={q} inert={!on}>
              <div><p>{a}</p></div>
            </div>
          </div>
        );
      })}
    </div>
  );
}
