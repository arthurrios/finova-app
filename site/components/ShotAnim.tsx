'use client';
import { useEffect, useRef, useState, type CSSProperties } from 'react';
import { Mark } from './Logo';

/**
 * A short, play-once motion on top of a real app screenshot. Nothing here is a new image: the
 * layers are plain boxes placed on the screenshot's own pixels (measured on the 640 × 1391 file).
 *
 * The page is rendered in its final state. Only when scripts run and the visitor has not asked for
 * reduced motion are the layers "armed" (set to the start state) and then played once, when the
 * phone is half on screen. After the play, the cover layers are removed, so what is left is the
 * screenshot as it is (plus the reminder banner, which is part of the final picture).
 */
export type ShotAnimName = 'pdf-check' | 'bars-grow' | 'reminder' | 'transfer-type' | 'color-pick' | 'sync-loop';

const W = 640;
const H = 1391;
/** A box in screenshot pixels → percentages of the overlay (which has the screenshot's own ratio). */
const box = (x: number, y: number, w: number, h: number): CSSProperties => ({
  left: `${(x / W) * 100}%`, top: `${(y / H) * 100}%`, width: `${(w / W) * 100}%`, height: `${(h / H) * 100}%`,
});

type State = 'final' | 'armed' | 'play' | 'done';

function usePlayOnce(ref: React.RefObject<HTMLDivElement | null>, delay: number, length: number) {
  const [state, setState] = useState<State>('final');
  useEffect(() => {
    const el = ref.current?.parentElement;
    if (!el || window.matchMedia('(prefers-reduced-motion: reduce)').matches) return;
    setState('armed');
    const timers: number[] = [];
    const io = new IntersectionObserver(([e]) => {
      if (!e.isIntersecting) return;
      io.disconnect();
      timers.push(window.setTimeout(() => setState('play'), delay));
      timers.push(window.setTimeout(() => setState('done'), delay + length));
    }, { threshold: 0.5 });
    io.observe(el);
    return () => { io.disconnect(); timers.forEach(clearTimeout); };
  }, [ref, delay, length]);
  return state;
}

/* ---------- 1. PDF import: the 12 rows check in one by one, then the total line turns green ---------- */
const ROWS = [383, 486.5, 590, 693, 796, 900, 1003];
const CHECK = { x: 43, r: 18.5 };
const PDF_LEN = 300 + ROWS.length * 170 + 900;

function PdfCheck({ state }: { state: State }) {
  if (state === 'final' || state === 'done') return null;
  return (
    <>
      {ROWS.map((y, i) => (
        <span key={y} className={`sa-row ${i === ROWS.length - 1 ? 'is-faded' : ''}`} style={{ ...box(0, y - 51, W, 103), '--i': i } as CSSProperties} />
      ))}
      {ROWS.map((y, i) => (
        <span key={`c${y}`} className={`sa-check ${i === ROWS.length - 1 ? 'is-faded' : ''}`} style={{ ...box(CHECK.x - CHECK.r, y - CHECK.r, CHECK.r * 2, CHECK.r * 2), '--i': i } as CSSProperties} />
      ))}
      <span className="sa-total" style={{ ...box(24, 1042, 592, 44), '--i': ROWS.length } as CSSProperties} />
    </>
  );
}

/* ---------- 2. Month ahead: past bars grow, the projected months fade in, the % counts up ---------- */
const BARS = {
  pt: { x0: 125, step: 39.2, w: 24, pct: 69, pctBox: [279, 442, 37, 23] },
  en: { x0: 113, step: 40.2, w: 25, pct: 75, pctBox: [239, 442, 37, 23] },
} as const;
const NOW = 5; // December, the month in progress; the 6 bars after it are projected
const BARS_LEN = 1900;

function Count({ to, play }: { to: number; play: boolean }) {
  const [n, setN] = useState(0);
  useEffect(() => {
    if (!play) return;
    let raf = 0;
    const t0 = performance.now();
    const tick = (t: number) => {
      const p = Math.min(1, (t - t0) / 1100);
      setN(Math.round(to * (1 - Math.pow(1 - p, 3))));
      if (p < 1) raf = requestAnimationFrame(tick);
    };
    raf = requestAnimationFrame(tick);
    return () => cancelAnimationFrame(raf);
  }, [play, to]);
  return <>{n}%</>;
}

function BarsGrow({ state, lang }: { state: State; lang: 'pt' | 'en' }) {
  if (state === 'final' || state === 'done') return null;
  const b = BARS[lang];
  const [px, py, pw, ph] = b.pctBox;
  return (
    <>
      {Array.from({ length: 12 }, (_, i) => {
        const x = b.x0 + i * b.step - 4;
        const kind = i < NOW ? 'past' : i === NOW ? 'now' : 'next';
        return <span key={i} className={`sa-bar is-${kind}`} style={{ ...box(x, 512, b.w + 8, 238), '--i': i < NOW + 1 ? i : i - NOW - 1 } as CSSProperties} />;
      })}
      <span className="sa-pct" style={box(px, py, pw, ph)}><Count to={b.pct} play={state === 'play'} /></span>
    </>
  );
}

/* ---------- 3. Bills: the app's own "statement due soon" reminder slides down ---------- */
// Text from Localizable.xcstrings: notification.statement.dueSoon.title / .body
// ("Sua fatura do %@ de %@ vence em 3 dias"), with the demo card and amount from the dashboard shot.
const REMINDER = {
  pt: { title: 'Fatura Vencendo em Breve', body: 'Sua fatura do Banco Aurora Platinum de R$\u00a01.697,47 vence em 3\u00a0dias', when: 'agora' },
  en: { title: 'Statement Due Soon', body: 'Your Summit Bank Preferred statement of $730.31 is due in 3\u00a0days', when: 'now' },
};

function Reminder({ lang }: { lang: 'pt' | 'en' }) {
  const r = REMINDER[lang];
  return (
    <span className="sa-note" style={box(14, 66, W - 28, 150)}>
      <span className="sa-note-icon"><Mark size={24} tone="dark" /></span>
      <span className="sa-note-text"><b>{r.title}</b><span>{r.body}</span></span>
      <span className="sa-note-when">{r.when}</span>
    </span>
  );
}

/* ---------- 4. Wallets: the two amounts are typed, then the app works out the rate used ---------- */
// Right edge of each character of the amount (measured), so the text is shown one key at a time.
type Field = { y: number; keys: number[] };
type Transfer = { send: Field; recv: Field; fee: number[]; est: number[]; rate: number[] };
const TRANSFER: Record<'pt' | 'en', Transfer> = {
  pt: { send: { y: 337, keys: [100, 111, 116, 130, 143, 157, 161, 175, 189] }, recv: { y: 466, keys: [114, 126, 139, 152, 157, 171, 185] },
    fee: [479, 616, 101, 30], est: [466, 666, 114, 30], rate: [405, 702, 175, 30] },
  en: { send: { y: 337, keys: [86, 96, 101, 115, 128, 142, 146, 160, 174] }, recv: { y: 466, keys: [85, 97, 110, 123, 128, 141, 155] },
    fee: [508, 616, 72, 30], est: [495, 666, 85, 30], rate: [447, 702, 133, 30] },
};
const KEY_MS = 110;
const RECV_AT = 1350;
const TRANSFER_LEN = 3000;

function useClock(play: boolean) {
  const [ms, setMs] = useState(0);
  useEffect(() => {
    if (!play) return;
    let raf = 0;
    const t0 = performance.now();
    const tick = (t: number) => { setMs(t - t0); raf = requestAnimationFrame(tick); };
    raf = requestAnimationFrame(tick);
    return () => cancelAnimationFrame(raf);
  }, [play]);
  return ms;
}

function TypedField({ f, shown, caret }: { f: Field; shown: number; caret: boolean }) {
  const left = f.keys[Math.min(shown, f.keys.length - 1)];
  const done = shown >= f.keys.length - 1;
  return (
    <>
      {!done && <span className="sa-type" style={box(left + (shown ? 2 : -3), f.y + 10, 236 - left, 48)} />}
      {caret && <span className="sa-caret" style={box(left + (shown ? 3 : -2), f.y + 21, 2.5, 28)} />}
    </>
  );
}

function TransferType({ state, lang }: { state: State; lang: 'pt' | 'en' }) {
  const ms = useClock(state === 'play');
  if (state === 'final' || state === 'done') return null;
  const t = TRANSFER[lang];
  const sendN = Math.max(0, Math.floor(ms / KEY_MS) + (ms > 0 ? 1 : 0));
  const recvN = ms < RECV_AT ? 0 : Math.floor((ms - RECV_AT) / KEY_MS) + 1;
  const sendDone = sendN >= t.send.keys.length - 1;
  const recvDone = recvN >= t.recv.keys.length - 1;
  const cover = (b: number[], on: boolean, k: string) => <span key={k} className={`sa-sum ${on ? 'is-off' : ''}`} style={box(b[0], b[1], b[2], b[3])} />;
  return (
    <>
      <TypedField f={t.send} shown={sendN} caret={ms < RECV_AT} />
      <TypedField f={t.recv} shown={recvN} caret={ms >= RECV_AT && ms < RECV_AT + 900} />
      {cover(t.fee, sendDone && ms > 950, 'fee')}
      {cover(t.est, sendDone && ms > 1000, 'est')}
      {cover(t.rate, recvDone && ms > RECV_AT + 760, 'rate')}
      <span className={`sa-flash ${recvDone && ms > RECV_AT + 760 ? 'is-on' : ''}`} style={box(36, 698, 568, 38)} />
    </>
  );
}

/* ---------- 5. Categories: the colour moves from pink to orange, and the paw takes the new colour ---------- */
// Dots measured on the 2.0 shot: unselected r 19; the picked one shrinks to r 17.5 inside a faint ring (r 22.5).
const DOT_Y = 1084;
const PINK_X = 81;
const ORANGE_X = 200.5;
const PICK_LEN = 1300;

function ColorPick({ state }: { state: State }) {
  if (state === 'final' || state === 'done') return null;
  const d = 54;
  return (
    <>
      <span className="sa-dot sa-dot-pink" style={box(PINK_X - d / 2, DOT_Y - d / 2, d, d)} />
      <span className="sa-dot sa-dot-orange" style={box(ORANGE_X - d / 2, DOT_Y - d / 2, d, d)} />
      <span className="sa-tap" style={box(ORANGE_X - 30, DOT_Y - 30, 60, 60)} />
      <span className="sa-tint" style={box(272, 782, 96, 100)} />
      <span className="sa-tint" style={box(56, 1175, 57, 57)} />
    </>
  );
}

/* ---------- 6. Sync: the first-sync screen's own loop (SyncProgressWindow.swift on release/v2.0.0) ----------
 * Not play-once: like the app, it runs while the screen shows. A comet orbits the ring (1.8 s a turn) and its tail
 * stretches and shrinks (0.9 s), the magenta glow breathes (1.6 s), the cloud bounces down, and a sheen sweeps
 * the bar fill (1.4 s). The count climbs to the total and the bar follows it (0.45 s spring, as in the app). Measured on the 640 × 1391 screenshot: ring centre (319.5, 617.5), radius 81; bar
 * x 116–524, y 848–860, fill to x 324. The cloud is cut from the screenshot (public/screens/sync-cloud-icon.png).
 * With reduced motion nothing is drawn, so the screenshot stays as it is. */
const RING = { cx: 319.5, cy: 617.5, r: 81 };
const COVER = { x: 150, y: 478, w: 340, h: 272 };
const HEAD = -Math.PI / 2 + 0.22 * 2 * Math.PI;

const SYNC_TOTAL = 2347;
const SYNC_START = 1200;

/** The count climbs like a real first sync (uneven batches every 0.3 s), holds at the total, then starts again. */
function useSyncCount(on: boolean) {
  const [count, setCount] = useState(SYNC_START);
  useEffect(() => {
    if (!on) return;
    let n = SYNC_START; let t = 0;
    const tick = () => {
      if (n >= SYNC_TOTAL) { t = window.setTimeout(() => { n = SYNC_START; setCount(n); t = window.setTimeout(tick, 900); }, 1800); return; }
      n = Math.min(SYNC_TOTAL, n + 18 + Math.round(Math.random() * 30));
      setCount(n);
      t = window.setTimeout(tick, 300);
    };
    t = window.setTimeout(tick, 600);
    return () => clearTimeout(t);
  }, [on]);
  return count;
}

function SyncLoop({ lang }: { lang: 'pt' | 'en' }) {
  const [on, setOn] = useState(false);
  useEffect(() => { setOn(!window.matchMedia('(prefers-reduced-motion: reduce)').matches); }, []);
  const count = useSyncCount(on);
  if (!on) return null;
  const nf = new Intl.NumberFormat(lang === 'pt' ? 'pt-BR' : 'en-US');
  const label = lang === 'pt' ? `${nf.format(count)} de ${nf.format(SYNC_TOTAL)}` : `${nf.format(count)} of ${nf.format(SYNC_TOTAL)}`;
  const { cx, cy, r } = RING;
  return (
    <>
      <svg className="sa-sync-hero" style={box(COVER.x, COVER.y, COVER.w, COVER.h)} viewBox={`${COVER.x} ${COVER.y} ${COVER.w} ${COVER.h}`}>
        <defs>
          <radialGradient id="sa-sync-glow">
            <stop offset="0" stopColor="#DA4BDD" stopOpacity="0.28" />
            <stop offset="0.55" stopColor="#DA4BDD" stopOpacity="0.08" />
            <stop offset="1" stopColor="#DA4BDD" stopOpacity="0" />
          </radialGradient>
        </defs>
        <rect x={COVER.x} y={COVER.y} width={COVER.w} height={COVER.h} fill="#F9FCF8" />
        <circle className="sa-sync-glow" cx={cx} cy={cy} r={122} fill="url(#sa-sync-glow)" />
        <circle cx={cx} cy={cy} r={r} fill="none" stroke="#DA4BDD" strokeOpacity="0.12" strokeWidth="2.9" />
        <g className="sa-sync-orbit" style={{ transformOrigin: `${cx}px ${cy}px` }}>
          <circle className="sa-sync-comet" cx={cx} cy={cy} r={r} fill="none" stroke="#DA4BDD" strokeWidth="3.6" strokeLinecap="round" pathLength={1} transform={`rotate(-90 ${cx} ${cy})`} />
          <circle cx={cx + Math.cos(HEAD) * r} cy={cy + Math.sin(HEAD) * r} r="4.3" fill="#DA4BDD" className="sa-sync-head" />
        </g>
        <image href="/screens/sync-cloud-icon.png" className="sa-sync-cloud" x="268" y="576" width="104" height="90" />
      </svg>
      <svg className="sa-sync-count" style={box(220, 792, 200, 32)} viewBox="220 792 200 32">
        <rect x="220" y="792" width="200" height="32" fill="#F9FCF8" />
        <text x="320" y="815.5" textAnchor="middle">{label}</text>
      </svg>
      <span className="sa-sync-bar" style={box(112, 844, 416, 20)}>
        <i style={{ left: `${(4 / 416) * 100}%`, top: '20%', width: `${(408 / 416) * 100}%`, height: '60%' }}>
          <b style={{ width: `${(count / SYNC_TOTAL) * 100}%` }}><em /></b>
        </i>
      </span>
    </>
  );
}

export function ShotAnim({ name, lang }: { name: ShotAnimName; lang: 'pt' | 'en' }) {
  if (name === 'sync-loop') return <div className="sa sa-sync-loop" aria-hidden="true"><SyncLoop lang={lang} /></div>;
  return <PlayOnce name={name} lang={lang} />;
}

function PlayOnce({ name, lang }: { name: Exclude<ShotAnimName, 'sync-loop'>; lang: 'pt' | 'en' }) {
  const ref = useRef<HTMLDivElement>(null);
  const delay = name === 'pdf-check' ? 1300 : name === 'color-pick' ? 700 : name === 'transfer-type' ? 500 : 250;
  const length = { 'pdf-check': PDF_LEN, 'bars-grow': BARS_LEN, reminder: 1200, 'transfer-type': TRANSFER_LEN, 'color-pick': PICK_LEN }[name];
  const state = usePlayOnce(ref, delay, length);
  return (
    <div ref={ref} className={`sa sa-${name} is-${state}`} aria-hidden="true">
      {name === 'pdf-check' && <PdfCheck state={state} />}
      {name === 'bars-grow' && <BarsGrow state={state} lang={lang} />}
      {name === 'reminder' && <Reminder lang={lang} />}
      {name === 'transfer-type' && <TransferType state={state} lang={lang} />}
      {name === 'color-pick' && <ColorPick state={state} />}
    </div>
  );
}
