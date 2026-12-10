'use client';
import dynamic from 'next/dynamic';
import { useRef } from 'react';
import { useScroll } from 'motion/react';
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
  return (
    <section className="download" ref={ref}>
      <MeshGradient {...PALETTES.bloom} speed={0.9} />
      <div className="wrap download-inner">
        <div className="download-copy">
          <h2 className="h2">{d.download.title}</h2>
          <p className="lead">{d.download.body}</p>
          <div className="download-actions">
            <a className="btn btn-light" href={APP_STORE_URL}><AppleLogo className="apple" />{d.download.cta}</a>
            <span className="download-soon">{d.download.android}</span>
          </div>
        </div>
        <div className="download-stage">
          <Orbit className="download-orbit" />
          <PhoneCanvas
            className="download-canvas"
            screens={[`/screens/${d.lang}-${screen}.webp`]}
            screen={0}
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
