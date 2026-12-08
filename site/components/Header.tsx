'use client';
import { useEffect, useRef, useState } from 'react';
import { motion, useScroll, useSpring } from 'motion/react';
import type { Dict } from '@/lib/content';
import { APP_STORE_URL } from '@/lib/content';
import { Logo } from './Logo';

const SECTIONS = ['how', 'novo', 'privacidade'] as const;

/**
 * The header: the app icon as the logo, the links in one pill with a marker that slides to the
 * link under the mouse (or to the section on screen), a PT/EN switch, and a thin magenta line
 * that fills as the page scrolls, the same line that runs down the page.
 */
export function Header({ d }: { d: Dict }) {
  const [scrolled, setScrolled] = useState(false);
  const [active, setActive] = useState(-1);
  const [hover, setHover] = useState(-1);
  const [mark, setMark] = useState<{ x: number; w: number } | null>(null);
  const links = useRef<(HTMLAnchorElement | null)[]>([]);
  const { scrollYProgress } = useScroll();
  const progress = useSpring(scrollYProgress, { stiffness: 200, damping: 40, restDelta: 0.001 });

  useEffect(() => {
    const on = () => {
      setScrolled(window.scrollY > window.innerHeight - 80);
      const mid = window.innerHeight * 0.4;
      let at = -1;
      SECTIONS.forEach((id, i) => { const el = document.getElementById(id); if (el && el.getBoundingClientRect().top < mid) at = i; });
      setActive(at);
    };
    on();
    window.addEventListener('scroll', on, { passive: true });
    return () => window.removeEventListener('scroll', on);
  }, []);

  const target = hover >= 0 ? hover : active;
  useEffect(() => {
    const el = target >= 0 ? links.current[target] : null;
    setMark(el ? { x: el.offsetLeft, w: el.offsetWidth } : null);
  }, [target]);

  const items = [d.nav.how, d.nav.new, d.nav.privacy];
  const other = d.lang === 'pt' ? 'en' : 'pt';

  return (
    <header className="header" data-scrolled={scrolled}>
      <div className="wrap header-inner">
        <a className="wordmark" href={`/${d.lang}`} aria-label="Nituva"><Logo tile /></a>
        <nav className="nav" aria-label="Main" onMouseLeave={() => setHover(-1)}>
          <span className="nav-mark" aria-hidden="true" style={mark ? { transform: `translateX(${mark.x}px)`, width: mark.w, opacity: 1 } : { opacity: 0 }} />
          {items.map((label, i) => (
            <a
              key={SECTIONS[i]}
              ref={(el) => { links.current[i] = el; }}
              href={`#${SECTIONS[i]}`}
              data-on={target === i}
              aria-current={active === i ? 'location' : undefined}
              onMouseEnter={() => setHover(i)}
            >
              {label}
            </a>
          ))}
        </nav>
        <div className="header-actions">
          <div className="lang-switch" role="group" aria-label={d.lang === 'pt' ? 'Idioma' : 'Language'}>
            <span className="lang-on" aria-current="true">{d.lang.toUpperCase()}</span>
            <a href={d.nav.otherHref} hrefLang={other === 'en' ? 'en' : 'pt-BR'} aria-label={d.nav.other}>{other.toUpperCase()}</a>
          </div>
          <a className="btn btn-dark btn-sm btn-get" href={APP_STORE_URL}>
            {d.nav.download}
            <svg width="14" height="14" viewBox="0 0 24 24" aria-hidden="true" fill="none" stroke="currentColor" strokeWidth="1.8" strokeLinecap="round" strokeLinejoin="round">
              <rect x="6" y="2.5" width="12" height="19" rx="3" />
              <path d="M10.5 18.5h3" />
            </svg>
          </a>
        </div>
      </div>
      <motion.span className="header-progress" aria-hidden="true" style={{ scaleX: progress }} />
    </header>
  );
}
