'use client';
import { useEffect, useRef, useState } from 'react';
import { motion, useInView, useReducedMotion, useScroll, useTransform } from 'motion/react';
import type { Dict } from '@/lib/content';
import { Amount } from './Hide';
import { AnimatedAmount } from './AnimatedAmount';
import { Check, File } from './icons';
import { Mark } from './Logo';
import { MeshGradient, PALETTES } from './MeshGradient';
import { Orbit } from './Orbit';

const ease = [0.22, 1, 0.36, 1] as const;
const fmt = (v: number, locale: string, currency: string) =>
  new Intl.NumberFormat(locale, { style: 'currency', currency, minimumFractionDigits: 2 }).format(v);

/* ---------- Wallets: two money cards that fan out, and a transfer that moves between them ---------- */
function WalletsArt({ d }: { d: Dict }) {
  const ref = useRef<HTMLDivElement>(null);
  const reduce = useReducedMotion();
  const seen = useInView(ref, { once: true, amount: 0.5 });
  const { scrollYProgress } = useScroll({ target: ref, offset: ['start end', 'end start'] });
  const rBack = useTransform(scrollYProgress, [0.1, 0.5], reduce ? [-10, -10] : [0, -10]);
  const yBack = useTransform(scrollYProgress, [0.1, 0.5], reduce ? [-56, -56] : [0, -56]);
  const xBack = useTransform(scrollYProgress, [0.1, 0.5], reduce ? [-36, -36] : [0, -36]);
  const rFront = useTransform(scrollYProgress, [0.1, 0.5], reduce ? [6, 6] : [0, 6]);
  const yFront = useTransform(scrollYProgress, [0.1, 0.5], reduce ? [40, 40] : [0, 40]);
  const xFront = useTransform(scrollYProgress, [0.1, 0.5], reduce ? [36, 36] : [0, 36]);
  const pt = d.lang === 'pt';
  const walletCur = pt ? 'USD' : 'EUR';
  const [moved, setMoved] = useState(false);
  useEffect(() => {
    if (!seen) return;
    const id = setTimeout(() => setMoved(true), reduce ? 0 : 1400);
    return () => clearTimeout(id);
  }, [seen, reduce]);
  const main = pt ? 37909.15 : 19309.62;
  const cost = pt ? 5600 : 1081;

  return (
    <div className="art art-wallets" ref={ref}>
      <motion.div className="money-card mc-main" style={{ rotate: rBack, y: yBack, x: xBack }}>
        <div className="mc-top"><span>{d.v2.wallets.main}</span><Mark size={28} tone="dark" /></div>
        <div className="mc-chip" />
        <div className="mc-bottom">
          <span className="mc-cur">{pt ? 'Real · BRL' : 'Dollar · USD'}</span>
          <b className="mc-amt"><AnimatedAmount value={moved ? main - cost : main} d={d} from={main} duration={0.9} /></b>
        </div>
      </motion.div>
      <motion.div className="money-card mc-wallet" style={{ rotate: rFront, y: yFront, x: xFront }}>
        <div className="mc-top"><span>{d.v2.wallets.wallet}</span><Mark size={28} /></div>
        <div className="mc-chip" />
        <div className="mc-bottom">
          <span className="mc-cur">{pt ? 'Dólar · USD' : 'Euro · EUR'}</span>
          <b className="mc-amt"><Amount text={fmt(moved ? 2945 : 1945, d.locale, walletCur)} /></b>
        </div>
      </motion.div>
      <motion.div className="transfer-pill" initial={reduce ? false : { opacity: 0, scale: 0.9 }} animate={seen ? { opacity: 1, scale: 1 } : {}} transition={{ duration: 0.5, delay: 0.6, ease }}>
        <Amount text={fmt(cost, d.locale, d.currency)} />
        <span className="tp-track"><motion.i initial={{ left: '0%' }} animate={seen && !reduce ? { left: ['0%', '100%'] } : {}} transition={{ duration: 0.9, delay: 0.9, ease }} /></span>
        <Amount text={fmt(1000, d.locale, walletCur)} />
      </motion.div>
    </div>
  );
}

/* ---------- PDF: a paper statement; each row lights up on the page and lands in the app list ---------- */
function PdfArt({ d }: { d: Dict }) {
  const ref = useRef<HTMLDivElement>(null);
  const seen = useInView(ref, { once: true, amount: 0.4 });
  const reduce = useReducedMotion();
  const t = d.v2.pdf;
  const total = t.rows.reduce((a, r) => a + r[1], 0);
  const per = 0.32;
  const [lit, setLit] = useState(reduce ? t.rows.length : -1);
  useEffect(() => {
    if (!seen || reduce) return;
    let i = -1;
    const id = setInterval(() => { i += 1; setLit(i); if (i >= t.rows.length) clearInterval(id); }, per * 1000);
    return () => clearInterval(id);
  }, [seen, reduce, t.rows.length]);

  return (
    <div className="art art-pdf" ref={ref}>
      <div className="paper">
        <div className="paper-head"><File size={14} /> {t.file}</div>
        <div className="paper-title">{d.lang === 'pt' ? 'Fatura · Banco Horizonte Black' : 'Statement · Northwind Gold'}</div>
        {t.rows.map(([name, v], i) => (
          <div key={name} className={`paper-row ${i === lit ? 'lit' : ''} ${i < lit ? 'done' : ''}`}>
            <span>{name}</span>
            <span className="num">{fmt(v, d.locale, d.currency)}</span>
          </div>
        ))}
        <div className="paper-total"><span>{t.total}</span><span className="num">{fmt(total, d.locale, d.currency)}</span></div>
      </div>
      <div className="import-list">
        {t.rows.map(([name, v], i) => (
          <motion.div key={name} className="il-row" initial={reduce ? false : { opacity: 0, x: -24, scale: 0.96 }} animate={i < lit || reduce ? { opacity: 1, x: 0, scale: 1 } : {}} transition={{ duration: 0.4, ease }}>
            <span className="il-name">{name}</span>
            <b><Amount value={v} d={d} /></b>
          </motion.div>
        ))}
        <motion.div className="il-check" initial={reduce ? false : { opacity: 0, y: 6 }} animate={lit >= t.rows.length ? { opacity: 1, y: 0 } : {}} transition={{ duration: 0.4, ease }}>
          <span className="f-check"><Check size={14} /></span>
          <span>{t.check}</span>
          <b className="num"><Amount value={total} d={d} /></b>
        </motion.div>
      </div>
    </div>
  );
}

/* ---------- Categories: key tiles with the app's own icons; a new one is made and moved up ---------- */
const ICONS = ['HomeMaintenance', 'Groceries', 'Meals', 'Travel', 'Fitness', 'Gifts', 'Healthcare', 'Education'];
const NAMES = {
  pt: ['Casa', 'Mercado', 'Restaurantes', 'Viagem', 'Academia', 'Presentes', 'Saúde', 'Educação'],
  en: ['Home', 'Groceries', 'Eating out', 'Travel', 'Gym', 'Gifts', 'Health', 'Education'],
};

function CategoriesArt({ d }: { d: Dict }) {
  const ref = useRef<HTMLDivElement>(null);
  const seen = useInView(ref, { once: true, amount: 0.5 });
  const reduce = useReducedMotion();
  const names = NAMES[d.lang];
  const pet = d.lang === 'pt' ? 'Pet' : 'Pet';
  const [stage, setStage] = useState(0);
  useEffect(() => {
    if (!seen) return;
    if (reduce) return setStage(2);
    const a = setTimeout(() => setStage(1), 600);
    const b = setTimeout(() => setStage(2), 1700);
    return () => { clearTimeout(a); clearTimeout(b); };
  }, [seen, reduce]);
  const base = ICONS.map((icon, i) => ({ icon, name: names[i], hidden: i === 7 && stage >= 1 }));
  const newOne = { icon: 'Pet', name: pet, hidden: false };
  const list = stage === 0 ? base : stage === 1 ? [...base, newOne] : [base[0], newOne, ...base.slice(1)];

  return (
    <div className="art art-cats" ref={ref}>
      <div className="keys">
        {list.map((c) => (
          <motion.div
            layout={!reduce}
            key={c.name}
            className={`key ${c.name === pet ? 'key-new' : ''} ${c.hidden ? 'key-hidden' : ''}`}
            initial={c.name === pet && !reduce ? { opacity: 0, y: -40, rotateX: 40 } : false}
            animate={{ opacity: c.hidden ? 0.35 : 1, y: 0, rotateX: 0 }}
            transition={{ duration: 0.55, ease }}
          >
            <span className="key-icon" style={{ WebkitMaskImage: `url(/icons/${c.icon}.svg)`, maskImage: `url(/icons/${c.icon}.svg)` }} />
            <span className="key-name">{c.name}</span>
          </motion.div>
        ))}
      </div>
    </div>
  );
}

function Row({ title, body, art, flip, index }: { title: string; body: string; art: React.ReactNode; flip?: boolean; index: string }) {
  const reduce = useReducedMotion();
  return (
    <div className={`feature-row ${flip ? 'flip' : ''}`}>
      <motion.div className="feature-copy" initial={reduce ? false : { opacity: 0, y: 20 }} whileInView={{ opacity: 1, y: 0 }} viewport={{ once: true, amount: 0.6 }} transition={{ duration: 0.6, ease }}>
        <span className="feature-index num">{index}</span>
        <h3 className="h2 feature-title">{title}</h3>
        <p className="lead">{body}</p>
      </motion.div>
      <div className="feature-stage"><Orbit kind="pill" className={`stage-orbit ${flip ? 'is-flip' : ''}`} />{art}</div>
    </div>
  );
}

export function V2({ d }: { d: Dict }) {
  return (
    <section className="v2" id="novo">
      <MeshGradient {...PALETTES.night} speed={0.7} />
      <div className="wrap">
        <div className="v2-head">
          <p className="kicker"><Mark size={18} /> {d.v2.kicker}</p>
          <h2 className="h2">{d.v2.title}</h2>
          <p className="lead">{d.v2.body}</p>
        </div>
        <Row index="01" title={d.v2.wallets.title} body={d.v2.wallets.body} art={<WalletsArt d={d} />} />
        <Row index="02" title={d.v2.pdf.title} body={d.v2.pdf.body} art={<PdfArt d={d} />} flip />
        <Row index="03" title={d.v2.categories.title} body={d.v2.categories.body} art={<CategoriesArt d={d} />} />
      </div>
    </section>
  );
}
