'use client';
import dynamic from 'next/dynamic';
import { useEffect, useMemo, useRef } from 'react';
import { useReducedMotion, useScroll } from 'motion/react';
import { liveHidden, type HiddenControl } from './three/liveHidden';
import type { Dict } from '@/lib/content';
import { APP_STORE_URL } from '@/lib/content';
import { MeshGradient, PALETTES } from './MeshGradient';
import { AppleLogo } from './icons';
import { Orbit } from './Orbit';

const PhoneCanvas = dynamic(() => import('./three/Phone3D').then((m) => m.PhoneCanvas), { ssr: false });

/** `screen`: the app screen on the 3D phone. Each page passes one it does not show anywhere else. */
export function Download({ d, screen = 'installments' }: { d: Dict; screen?: string }) {
  const ref = useRef<HTMLElement>(null);
  const { scrollYProgress } = useScroll({ target: ref, offset: ['start end', 'end start'] });
  // The 'hidden' screen plays once: amounts shown, the eye is tapped, they turn to dots.
  const stage = useRef<HTMLDivElement>(null);
  const control = useRef<HiddenControl>({ start: null });
  const reduce = useReducedMotion();
  const live = useMemo(() => (screen === 'hidden' ? { 0: liveHidden(d.lang, !!reduce, control.current) } : undefined), [screen, d.lang, reduce]);
  useEffect(() => {
    const el = stage.current;
    if (!el || screen !== 'hidden') return;
    const io = new IntersectionObserver(([e]) => {
      if (!e.isIntersecting) return;
      io.disconnect();
      control.current.start = performance.now();
    }, { threshold: 0.6 });
    io.observe(el);
    return () => io.disconnect();
  }, [screen]);
  return (
    <section className="download" ref={ref}>
      <MeshGradient {...PALETTES.bloom} speed={0.9} />
      <div className="wrap download-inner">
        <div className="download-copy">
          <h2 className="h2">{d.download.title}</h2>
          <p className="lead">{d.download.body}</p>
          <div className="download-actions">
            <a className="btn btn-light" href={APP_STORE_URL}><AppleLogo className="apple" />{d.download.cta}</a>
            <span className="download-soon"><a href={`/${d.lang}/android`}>{d.download.android}</a></span>
          </div>
        </div>
        <div className="download-stage" ref={stage}>
          <Orbit className="download-orbit" />
          <PhoneCanvas
            className="download-canvas"
            screens={[`/screens/${d.lang}-${screen}.webp`]}
            screen={0}
            live={live}
            progress={scrollYProgress}
            pose={(p) => ({ rx: 0.35 - p * 0.5, ry: 0.9 - p * 1.6, rz: -0.12 + p * 0.2, x: 0, y: 0.1 - p * 0.2, s: 1.05 })}
            tint="#F08BF2"
            logo={{ position: [0.62, -0.3, -2.2], scale: 0.42 }}
          />
        </div>
      </div>
    </section>
  );
}
