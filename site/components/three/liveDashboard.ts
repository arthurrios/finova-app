/**
 * Draws the dashboard screenshot with a live month card on top: the day slider moves, the label
 * reads "Saldo no dia N", and the balance rolls to that day's balance, as in the app
 * (MonthBudgetCard + DaySlider). Coordinates are pixels of the 640×1391 screenshot, measured from it.
 *
 * December data: the day-31 balance, used and limit match the screenshot. The day-by-day entries are
 * placeholders that end on the same day-31 balance, until the 2.0 demo seed gives the real ones.
 */
export type LiveDraw = (ctx: CanvasRenderingContext2D, img: HTMLImageElement, t: number, pointer: { x: number; y: number } | null) => void;

type Month = { start: number; moves: [number, number][]; label: (d: number) => string; locale: string; currency: string };

const MONTH: Record<'pt' | 'en', Month> = {
  pt: {
    start: 79512.4, locale: 'pt-BR', currency: 'BRL',
    label: (d) => `Saldo no dia ${d}`,
    moves: [[3, -1719.62], [5, 12400], [10, -3200], [15, -1150], [18, -890.4], [22, -2054.76]],
  },
  en: {
    start: 18412.3, locale: 'en-US', currency: 'USD',
    label: (d) => `Balance on the ${d}${ord(d)}`,
    moves: [[3, -948.79], [5, 4800], [10, -1850], [15, -620], [18, -286.91], [22, -196.98]],
  },
};

function ord(d: number) {
  if (d % 100 >= 11 && d % 100 <= 13) return 'th';
  return ['th', 'st', 'nd', 'rd'][d % 10] ?? 'th';
}

const DAYS = 31;
// Measured from the screenshot.
const TRACK = { x0: 64, x1: 576, y: 605.5, h: 6 };
const THUMB_R = 19;
const LABEL = { x: 64, base: 471, widthAt31: { pt: 144, en: 188 } };
const VALUE = { x: 66, base: 543, digitH: 31 };
// Card background is a left-to-right gradient; rows 490 and 640 are clean, so they are stretched over the patches.
const PATCH_TEXT = { x: 56, y: 444, w: 412, h: 114, row: 490 };
const PATCH_SLIDER = { x: 34, y: 558, w: 578, h: 82, row: 640 };

// The demo, as a thumb would do it: [day, seconds to get there, seconds to stay].
const TOUR: [number, number, number][] = [[31, 0, 1.6], [1, 1.4, 0.8], [5, 0.7, 1.1], [15, 0.9, 0.9], [31, 1.1, 2.0]];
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
      // Pick the weight whose day-31 width is closest to the screenshot's 258px.
      const want = 258;
      let best = 900, err = Infinity;
      for (const w of [700, 900]) {
        ctx.font = `${w} ${valueSize}px ${font}`;
        const e = Math.abs(ctx.measureText(money.format(balanceOn(DAYS))).width - want * (lang === 'en' ? 218 / 258 : 1));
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
    ctx.save();
    ctx.shadowColor = 'rgba(15,15,15,0.45)'; ctx.shadowBlur = 8; ctx.shadowOffsetY = 3;
    ctx.fillStyle = '#F9FBF9';
    ctx.beginPath(); ctx.arc(x, TRACK.y, THUMB_R * (moving ? 1.08 : 1), 0, Math.PI * 2); ctx.fill();
    ctx.restore();

    // The day bubble over the thumb while it moves (DaySliderTooltip).
    if (moving) {
      const txt = String(day);
      ctx.font = `700 24px ${font}`;
      const w = Math.max(48, ctx.measureText(txt).width + 26), h = 38;
      const bx = Math.min(TRACK.x1 + 20 - w, Math.max(TRACK.x0 - 20, x - w / 2)), by = TRACK.y - THUMB_R - 12 - h;
      ctx.fillStyle = 'rgba(73,74,73,0.95)';
      round(ctx, bx, by, w, h, 12); ctx.fill();
      ctx.beginPath(); ctx.moveTo(x - 7, by + h); ctx.lineTo(x + 7, by + h); ctx.lineTo(x, by + h + 7); ctx.fill();
      ctx.fillStyle = '#fff'; ctx.textAlign = 'center';
      ctx.fillText(txt, bx + w / 2, by + 27);
      ctx.textAlign = 'left';
    }
  };
}

function round(ctx: CanvasRenderingContext2D, x: number, y: number, w: number, h: number, r: number) {
  ctx.beginPath();
  ctx.roundRect(x, y, w, h, r);
}
