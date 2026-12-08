'use client';
import { useEffect, useRef, useState } from 'react';
import { motion, useInView, useReducedMotion } from 'motion/react';
import type { Dict } from '@/lib/content';
import { Amount } from './Hide';
import { AnimatedAmount } from './AnimatedAmount';
import { Arrow, Check, File } from './icons';
import { MeshGradient, PALETTES } from './MeshGradient';

const ease = [0.22, 1, 0.36, 1] as const;
const fmt = (v: number, locale: string, currency: string) =>
  new Intl.NumberFormat(locale, { style: 'currency', currency, minimumFractionDigits: 2 }).format(v);

function Wallets({ d }: { d: Dict }) {
  const ref = useRef<HTMLDivElement>(null);
  const seen = useInView(ref, { once: true, amount: 0.5 });
  const reduce = useReducedMotion();
  const pt = d.lang === 'pt';
  const main = pt ? 37909.15 : 19309.62;
  const walletCur = pt ? 'USD' : 'EUR';
  const walletAmt = 1945;
  const rate = pt ? 5.765 : 1.081;
  const t = d.v2.wallets;
  // After the transfer lands, the wallet holds 1,000 more and the main balance has paid for it.
  const [moved, setMoved] = useState(false);
  useEffect(() => {
    if (!seen) return;
    const id = setTimeout(() => setMoved(true), reduce ? 0 : 900);
    return () => clearTimeout(id);
  }, [seen, reduce]);
  const cost = pt ? 5600 : 1081;
  const mainNow = moved ? main - cost : main;
  const walletNow = moved ? walletAmt + 1000 : walletAmt;

  return (
    <div className="tile">
      <div className="tile-copy">
        <h3 className="h3">{t.title}</h3>
        <p className="body">{t.body}</p>
      </div>
      <div className="wm" ref={ref}>
        <div className="wm-head">{t.header.toUpperCase()}</div>
        <div className="wm-row">
          <span className="wm-badge">{pt ? 'R$' : '$'}</span>
          <div>
            <div className="wm-name">{t.main}</div>
            <div className="wm-sub">{pt ? 'BRL' : 'USD'}</div>
          </div>
          <div className="wm-amt"><AnimatedAmount value={mainNow} d={d} from={main} duration={0.8} /></div>
        </div>
        <div className="wm-row">
          <span className="wm-badge">{pt ? 'US$' : '€'}</span>
          <div>
            <div className="wm-name">{t.wallet}</div>
            <div className="wm-sub">
              ≈ <Amount text={fmt(walletNow * rate, d.locale, d.currency)} />
            </div>
          </div>
          <motion.div className="wm-amt" key={walletNow} initial={reduce ? false : { opacity: 0.4, y: -6 }} animate={{ opacity: 1, y: 0 }} transition={{ duration: 0.5, ease }}>
            <Amount text={fmt(walletNow, d.locale, walletCur)} />
          </motion.div>
        </div>
        <motion.div className="wm-transfer" initial={reduce ? false : { opacity: 0, y: 8 }} animate={seen ? { opacity: 1, y: 0 } : {}} transition={{ duration: 0.5, delay: 0.3, ease }}>
          <div>
            <small>{t.transfer}</small>
            <Amount text={fmt(cost, d.locale, d.currency)} />
          </div>
          <Arrow size={18} className="wm-arrow" />
          <div style={{ textAlign: 'right' }}>
            <small>{t.rate} · {pt ? 'US$ 1 = R$ 5,60' : '€1 = $1.081'}</small>
            <Amount text={fmt(1000, d.locale, walletCur)} />
          </div>
        </motion.div>
        <div className="wm-total">
          <span className="wm-sub">{t.total}</span>
          <b>≈ <Amount text={fmt(mainNow + walletNow * rate, d.locale, d.currency)} /></b>
        </div>
      </div>
    </div>
  );
}

function Pdf({ d }: { d: Dict }) {
  const ref = useRef<HTMLDivElement>(null);
  const seen = useInView(ref, { once: true, amount: 0.4 });
  const reduce = useReducedMotion();
  const t = d.v2.pdf;
  const total = t.rows.reduce((a, r) => a + r[1], 0);
  const per = 0.22;
  const done = t.rows.length * per + 0.3;

  return (
    <div className="tile v2-pdf">
      <div className="tile-copy">
        <h3 className="h3">{t.title}</h3>
        <p className="body">{t.body}</p>
      </div>
      <div className="pdf" ref={ref}>
        <div className="pdf-page" aria-hidden="true">
          <div className="pdf-file"><File size={14} /> {t.file}</div>
          {Array.from({ length: 16 }).map((_, i) => (
            <div key={i} className={`pdf-line ${i % 4 === 3 ? 'short' : ''}`} style={{ width: i % 4 === 3 ? undefined : `${70 + ((i * 37) % 30)}%` }} />
          ))}
          {!reduce && (
            <motion.div className="pdf-scan" initial={{ top: '-40px', opacity: 0 }} animate={seen ? { top: ['-40px', '100%'], opacity: [1, 1, 0] } : {}} transition={{ duration: done, ease: 'linear' }} />
          )}
        </div>
        <div>
          <div className="pdf-rows">
            {t.rows.map(([name, v], i) => (
              <motion.div
                key={name}
                className="pdf-row"
                initial={reduce ? false : { opacity: 0, x: -8 }}
                animate={seen ? { opacity: 1, x: 0 } : {}}
                transition={{ duration: 0.35, delay: 0.2 + i * per, ease }}
              >
                <span>{name}</span>
                <b><Amount value={v} d={d} /></b>
              </motion.div>
            ))}
            <div className="pdf-total">
              <span>{t.total}</span>
              <span>{seen ? <AnimatedAmount value={total} d={d} duration={done} /> : <Amount value={0} d={d} />}</span>
            </div>
          </div>
          <motion.p className="pdf-check" initial={reduce ? false : { opacity: 0 }} animate={seen ? { opacity: 1 } : {}} transition={{ duration: 0.4, delay: done + 0.1 }}>
            <Check size={16} /> {t.check}
          </motion.p>
        </div>
      </div>
    </div>
  );
}

const DOTS = ['#DA4BDD', '#34D399', '#F59E0B', '#60A5FA', '#F87171', '#A1A2A1'];

function Categories({ d }: { d: Dict }) {
  const ref = useRef<HTMLDivElement>(null);
  const seen = useInView(ref, { once: true, amount: 0.6 });
  const reduce = useReducedMotion();
  const t = d.v2.categories;
  const base = t.items.filter((x) => x !== t.added);
  // Step 0: the list without the new one. Step 1: it is created at the end. Step 2: it is moved up.
  const [stage, setStage] = useState(0);
  useEffect(() => {
    if (!seen) return;
    if (reduce) return setStage(2);
    const a = setTimeout(() => setStage(1), 500);
    const b = setTimeout(() => setStage(2), 1500);
    return () => { clearTimeout(a); clearTimeout(b); };
  }, [seen, reduce]);
  const list = stage === 0 ? base : stage === 1 ? [...base, t.added] : [base[0], t.added, ...base.slice(1)];

  return (
    <div className="tile">
      <div className="tile-copy">
        <h3 className="h3">{t.title}</h3>
        <p className="body">{t.body}</p>
      </div>
      <div className="cats" ref={ref}>
        {list.map((name, i) => (
          <motion.span
            layout={!reduce}
            key={name}
            className={`cat ${name === t.added ? 'new' : ''}`}
            initial={name === t.added && !reduce ? { opacity: 0, scale: 0.9 } : false}
            animate={{ opacity: 1, scale: 1 }}
            transition={{ duration: 0.45, ease }}
          >
            {name !== t.added && <span className="cat-dot" style={{ background: DOTS[i % DOTS.length] }} />}
            {name}
          </motion.span>
        ))}
      </div>
    </div>
  );
}

export function V2({ d }: { d: Dict }) {
  return (
    <section className="v2" id="novo">
      <MeshGradient {...PALETTES.night} speed={0.7} />
      <div className="wrap">
        <div className="v2-head">
          <p className="kicker">{d.v2.kicker}</p>
          <h2 className="h2">{d.v2.title}</h2>
          <p className="lead">{d.v2.body}</p>
        </div>
        <div className="v2-grid">
          <Wallets d={d} />
          <Pdf d={d} />
          <Categories d={d} />
        </div>
      </div>
    </section>
  );
}
