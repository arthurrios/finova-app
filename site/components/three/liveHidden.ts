import type { LiveDraw } from './liveDashboard';

/**
 * The closing phone's screen (January, amounts hidden) drawn with its amounts shown first. Once the
 * section is on screen, the eye is tapped and the amounts turn into the screenshot's own dots, as the
 * app's hide button does. Played once; after it, the screenshot is drawn as it is.
 *
 * Coordinates are pixels of the 640 × 1391 screenshot. Text sizes and places are measured on the
 * December dashboard shot, which has the same layout with its amounts shown. January amounts are demo
 * values: the recurring ones (insurance, car loan, phone) repeat December's; the others are made up.
 */
/** `icon`: top y of the repeat icon at x 413–430, when the row has one; it moves left of the amount. */
type Row = { right: number; base: number; value: number; icon?: number };
type Screen = { locale: string; currency: string; symbol: string; gap: number; balance: number; used: number; limit: number; rows: Row[] };

const SCREEN: Record<'pt' | 'en', Screen> = {
  pt: {
    locale: 'pt-BR', currency: 'BRL', symbol: 'R$', gap: 8, balance: 74906.85, used: 12784.6, limit: 18000,
    rows: [
      { right: 560, base: 838, value: 1512.88 }, // Fatura Banco Aurora Platinum
      { right: 520, base: 937, value: 212.4, icon: 918 }, // Seguro do carro
      { right: 520, base: 1022, value: 1150 }, // Financiamento do carro (22/48)
      { right: 520, base: 1132, value: 189.9, icon: 1113 }, // Internet + celular
      { right: 520, base: 1229, value: 2316 }, // IPVA
    ],
  },
  en: {
    locale: 'en-US', currency: 'USD', symbol: '$', gap: 2, balance: 16204.37, used: 5386.92, limit: 8100,
    rows: [
      { right: 560, base: 838, value: 642.18 }, // Summit Bank Preferred statement
      { right: 520, base: 937, value: 146.2, icon: 918 }, // Auto insurance
      { right: 520, base: 1022, value: 489 }, // Auto loan (22/60)
      { right: 520, base: 1132, value: 85, icon: 1113 }, // Phone + internet
      { right: 520, base: 1229, value: 3400, icon: 1210 }, // Paycheck – Acme Corp
    ],
  },
};

// Where the dots are, padded; each is wiped with a clean row of the same background before drawing.
const ROW_PATCH = [
  { x: 476, y: 818, w: 88, h: 24 },
  ...[929, 1014, 1123, 1221].map((c) => ({ x: 404, y: c - 13, w: 120, h: 26 })),
];
// The month card is a left-to-right gradient: rows 447 and 622 are clean, so they are stretched over the dots.
const CARD_PATCH = [
  { x: 56, y: 466, w: 150, h: 36, row: 447 }, // balance dots
  { x: 532, y: 464, w: 46, h: 36, row: 447 }, // eye
  { x: 56, y: 630, w: 76, h: 22, row: 622 }, // used
  { x: 506, y: 630, w: 78, h: 22, row: 622 }, // limit
];
const VALUE = { x: 61, base: 497, digitH: 29 };
const EYE = { x: 555, y: 482 };

/** Shared with the section: `start` is set (performance.now(), ms) when the phone comes on screen. */
export type HiddenControl = { start: number | null };

const TAP_AT = 900;
const FADE_AT = 1050;
const FADE_MS = 380;

export function liveHidden(lang: 'pt' | 'en', reduce: boolean, control: HiddenControl): LiveDraw {
  const s = SCREEN[lang];
  const num = new Intl.NumberFormat(s.locale, { minimumFractionDigits: 2, maximumFractionDigits: 2 });
  const money = new Intl.NumberFormat(s.locale, { style: 'currency', currency: s.currency, minimumFractionDigits: 2 });
  let font = '';
  // The clock starts at the first frame drawn after the section is on screen, so a phone that is
  // still loading when the section comes into view does not miss the start.
  let first: number | null = null;

  return (ctx, img) => {
    ctx.drawImage(img, 0, 0);
    if (reduce) return;
    if (control.start != null && first == null) first = performance.now();
    const ms = first == null ? 0 : performance.now() - first;
    if (ms >= FADE_AT + FADE_MS) return;
    if (!font) font = getComputedStyle(document.body).fontFamily || 'Lato, sans-serif';

    // The amounts-shown layer, fading out as the dots come back.
    ctx.save();
    ctx.globalAlpha = ms <= FADE_AT ? 1 : 1 - (ms - FADE_AT) / FADE_MS;
    for (const p of ROW_PATCH) ctx.drawImage(img, p.x, 900, p.w, 1, p.x, p.y, p.w, p.h); // row 900: clean list background at these x
    for (const p of CARD_PATCH) ctx.drawImage(img, p.x, p.row, p.w, 1, p.x, p.y, p.w, p.h);

    // Balance (as liveDashboard draws it).
    ctx.textBaseline = 'alphabetic';
    ctx.fillStyle = '#F9FBF9';
    ctx.font = `900 ${VALUE.digitH / 0.72}px ${font}`;
    ctx.textAlign = 'left';
    ctx.fillText(money.format(s.balance), VALUE.x, VALUE.base);

    // Used and limit.
    ctx.font = `400 20px ${font}`;
    ctx.fillText(money.format(s.used), 60, 648);
    ctx.textAlign = 'right';
    ctx.fillText(money.format(s.limit), 581, 648);

    // Each row: a small currency sign, then the amount in bold, right-aligned.
    ctx.fillStyle = '#0A0B0A';
    for (const r of s.rows) {
      ctx.font = `700 23px ${font}`;
      const digits = num.format(r.value);
      ctx.fillText(digits, r.right, r.base);
      const left = r.right - ctx.measureText(digits).width;
      ctx.font = `400 17px ${font}`;
      ctx.fillText(s.symbol, left - s.gap, r.base);
      // The repeat icon sits 11 px left of the sign, as on the December shot.
      if (r.icon != null) {
        const signLeft = left - s.gap - ctx.measureText(s.symbol).width;
        ctx.drawImage(img, 411, r.icon - 1, 22, 21, signLeft - 11 - 20, r.icon - 1, 22, 21);
      }
    }
    ctx.textAlign = 'left';

    // The eye while amounts show: closed (a lid with lashes), as in the app.
    ctx.strokeStyle = '#F9FBF9';
    ctx.lineWidth = 2.4;
    ctx.lineCap = 'round';
    ctx.beginPath();
    ctx.moveTo(EYE.x - 14, EYE.y - 4);
    ctx.quadraticCurveTo(EYE.x, EYE.y + 8, EYE.x + 14, EYE.y - 4);
    for (const [dx, len] of [[-10, 5], [-3.5, 6], [3.5, 6], [10, 5]]) {
      const y0 = EYE.y + (dx * dx < 20 ? 2.4 : 0.6);
      ctx.moveTo(EYE.x + dx, y0);
      ctx.lineTo(EYE.x + dx * 1.25, y0 + len);
    }
    ctx.stroke();
    ctx.restore();

    // The tap on the eye.
    if (ms > TAP_AT && ms < TAP_AT + 450) {
      const k = (ms - TAP_AT) / 450;
      ctx.save();
      ctx.globalAlpha = 0.35 * (1 - k);
      ctx.fillStyle = '#F9FBF9';
      ctx.beginPath();
      ctx.arc(EYE.x, EYE.y, 12 + k * 18, 0, Math.PI * 2);
      ctx.fill();
      ctx.restore();
    }
  };
}
