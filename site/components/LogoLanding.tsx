'use client';
import { useEffect, useRef, useState } from 'react';
import { Mark } from './Logo';

/**
 * The app's splash, once per visit to the home page: the mark fades in at the middle of the screen,
 * then moves up and lands exactly on the logo in the header (as the splash logo lands on the Login
 * logo, SplashViewController.animateLogoUp: fade in, then a 1 s ease-out move, then the copy shows).
 *
 * It is a fixed layer, so nothing on the page moves (no layout shift), and the page under it is
 * already drawn. Not shown with reduced motion, or a second time in the same browser session.
 */
const KEY = 'nituva-landed';

export function LogoLanding() {
  const ref = useRef<HTMLDivElement>(null);
  const [on, setOn] = useState(false);
  const [big, setBig] = useState(0);

  useEffect(() => {
    if (window.matchMedia('(prefers-reduced-motion: reduce)').matches) return;
    try { if (sessionStorage.getItem(KEY)) return; sessionStorage.setItem(KEY, '1'); } catch { /* private mode: play */ }
    if (window.scrollY > 40) return; // came back mid-page: no splash
    setBig(Math.round(Math.min(120, window.innerWidth * 0.26)));
    setOn(true);
  }, []);

  useEffect(() => {
    if (!on) return;
    const el = ref.current;
    const target = document.querySelector<HTMLElement>('.header .logo-tile');
    if (!el || !target) { setOn(false); return; }
    // Drawn big (sharp), centred on the header tile, and scaled down onto it.
    const r = target.getBoundingClientRect();
    const k = r.width / big;
    const cx = r.left + r.width / 2, cy = r.top + r.height / 2;
    Object.assign(el.style, { left: `${cx - big / 2}px`, top: `${cy - big / 2}px`, width: `${big}px`, height: `${big}px` });
    target.style.visibility = 'hidden';
    const start = `translate(${window.innerWidth / 2 - cx}px, ${window.innerHeight * 0.42 - cy}px) scale(1)`;
    const anim = el.animate(
      [
        { transform: start, opacity: 0, offset: 0 },
        { transform: start, opacity: 1, offset: 0.38, easing: 'cubic-bezier(.16, 1, .3, 1)' },
        { transform: `translate(0px, 0px) scale(${k})`, opacity: 1, offset: 1 },
      ],
      { duration: 1700, fill: 'forwards' },
    );
    const end = () => { target.style.visibility = ''; setOn(false); };
    anim.onfinish = end;
    // Leaving the page or scrolling away: land at once.
    const skip = () => anim.finish();
    window.addEventListener('scroll', skip, { once: true, passive: true });
    return () => { window.removeEventListener('scroll', skip); target.style.visibility = ''; };
  }, [on, big]);

  if (!on) return null;
  return (
    <div ref={ref} className="logo-landing" aria-hidden="true">
      <span className="logo-tile" style={{ width: big, height: big, borderRadius: (big * 10) / 34 }}><Mark size={(big * 22) / 34} tone="dark" /></span>
    </div>
  );
}
