/**
 * Draws the dashboard screenshot with a live month card on top: the day slider moves, the label
 * reads "Saldo no dia N", and the balance rolls to that day's balance, as in the app
 * (MonthBudgetCard + DaySlider). Coordinates are pixels of the 640×1391 screenshot, measured from it.
 *
 * December data is the 2.0 demo database, day by day (screens commit 410f5725), checked against the app
 * on day 9 and day 31. Card purchases do not move the balance; each card bill moves it on its due date.
 */
export type LiveDraw = (ctx: CanvasRenderingContext2D, img: HTMLImageElement, t: number, pointer: { x: number; y: number } | null) => void;

type Month = { start: number; moves: [number, number][]; label: (d: number) => string; locale: string; currency: string };

const MONTH: Record<'pt' | 'en', Month> = {
  pt: {
    start: 36489.21, locale: 'pt-BR', currency: 'BRL',
    label: (d) => `Saldo no dia ${d}`,
    moves: [[5, 14500], [6, -500], [6, -859.8], [6, -1000], [7, -390], [7, -654.35], [8, -689], [9, -180], [9, -310], [9, -380],
      [9, -420], [10, -780], [10, -2800], [11, 28825.5], [12, -184], [13, -1799.49], [15, -189.9], [15, -1150], [18, 6100],
      [20, -212.4], [23, -1697.47]],
  },
  en: {
    start: 7325.52, locale: 'en-US', currency: 'USD',
    label: (d) => `Balance on the ${d}${ord(d)}`,
    moves: [[1, 3400], [1, -2450], [2, -400], [3, -500], [6, -145.61], [6, -379.8], [9, -48], [9, -96], [9, -120], [9, -140],
      [11, 4864.5], [13, -1184.41], [15, 3400], [15, -85], [15, -489], [18, 2500], [20, -146.2], [23, -730.31]],
  },
};

function ord(d: number) {
  if (d % 100 >= 11 && d % 100 <= 13) return 'th';
  return ['th', 'st', 'nd', 'rd'][d % 10] ?? 'th';
}

const DAYS = 31;
// Measured from the screenshot (iPhone 18 Pro Max framing, 2.0 shots). x1 is the thumb centre on day 31.
const TRACK = { x0: 59, x1: 581, y: 554, h: 5 };
const THUMB_R = 17;
const TODAY = 9; // the shots were taken on Dec 9; the app marks today with a small tick
const LABEL = { x: 60, base: 431, widthAt31: { pt: 130, en: 171 } };
const VALUE = { x: 61, base: 497, digitH: 29, widthAt31: { pt: 239, en: 205 } };
// Card background is a left-to-right gradient; rows 447 and 592 are clean, so they are stretched over the patches.
const PATCH_TEXT = { x: 56, y: 405, w: 412, h: 106, row: 447 };
const PATCH_SLIDER = { x: 26, y: 518, w: 590, h: 74, row: 592 };

// The demo, as a thumb would do it: [day, seconds to get there, seconds to stay].
const TOUR: [number, number, number][] = [[31, 0, 1.6], [1, 1.4, 0.8], [5, 0.6, 0.9], [11, 0.8, 1.0], [13, 0.5, 0.9], [31, 1.1, 2.0]];
const TOUR_LEN = TOUR.reduce((s, [, a, b]) => s + a + b, 0);

const smooth = (x: number) => x * x * (3 - 2 * x);

/** Set `day` to drive the slider from outside (the keyboard control); null gives it back to the tour. */
export type LiveControl = { day: number | null };

/** The label and balance for a day, for the screen reader text of the control. */
export function dayText(lang: 'pt' | 'en', day: number) {
  const m = MONTH[lang];
  const b = m.moves.reduce((s, [at, v]) => (at <= day ? s + v : s), m.start);
  return `${m.label(day)}: ${new Intl.NumberFormat(m.locale, { style: 'currency', currency: m.currency }).format(b)}`;
}

export function liveDashboard(lang: 'pt' | 'en', reduce: boolean, control?: LiveControl): LiveDraw {
  const m = MONTH[lang];
  const money = new Intl.NumberFormat(m.locale, { style: 'currency', currency: m.currency, minimumFractionDigits: 2 });
  const balanceOn = (day: number) => m.moves.reduce((b, [at, v]) => (at <= day ? b + v : b), m.start);
  let shown = balanceOn(DAYS);
  let lastT = 0;
  let pos = 1; // 0..1 along the track
  let font = '';
  let valueSize = 0, labelSize = 0, weight = 900;

  return (ctx, img, t, pointer) => {
    const dt = Math.min(0.1, Math.max(0, t - lastT)); lastT = t;
    if (!font) {
      font = getComputedStyle(document.body).fontFamily || 'Lato, sans-serif';
      // Size the text so the day-31 strings are as wide as in the screenshot.
      valueSize = VALUE.digitH / 0.72;
      // Pick the weight whose day-31 width is closest to the screenshot's.
      const want = VALUE.widthAt31[lang];
      let best = 900, err = Infinity;
      for (const w of [700, 900]) {
        ctx.font = `${w} ${valueSize}px ${font}`;
        const e = Math.abs(ctx.measureText(money.format(balanceOn(DAYS))).width - want);
        if (e < err) { err = e; best = w; }
      }
      weight = best;
      ctx.font = `400 20px ${font}`;
      labelSize = 20 * (LABEL.widthAt31[lang] / ctx.measureText(m.label(31)).width);
    }

    // Where the thumb is: the mouse over the phone wins, else the tour.
    let moving = false;
    // The keyboard control, then a finger or the mouse on the phone, then the tour (not with reduced motion).
    const held = control?.day != null ? (control.day - 1) / (DAYS - 1) : pointer ? Math.min(1, Math.max(0, (pointer.x - 0.1) / 0.8)) : null;
    if (held != null) {
      pos = reduce ? held : pos + (held - pos) * Math.min(1, dt * 14);
      moving = true;
    } else if (!reduce) {
      let k = t % TOUR_LEN, from = 1, target = 1;
      for (const [day, go, stay] of TOUR) {
        const to = (day - 1) / (DAYS - 1);
        if (k < go) { target = from + (to - from) * smooth(k / go); moving = true; break; }
        k -= go;
        if (k < stay) { target = to; break; }
        k -= stay;
        from = to;
      }
      pos += (target - pos) * Math.min(1, dt * 18);
    }
    const day = Math.round(pos * (DAYS - 1)) + 1;
    const goal = balanceOn(day);
    shown = reduce ? goal : shown + (goal - shown) * Math.min(1, dt * 10);
    if (Math.abs(goal - shown) < 0.005) shown = goal;

    ctx.drawImage(img, 0, 0);
    // Clean card background over the old label, value and slider.
    ctx.drawImage(img, PATCH_TEXT.x, PATCH_TEXT.row, PATCH_TEXT.w, 1, PATCH_TEXT.x, PATCH_TEXT.y, PATCH_TEXT.w, PATCH_TEXT.h);
    ctx.drawImage(img, PATCH_SLIDER.x, PATCH_SLIDER.row, PATCH_SLIDER.w, 1, PATCH_SLIDER.x, PATCH_SLIDER.y, PATCH_SLIDER.w, PATCH_SLIDER.h);

    ctx.textBaseline = 'alphabetic';
    ctx.fillStyle = 'rgb(196,196,196)';
    ctx.font = `400 ${labelSize}px ${font}`;
    ctx.fillText(m.label(day), LABEL.x, LABEL.base);
    ctx.fillStyle = '#F9FBF9';
    ctx.font = `${weight} ${valueSize}px ${font}`;
    ctx.fillText(money.format(Math.round(shown * 100) / 100), VALUE.x, VALUE.base);

    // Track, fill, day ticks, thumb.
    const x = TRACK.x0 + pos * (TRACK.x1 - TRACK.x0);
    const r = TRACK.h / 2;
    ctx.fillStyle = '#494A49';
    round(ctx, TRACK.x0, TRACK.y - r, TRACK.x1 - TRACK.x0, TRACK.h, r); ctx.fill();
    ctx.fillStyle = '#DA4BDD';
    round(ctx, TRACK.x0, TRACK.y - r, Math.max(TRACK.h, x - TRACK.x0), TRACK.h, r); ctx.fill();
    for (let i = 0; i < DAYS; i++) {
      const tx = TRACK.x0 + (i / (DAYS - 1)) * (TRACK.x1 - TRACK.x0);
      if (i + 1 === day) { ctx.fillStyle = '#DA4BDD'; ctx.fillRect(tx - 2.5, TRACK.y - 5, 5, 10); }
      else { ctx.fillStyle = 'rgba(166,167,166,0.6)'; ctx.fillRect(tx - 1.5, TRACK.y - 1, 3, 2); }
    }
    const todayX = TRACK.x0 + ((TODAY - 1) / (DAYS - 1)) * (TRACK.x1 - TRACK.x0);
    ctx.fillStyle = '#F9FBF9'; ctx.fillRect(todayX - 1.5, TRACK.y - 11, 3, 22);
    ctx.save();
    ctx.shadowColor = 'rgba(15,15,15,0.45)'; ctx.shadowBlur = 8; ctx.shadowOffsetY = 3;
    ctx.fillStyle = '#F9FBF9';
    ctx.beginPath(); ctx.arc(x, TRACK.y, THUMB_R * (moving ? 1.08 : 1), 0, Math.PI * 2); ctx.fill();
    ctx.restore();

    // The day bubble over the thumb while it moves (DaySliderTooltip).
    if (moving) {
      const txt = String(day);
      // Small enough to stay clear of the balance above it (its lowest pixel is at y 502).
      ctx.font = `700 20px ${font}`;
      const w = Math.max(40, ctx.measureText(txt).width + 22), h = 30;
      const bx = Math.min(TRACK.x1 + 18 - w, Math.max(TRACK.x0 - 20, x - w / 2)), by = TRACK.y - THUMB_R - 5 - h;
      ctx.fillStyle = 'rgba(73,74,73,0.95)';
      round(ctx, bx, by, w, h, 10); ctx.fill();
      ctx.beginPath(); ctx.moveTo(x - 5, by + h); ctx.lineTo(x + 5, by + h); ctx.lineTo(x, by + h + 4); ctx.fill();
      ctx.fillStyle = '#fff'; ctx.textAlign = 'center';
      ctx.fillText(txt, bx + w / 2, by + 22);
      ctx.textAlign = 'left';
    }
  };
}

function round(ctx: CanvasRenderingContext2D, x: number, y: number, w: number, h: number, r: number) {
  ctx.beginPath();
  ctx.roundRect(x, y, w, h, r);
}
