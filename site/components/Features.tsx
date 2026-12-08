'use client';
import { useRef } from 'react';
import { useInView } from 'motion/react';
import type { Dict } from '@/lib/content';
import { useHide } from './Hide';
import { AnimatedAmount } from './AnimatedAmount';
import { Eye, EyeOff } from './icons';

export function Features({ d }: { d: Dict }) {
  const { hidden, toggle } = useHide();
  const fxRef = useRef<HTMLDivElement>(null);
  const fxSeen = useInView(fxRef, { once: true, amount: 0.8 });
  const t = d.features;
  const pt = d.lang === 'pt';

  return (
    <section className="feats">
      <div className="wrap">
        <h2 className="h2" style={{ maxWidth: '40rem' }}>{t.title}</h2>
        <div className="feats-grid">
          <div className="feat">
            <div>
              <h3 className="h3">{t.hide.title}</h3>
              <p className="body">{t.hide.body}</p>
            </div>
            <div className="hide-demo">
              <div>
                <p className="bc-label">{d.hero.cardBalance} 31</p>
                <div className="hide-demo-amt">
                  <AnimatedAmount value={d.months[1].balance} d={d} duration={0} />
                </div>
              </div>
              <button className="bc-icon-btn" onClick={toggle} aria-pressed={hidden} aria-label={hidden ? d.hero.show : d.hero.hide}>
                {hidden ? <Eye size={18} /> : <EyeOff size={18} />}
              </button>
            </div>
          </div>
          <div className="feat">
            <div>
              <h3 className="h3">{t.fx.title}</h3>
              <p className="body">{t.fx.body}</p>
            </div>
            <div className="feat-demo fx-demo" ref={fxRef}>
              <span className="fx-from num">{t.fx.from}</span>
              <span className="fx-rate">{t.fx.you}</span>
              <span className="fx-to">≈ <AnimatedAmount value={fxSeen ? (pt ? 25942.95 : 4864.5) : 0} d={d} duration={1.1} /></span>
              <span className="fx-rate num">{t.fx.rateLabel}</span>
            </div>
          </div>
          <div className="feat">
            <div>
              <h3 className="h3">{t.devices.title}</h3>
              <p className="body">{t.devices.body}</p>
            </div>
            <div className="feat-demo dev-demo" aria-hidden="true">
              <div className="dev-ipad">
                <div className="dev-screen">
                  <div className="dev-split">
                    <div className="dev-col"><div className="dev-card" style={{ height: '60%' }} /><div className="dev-line" /></div>
                    <div className="dev-col"><div className="dev-line" /><div className="dev-line" /><div className="dev-line" /><div className="dev-line" /><div className="dev-line" /></div>
                  </div>
                </div>
              </div>
              <div className="dev-iphone">
                <div className="dev-screen"><div className="dev-card" /><div className="dev-line" /><div className="dev-line" /><div className="dev-line" /></div>
              </div>
            </div>
          </div>
        </div>
      </div>
    </section>
  );
}
