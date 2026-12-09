import type { LiveDraw } from './liveDashboard';

/**
 * Step 2's screen (the budget ring) drawn live: the ring picks a slice by itself, or the one under
 * the mouse or finger, like a tap in the app. Others dim, the picked slice grows a little, and the
 * centre shows its name and amount (BudgetDonutChartView). Angles are measured from the screenshot,
 * clockwise from the top, in degrees; the slices follow the order of the allocation list.
 * Named slices are the ones the screenshot's list names; others show their amount and share only.
 */
type Pick = { kind: 'total' | 'cat' | 'tag' | 'head'; a0: number; a1: number; name?: string; value?: string; share?: string };
/** The centre at rest, as the screenshot draws it: total, then the label lines (base = baseline y in px). */
type Centre = { total: string; totalBase: number; totalW: number; lines: string[]; lineBase: number[]; lineW: number; lineX: number | null };
type Ring = { centre: Centre; budget: number; money: (v: number) => string; picks: Pick[]; cats: [number, number][]; tags: [number, number][] };

// 2.0 shots (screens commit 410f5725, iPhone 18 Pro Max framing). Angles measured at r 110 (categories)
// and r 85 (tags); names and values from the allocation list and the card under the ring.
const RING: Record<'pt' | 'en', Ring> = {
  pt: {
    centre: { total: 'R$18.0k', totalBase: 543, totalW: 91, lines: ['Orçamento', 'Total'], lineBase: [567, 586], lineW: 81, lineX: 277 },
    budget: 18000,
    money: (v) => `R$${(v / 1000).toFixed(1)}k`,
    picks: [
      { kind: 'cat', a0: 0.75, a1: 54.75, name: 'Manutenção da casa', value: 'R$3.0k' },
      { kind: 'tag', a0: 0.75, a1: 158.25, name: 'Essenciais', value: 'R$8.2k', share: '46% do orçamento' },
      { kind: 'cat', a0: 57, a1: 77.25, name: 'Empréstimos', value: 'R$1.2k' },
      { kind: 'head', a0: 258, a1: 358.25, name: 'Não alocado', value: 'R$5.6k' },
    ],
    cats: [[0.75, 54.75], [57, 77.25], [79, 92], [94.25, 105.75], [108.25, 118], [120, 129.25], [131.25, 138], [140.5, 144.25],
      [147, 150.5], [153, 154], [156.75, 158], [160, 167.75], [170.75, 173], [175.5, 176.75], [179, 180], [189, 208], [209.5, 217.5],
      [219.75, 225.75], [227.75, 232.25], [234.5, 236.75], [242, 255.25]],
    tags: [[0.75, 158.25], [160.25, 187.25]],
  },
  en: {
    centre: { total: '$8.1k', totalBase: 552, totalW: 59, lines: ['Total Budget'], lineBase: [575], lineW: 91, lineX: null },
    budget: 8100,
    money: (v) => `$${(v / 1000).toFixed(1)}k`,
    picks: [
      { kind: 'cat', a0: 0.75, a1: 106.25, name: 'Home Maintenance', value: '$2.6k' },
      { kind: 'tag', a0: 0.75, a1: 226, name: 'Essentials', value: '$5.3k', share: '65% of budget' },
      { kind: 'cat', a0: 108.75, a1: 155.25, name: 'Taxes', value: '$1.2k' },
      { kind: 'head', a0: 344.25, a1: 358.25, name: 'Unallocated', value: '$419' },
    ],
    cats: [[0.75, 106.25], [108.75, 155.25], [157, 175.75], [178, 189.25], [191.75, 200], [202.5, 205.75], [207.75, 211], [213.25, 215],
      [219, 222.5], [225, 225.75], [227.75, 251.75], [254.25, 256.75], [270, 290], [292, 307.5], [309.5, 315.75], [318.25, 319.75],
      [328.25, 341.25]],
    tags: [[0.75, 226], [228, 268.5]],
  },
};

// Measured from the 640×1391 screenshot: ring centre and radii.
const C = { x: 319.5, y: 554.5 };
const BAND = { r0: 94, r1: 126 }; // category ring (96–124), with a little margin
const TAGB = { r0: 78, r1: 92 }; // tag ring (79–91)
const HOLE = 76;
const BG_DX = 62; // card colour is sampled at C.x ± 62 on the centre line, clear of the centre text
// The phone face is a little bigger than the screen; this maps 0..1 on the face to screenshot pixels.
const FACE = { x0: 0.055, x1: 0.945, y0: 0.03, y1: 0.97, w: 640, h: 1391 };
const TOUR_STEP = 2.4;

const rad = (deg: number) => ((deg - 90) * Math.PI) / 180;

export function liveCategories(lang: 'pt' | 'en', reduce: boolean): LiveDraw {
  const R = RING[lang];
  let font = '';
  let bgL = '', bgR = '';
  let last = -1, fade = 1, grow = 0, lastT = 0;

  const pickAt = (px: number, py: number): Pick | null => {
    const dx = px - C.x, dy = py - C.y, r = Math.hypot(dx, dy);
    let a = (Math.atan2(dx, -dy) * 180) / Math.PI; if (a < 0) a += 360;
    const inRange = ([a0, a1]: [number, number]) => a >= a0 - 1.2 && a <= a1 + 1.2;
    if (r < HOLE) return { kind: 'total', a0: 0, a1: 0 };
    if (r >= TAGB.r0 && r < TAGB.r1) {
      const t = R.tags.find(inRange); if (!t) return null;
      return R.picks.find((p) => p.kind === 'tag' && p.a0 === t[0]) ?? { kind: 'tag', a0: t[0], a1: t[1], value: R.money(((t[1] - t[0]) / 360) * R.budget), share: share(t) };
    }
    if (r >= BAND.r0 && r <= BAND.r1) {
      const head = R.picks.find((p) => p.kind === 'head')!;
      if (a >= head.a0 - 1.2) return head;
      const c = R.cats.find(inRange); if (!c) return null;
      return R.picks.find((p) => p.kind === 'cat' && p.a0 === c[0]) ?? { kind: 'cat', a0: c[0], a1: c[1], value: R.money(((c[1] - c[0] + 2.25) / 360) * R.budget), share: share(c) };
    }
    return null;
  };
  const share = ([a0, a1]: [number, number]) => {
    const pct = Math.max(1, Math.round(((a1 - a0 + 2.25) / 360) * 100));
    return lang === 'pt' ? `${pct}% do orçamento` : `${pct}% of budget`;
  };

  return (ctx, img, t, pointer) => {
    const dt = Math.min(0.1, Math.max(0, t - lastT)); lastT = t;
    if (!font) {
      font = getComputedStyle(document.body).fontFamily || 'Lato, sans-serif';
      // Card colour left and right of the hole: the card is a left-to-right gradient.
      const c = document.createElement('canvas'); c.width = 640; c.height = 1391;
      const k = c.getContext('2d')!; k.drawImage(img, 0, 0);
      // Inside the hole, clear of the centre text.
      const s = (x: number) => { const d = k.getImageData(x, C.y, 1, 1).data; return `${d[0]},${d[1]},${d[2]}`; };
      bgL = s(C.x - BG_DX); bgR = s(C.x + BG_DX);
    }

    // Which part is picked: finger or mouse over the ring, else the tour (total, then each pick).
    let pick: Pick | null = null;
    if (pointer) {
      const px = ((pointer.x - FACE.x0) / (FACE.x1 - FACE.x0)) * FACE.w;
      const py = ((pointer.y - FACE.y0) / (FACE.y1 - FACE.y0)) * FACE.h;
      pick = pickAt(px, py);
    }
    if (!pick) {
      const n = R.picks.length + 1;
      const i = reduce ? 0 : Math.floor(t / TOUR_STEP) % n;
      pick = i === 0 ? { kind: 'total', a0: 0, a1: 0 } : R.picks[i - 1];
    }
    const id = pick.kind + pick.a0;
    if (last !== hash(id)) { last = hash(id); fade = reduce ? 1 : 0; grow = 0; }
    fade = Math.min(1, fade + dt * 5);
    grow = reduce ? 1 : Math.min(1, grow + dt * 6);

    ctx.drawImage(img, 0, 0);
    const g = ctx.createLinearGradient(C.x - BG_DX, 0, C.x + BG_DX, 0);
    const dim = (a: number) => { g.addColorStop(0, `rgba(${bgL},${a})`); g.addColorStop(1, `rgba(${bgR},${a})`); };

    if (pick.kind !== 'total') {
      dim(0.68);
      ctx.fillStyle = g;
      // Dim everything in the two rings, then draw the picked part back on top, a little bigger.
      ring(ctx, BAND.r0, BAND.r1, 0, 360); ctx.fill();
      ring(ctx, TAGB.r0, TAGB.r1, 0, 360); ctx.fill();
      const band = pick.kind === 'tag' ? TAGB : BAND;
      const s = 1 + 0.035 * ease(grow);
      ctx.save();
      ring(ctx, band.r0, band.r1 + 6, pick.a0 - 1, pick.a1 + 1); ctx.clip();
      ctx.translate(C.x, C.y); ctx.scale(s, s); ctx.translate(-C.x, -C.y);
      ctx.drawImage(img, 0, 0);
      ctx.restore();
    }

    // The centre: a clean hole, then the readout.
    const h = ctx.createLinearGradient(C.x - BG_DX, 0, C.x + BG_DX, 0);
    h.addColorStop(0, `rgb(${bgL})`); h.addColorStop(1, `rgb(${bgR})`);
    ctx.fillStyle = h;
    ctx.beginPath(); ctx.arc(C.x, C.y, HOLE, 0, Math.PI * 2); ctx.fill();

    ctx.globalAlpha = ease(fade);
    ctx.textAlign = 'center'; ctx.textBaseline = 'alphabetic';
    const dy = (1 - ease(fade)) * 6;
    if (pick.kind === 'total') {
      const c = R.centre;
      ctx.fillStyle = '#F9FBF9'; ctx.font = `700 ${sized(ctx, font, c.total, 700, c.totalW)}px ${font}`;
      ctx.fillText(c.total, C.x, c.totalBase + dy);
      const wide = c.lines.reduce((a, b) => (b.length > a.length ? b : a));
      ctx.fillStyle = 'rgb(190,190,190)'; ctx.font = `400 ${sized(ctx, font, wide, 400, c.lineW)}px ${font}`;
      if (c.lineX != null) ctx.textAlign = 'left';
      c.lines.forEach((l, i) => ctx.fillText(l, c.lineX ?? C.x, c.lineBase[i] + dy));
      ctx.textAlign = 'center';
    } else {
      const lines: [string, string, string][] = [];
      if (pick.kind === 'head') lines.push(['?', `700 23px ${font}`, 'rgb(190,190,190)']);
      if (pick.name) {
        // Shrink a long name to fit the hole before cutting it.
        let size = 16; ctx.font = `400 ${size}px ${font}`;
        while (size > 12 && ctx.measureText(pick.name).width > 138) { size -= 0.5; ctx.font = `400 ${size}px ${font}`; }
        lines.push([fit(ctx, pick.name, `400 ${size}px ${font}`, 138), `400 ${size}px ${font}`, 'rgb(200,200,200)']);
      }
      if (pick.value) lines.push([pick.value, `700 27px ${font}`, '#F9FBF9']);
      if (pick.share) lines.push([pick.share, `400 13.5px ${font}`, pick.kind === 'tag' ? tagColor(pick, R) : 'rgb(190,190,190)']);
      const gap = 27, top = C.y - ((lines.length - 1) * gap) / 2 + 8;
      lines.forEach(([txt, f, col], i) => { ctx.font = f; ctx.fillStyle = col; ctx.fillText(txt, C.x, top + i * gap + dy); });
    }
    ctx.globalAlpha = 1; ctx.textAlign = 'left';
  };
}

function tagColor(p: Pick, R: Ring) { return p.a0 === R.tags[0][0] ? '#818CF8' : '#2DD4BF'; }

/** The font size (px) at which `text` is `w` px wide, as measured in the screenshot. */
function sized(ctx: CanvasRenderingContext2D, font: string, text: string, weight: number, w: number) {
  ctx.font = `${weight} 20px ${font}`;
  return (20 * w) / ctx.measureText(text).width;
}

function fit(ctx: CanvasRenderingContext2D, s: string, f: string, max: number) {
  ctx.font = f;
  if (ctx.measureText(s).width <= max) return s;
  let out = s; while (out.length > 3 && ctx.measureText(out + '…').width > max) out = out.slice(0, -1);
  return out + '…';
}

function ring(ctx: CanvasRenderingContext2D, r0: number, r1: number, a0: number, a1: number) {
  ctx.beginPath();
  ctx.arc(C.x, C.y, r1, rad(a0), rad(a1));
  ctx.arc(C.x, C.y, r0, rad(a1), rad(a0), true);
  ctx.closePath();
}

const ease = (x: number) => 1 - Math.pow(1 - x, 3);
function hash(s: string) { let h = 0; for (const c of s) h = (h * 31 + c.charCodeAt(0)) | 0; return h; }
