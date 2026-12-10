'use client';
import { useEffect, useState } from 'react';

/** The policy's sections, with the one being read marked, and a bar that fills as you read. */
export function PolicyToc({ title, items }: { title: string; items: { id: string; label: string }[] }) {
  const [at, setAt] = useState(items[0]?.id);
  const [read, setRead] = useState(0);

  useEffect(() => {
    const els = items.map((i) => document.getElementById(i.id)).filter(Boolean) as HTMLElement[];
    const on = () => {
      const line = window.innerHeight * 0.3;
      let cur = els[0]?.id;
      for (const el of els) if (el.getBoundingClientRect().top < line) cur = el.id;
      setAt(cur);
      const first = els[0], last = els[els.length - 1];
      if (first && last) {
        const top = first.getBoundingClientRect().top + window.scrollY - line;
        const end = last.getBoundingClientRect().bottom + window.scrollY - window.innerHeight;
        setRead(Math.min(1, Math.max(0, (window.scrollY - top) / Math.max(1, end - top))));
      }
    };
    on();
    window.addEventListener('scroll', on, { passive: true });
    window.addEventListener('resize', on);
    return () => { window.removeEventListener('scroll', on); window.removeEventListener('resize', on); };
  }, [items]);

  return (
    <nav className="policy-toc" aria-label={title}>
      <p className="policy-toc-title">{title}</p>
      <div className="policy-toc-bar" aria-hidden="true"><i style={{ transform: `scaleY(${read})` }} /></div>
      <ol>
        {items.map((i) => (
          <li key={i.id}><a href={`#${i.id}`} aria-current={at === i.id ? 'location' : undefined}>{i.label}</a></li>
        ))}
      </ol>
    </nav>
  );
}
