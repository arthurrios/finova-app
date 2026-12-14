'use client';
import { useEffect, useId, useRef, useState } from 'react';
import { AnimatePresence, motion, useScroll, useSpring } from 'motion/react';
import type { Dict } from '@/lib/content';
import { APP_STORE_URL } from '@/lib/content';
import { FEATURES, STATUS_LABEL } from '@/lib/features';
import { Logo } from './Logo';
import { FeatureIcon } from './FeatureIcon';

const SECTIONS = ['how', 'privacy', 'new'] as const;

/** Where a feature in the menu goes: its page, or nothing yet (draft: the page is not built). */
const featureHref = (lang: string, f: (typeof FEATURES)[number]) =>
  f.href ? `/${lang}/${f.href}` : f.ready ? `/${lang}/features/${f.slug}` : null;

function FeatureList({ d, onPick }: { d: Dict; onPick?: () => void }) {
  const l = d.lang;
  return (
    <ul className="fm-list">
      {FEATURES.map((f) => {
        const href = featureHref(l, f);
        const status = STATUS_LABEL[f.status][l];
        const inner = (
          <>
            <span className="fm-icon"><FeatureIcon name={f.icon} /></span>
            <span className="fm-text">
              <span className="fm-title">{f.title[l]}{status && <span className="fm-status">{status}</span>}</span>
              <span className="fm-blurb">{f.blurb[l]}</span>
            </span>
          </>
        );
        return (
          <li key={f.slug}>
            {href ? <a className="fm-item" href={href} onClick={onPick}>{inner}</a>
              : <span className="fm-item fm-off" aria-disabled="true" title={l === 'pt' ? 'Página em construção' : 'Page in progress'}>{inner}</span>}
          </li>
        );
      })}
    </ul>
  );
}

/**
 * The header: the app icon as the logo, the links in one pill with a marker that slides to the
 * link under the mouse (or to the section on screen), and a thin magenta line that fills as the
 * page scrolls. "Features" opens a menu of the feature pages: on hover or click with a mouse, with
 * Enter or Space from the keyboard (Escape closes it). On phones, one menu button opens everything.
 */
export function Header({ d, home = '', scrollAt }: { d: Dict; home?: string; scrollAt?: number }) {
  const pt = d.lang === 'pt';
  const [scrolled, setScrolled] = useState(false);
  const [active, setActive] = useState(-1);
  const [hover, setHover] = useState(-1);
  const [mark, setMark] = useState<{ x: number; w: number } | null>(null);
  const [open, setOpen] = useState(false); // Features menu (desktop)
  const [sheet, setSheet] = useState(false); // phone menu
  const links = useRef<(HTMLElement | null)[]>([]);
  const menuWrap = useRef<HTMLDivElement>(null);
  const closeTimer = useRef<number | undefined>(undefined);
  const menuId = useId();
  const sheetId = useId();
  const { scrollYProgress } = useScroll();
  const progress = useSpring(scrollYProgress, { stiffness: 200, damping: 40, restDelta: 0.001 });

  useEffect(() => {
    const on = () => {
      setScrolled(window.scrollY > (scrollAt ?? window.innerHeight - 80));
      const mid = window.innerHeight * 0.4;
      let at = -1;
      SECTIONS.forEach((id, i) => { const el = document.getElementById(id); if (el && el.getBoundingClientRect().top < mid) at = i + 1; });
      setActive(at);
    };
    on();
    window.addEventListener('scroll', on, { passive: true });
    return () => window.removeEventListener('scroll', on);
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, []);

  useEffect(() => {
    if (!open && !sheet) return;
    const key = (e: KeyboardEvent) => {
      if (e.key !== 'Escape') return;
      setOpen(false); setSheet(false);
      (links.current[0] as HTMLElement | null)?.focus();
    };
    const click = (e: MouseEvent) => { if (open && !menuWrap.current?.contains(e.target as Node)) setOpen(false); };
    window.addEventListener('keydown', key);
    window.addEventListener('mousedown', click);
    return () => { window.removeEventListener('keydown', key); window.removeEventListener('mousedown', click); };
  }, [open, sheet]);

  const target = open ? 0 : hover >= 0 ? hover : active;
  useEffect(() => {
    const el = target >= 0 ? links.current[target] : null;
    setMark(el ? { x: el.offsetLeft, w: el.offsetWidth } : null);
  }, [target]);

  const enter = () => { window.clearTimeout(closeTimer.current); setOpen(true); };
  const leave = () => { closeTimer.current = window.setTimeout(() => setOpen(false), 160); };
  const labels = [d.nav.how, d.nav.privacy, d.nav.new];
  const featuresLabel = pt ? 'Recursos' : 'Features';

  return (
    <header className="header" data-scrolled={scrolled || sheet} data-menu={open || sheet}>
      <div className="wrap header-inner">
        <a className="wordmark" href={`/${d.lang}`} aria-label="Nituva"><Logo tile /></a>
        <nav className="nav" aria-label={pt ? 'Principal' : 'Main'} onMouseLeave={() => setHover(-1)}>
          <span className="nav-mark" aria-hidden="true" style={mark ? { transform: `translateX(${mark.x}px)`, width: mark.w, opacity: 1 } : { opacity: 0 }} />
          <div className="nav-menu" ref={menuWrap} onMouseEnter={enter} onMouseLeave={leave}
            onBlur={(e) => { if (!e.currentTarget.contains(e.relatedTarget as Node)) setOpen(false); }}>
            <button
              type="button"
              ref={(el) => { links.current[0] = el; }}
              className="nav-btn"
              aria-expanded={open}
              aria-controls={menuId}
              data-on={target === 0}
              onMouseEnter={() => setHover(0)}
              onClick={() => setOpen((v) => !v)}
            >
              {featuresLabel}
              <svg width="12" height="12" viewBox="0 0 24 24" aria-hidden="true" fill="none" stroke="currentColor" strokeWidth="2" strokeLinecap="round" strokeLinejoin="round" className="nav-caret"><path d="m6 9 6 6 6-6" /></svg>
            </button>
            <AnimatePresence>
              {open && (
                <motion.div
                  id={menuId}
                  className="fm-panel"
                  initial={{ opacity: 0, y: -6, scale: 0.98 }}
                  animate={{ opacity: 1, y: 0, scale: 1 }}
                  exit={{ opacity: 0, y: -6, scale: 0.98 }}
                  transition={{ duration: 0.18, ease: [0.22, 1, 0.36, 1] }}
                >
                  <p className="fm-head">{pt ? 'O que o Nituva faz por você' : 'What Nituva does for you'}</p>
                  <FeatureList d={d} onPick={() => setOpen(false)} />
                </motion.div>
              )}
            </AnimatePresence>
          </div>
          {labels.map((label, i) => (
            <a
              key={SECTIONS[i]}
              ref={(el) => { links.current[i + 1] = el; }}
              href={`${home}#${SECTIONS[i]}`}
              data-on={target === i + 1}
              aria-current={active === i + 1 ? 'location' : undefined}
              onMouseEnter={() => setHover(i + 1)}
            >
              {label}
            </a>
          ))}
          <a
            ref={(el) => { links.current[labels.length + 1] = el; }}
            href={`/${d.lang}/plans`}
            data-on={target === labels.length + 1}
            onMouseEnter={() => setHover(labels.length + 1)}
          >
            {pt ? 'Planos' : 'Plans'}
          </a>
          <a
            ref={(el) => { links.current[labels.length + 2] = el; }}
            href={`/${d.lang}/android`}
            data-on={target === labels.length + 2}
            onMouseEnter={() => setHover(labels.length + 2)}
          >
            Android
          </a>
        </nav>
        <div className="header-actions">
          <a className="btn btn-dark btn-sm btn-get" href={APP_STORE_URL}>
            {d.nav.download}
            <svg width="14" height="14" viewBox="0 0 24 24" aria-hidden="true" fill="none" stroke="currentColor" strokeWidth="1.8" strokeLinecap="round" strokeLinejoin="round">
              <rect x="6" y="2.5" width="12" height="19" rx="3" />
              <path d="M10.5 18.5h3" />
            </svg>
          </a>
          <button type="button" className="nav-burger" aria-expanded={sheet} aria-controls={sheetId}
            aria-label={pt ? (sheet ? 'Fechar menu' : 'Abrir menu') : (sheet ? 'Close menu' : 'Open menu')}
            onClick={() => setSheet((v) => !v)}>
            <svg width="20" height="20" viewBox="0 0 24 24" aria-hidden="true" fill="none" stroke="currentColor" strokeWidth="1.8" strokeLinecap="round">
              {sheet ? <><path d="M6 6l12 12" /><path d="M18 6 6 18" /></> : <><path d="M4 8h16" /><path d="M4 16h16" /></>}
            </svg>
          </button>
        </div>
      </div>
      <AnimatePresence>
        {sheet && (
          <motion.div id={sheetId} className="nav-sheet"
            initial={{ opacity: 0, y: -8 }} animate={{ opacity: 1, y: 0 }} exit={{ opacity: 0, y: -8 }}
            transition={{ duration: 0.2, ease: [0.22, 1, 0.36, 1] }}>
            <div className="wrap">
              <p className="fm-head">{featuresLabel}</p>
              <FeatureList d={d} onPick={() => setSheet(false)} />
              <ul className="nav-sheet-links">
                {labels.map((label, i) => <li key={SECTIONS[i]}><a href={`${home}#${SECTIONS[i]}`} onClick={() => setSheet(false)}>{label}</a></li>)}
                <li><a href={`/${d.lang}/plans`} onClick={() => setSheet(false)}>{pt ? 'Planos' : 'Plans'}</a></li>
                <li><a href={`/${d.lang}/android`} onClick={() => setSheet(false)}>{pt ? 'Android: entre no teste' : 'Android: join the test'}</a></li>
              </ul>
            </div>
          </motion.div>
        )}
      </AnimatePresence>
      <motion.span className="header-progress" aria-hidden="true" style={{ scaleX: progress }} />
    </header>
  );
}
