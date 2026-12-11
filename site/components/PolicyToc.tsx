'use client';
import { useEffect, useState } from 'react';

/**
 * The policy's sections, with the one being read marked, and a bar that fills as you read.
 * At the end of the page the last sections are all on screen at once, so every one of them is marked.
 */
export function PolicyToc({ title, items }: { title: string; items: { id: string; label: string }[] }) {
  const [at, setAt] = useState(items[0]?.id);
  const [shown, setShown] = useState<string[]>([]);
  const [read, setRead] = useState(0);

  useEffect(() => {
    const els = items.map((i) => document.getElementById(i.id)).filter(Boolean) as HTMLElement[];
    const on = () => {
      const line = window.innerHeight * 0.3;
      let cur = els[0]?.id;
      for (const el of els) if (el.getBoundingClientRect().top < line) cur = el.id;
      setAt(cur);
      // At the bottom: mark every section on screen (below the 64 px header), not just the current one.
      const atEnd = window.scrollY + window.innerHeight >= document.documentElement.scrollHeight - 4;
      setShown(atEnd ? els.filter((el) => { const r = el.getBoundingClientRect(); return r.bottom > 96 && r.top < window.innerHeight - 48; }).map((el) => el.id) : []);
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
          <li key={i.id}><a href={`#${i.id}`} aria-current={at === i.id ? 'location' : undefined} data-on={at === i.id || shown.includes(i.id) ? '' : undefined}>{i.label}</a></li>
        ))}
      </ol>
    </nav>
  );
}
