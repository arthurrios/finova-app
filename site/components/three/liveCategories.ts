import type { LiveDraw } from './liveDashboard';

/**
 * Step 2's screen (the budget ring) drawn live: the ring picks a slice by itself, or the one under
 * the mouse or finger, like a tap in the app. Others dim, the picked slice grows a little, and the
 * centre shows its name and amount (BudgetDonutChartView). Angles are measured from the screenshot,
 * clockwise from the top, in degrees; the slices follow the order of the allocation list.
 * Named slices are the ones the screenshot's list names; others show their amount and share only.
 */
type Pick = { kind: 'total' | 'cat' | 'tag' | 'head'; a0: number; a1: number; name?: string; value?: string; share?: string };
type Ring = { total: string; totalLines: string[]; budget: number; money: (v: number) => string; picks: Pick[]; cats: [number, number][]; tags: [number, number][] };

const RING: Record<'pt' | 'en', Ring> = {
  pt: {
    total: 'R$16.0k', totalLines: ['Orçamento', 'Total'], budget: 16000,
    money: (v) => `R$${(v / 1000).toFixed(1)}k`,
    picks: [
      { kind: 'cat', a0: 1, a1: 64.25, name: 'Manutenção da casa', value: 'R$3.0k' },
      { kind: 'tag', a0: 1.25, a1: 184.75, name: 'Essenciais', value: 'R$8.2k', share: '51% do orçamento' },
      { kind: 'cat', a0: 66.5, a1: 90.25, name: 'Empréstimos', value: 'R$1.2k' },
      { kind: 'head', a0: 287.5, a1: 358.5, name: 'Não alocado', value: 'R$3.4k' },
    ],
    cats: [[1, 64.25], [66.5, 90.25], [93, 107.75], [110, 123.75], [127, 138], [140.75, 151], [153.5, 161.5], [164.25, 169.25], [172, 176], [187.5, 200.75], [203, 212.75], [215.25, 218.5], [232.5, 254], [256.75, 265], [267.75, 275.25], [277.75, 281]],
    tags: [[1.25, 184.75], [187, 230]],
  },
  en: {
    total: '$8.6k', totalLines: ['Total Budget'], budget: 8600,
    money: (v) => `$${(v / 1000).toFixed(1)}k`,
    picks: [
      { kind: 'cat', a0: 1, a1: 104.75, name: 'Home Maintenance', value: '$2.6k' },
      { kind: 'tag', a0: 1.25, a1: 222.5, name: 'Essentials', value: '$5.3k', share: '62% of budget' },
      { kind: 'cat', a0: 107, a1: 153.25, name: 'Taxes', value: '$1.2k' },
      { kind: 'head', a0: 322.5, a1: 358.5, name: 'Unallocated', value: '$961' },
    ],
    cats: [[1, 104.75], [107, 153.25], [155.5, 173.75], [176.25, 186.5], [188.25, 197.25], [199.75, 202.5], [205.25, 207.75], [210.75, 211.75], [225.5, 241], [243.5, 255], [257.5, 259.75], [270, 288.75], [291.75, 306.25], [308.75, 313.5]],
    tags: [[1.25, 222.5], [225.5, 267.5]],
  },
};

// Measured from the 640×1391 screenshot: ring centre and radii (85pt = 134.5px).
const C = { x: 319.5, y: 606.5 };
const BAND = { r0: 101, r1: 138 }; // category ring, with a little margin
const TAGB = { r0: 85, r1: 100 };
const HOLE = 84;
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
      return R.picks.find((p) => p.kind === 'cat' && p.a0 === c[0]) ?? { kind: 'cat', a0: c[0], a1: c[1], value: R.money(((c[1] - c[0] + 2.5) / 360) * R.budget), share: share(c) };
    }
    return null;
  };
  const share = ([a0, a1]: [number, number]) => {
    const pct = Math.round(((a1 - a0 + 2.5) / 360) * 100);
    return lang === 'pt' ? `${pct}% do orçamento` : `${pct}% of budget`;
  };

  return (ctx, img, t, pointer) => {
    const dt = Math.min(0.1, Math.max(0, t - lastT)); lastT = t;
    if (!font) {
      font = getComputedStyle(document.body).fontFamily || 'Lato, sans-serif';
      // Card colour left and right of the hole: the card is a left-to-right gradient.
      const c = document.createElement('canvas'); c.width = 640; c.height = 1391;
      const k = c.getContext('2d')!; k.drawImage(img, 0, 0);
      // Inside the hole, clear of the centre text (radius ~72 < 84).
      const s = (x: number) => { const d = k.getImageData(x, C.y - 32, 1, 1).data; return `${d[0]},${d[1]},${d[2]}`; };
      bgL = s(C.x - 66); bgR = s(C.x + 66);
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
    const g = ctx.createLinearGradient(C.x - 66, 0, C.x + 66, 0);
    const dim = (a: number) => { g.addColorStop(0, `rgba(${bgL},${a})`); g.addColorStop(1, `rgba(${bgR},${a})`); };

    if (pick.kind !== 'total') {
      dim(0.68);
      ctx.fillStyle = g;
      // Dim everything in the two rings, then draw the picked part back on top, a little bigger.
      ring(ctx, BAND.r0 - 3, BAND.r1, 0, 360); ctx.fill();
      ring(ctx, TAGB.r0 - 1, TAGB.r1, 0, 360); ctx.fill();
      const band = pick.kind === 'tag' ? TAGB : BAND;
      const s = 1 + 0.035 * ease(grow);
      ctx.save();
      ring(ctx, band.r0 - 3, band.r1 + 8, pick.a0 - 1, pick.a1 + 1); ctx.clip();
      ctx.translate(C.x, C.y); ctx.scale(s, s); ctx.translate(-C.x, -C.y);
      ctx.drawImage(img, 0, 0);
      ctx.restore();
    }

    // The centre: a clean hole, then the readout.
    const h = ctx.createLinearGradient(C.x - 66, 0, C.x + 66, 0);
    h.addColorStop(0, `rgb(${bgL})`); h.addColorStop(1, `rgb(${bgR})`);
    ctx.fillStyle = h;
    ctx.beginPath(); ctx.arc(C.x, C.y, HOLE, 0, Math.PI * 2); ctx.fill();

    ctx.globalAlpha = ease(fade);
    ctx.textAlign = 'center'; ctx.textBaseline = 'alphabetic';
    const dy = (1 - ease(fade)) * 6;
    if (pick.kind === 'total') {
      ctx.fillStyle = '#F9FBF9'; ctx.font = `700 33px ${font}`;
      ctx.fillText(R.total, C.x, C.y - 12 + dy);
      ctx.fillStyle = 'rgb(190,190,190)'; ctx.font = `400 19px ${font}`;
      R.totalLines.forEach((l, i) => ctx.fillText(l, C.x, C.y + 16 + i * 22 + dy));
    } else {
      const lines: [string, string, string][] = [];
      if (pick.kind === 'head') lines.push(['?', `700 26px ${font}`, 'rgb(190,190,190)']);
      if (pick.name) {
        // Shrink a long name to fit the hole before cutting it.
        let size = 18; ctx.font = `400 ${size}px ${font}`;
        while (size > 13 && ctx.measureText(pick.name).width > 156) { size -= 0.5; ctx.font = `400 ${size}px ${font}`; }
        lines.push([fit(ctx, pick.name, `400 ${size}px ${font}`, 156), `400 ${size}px ${font}`, 'rgb(200,200,200)']);
      }
      if (pick.value) lines.push([pick.value, `700 30px ${font}`, '#F9FBF9']);
      if (pick.share) lines.push([pick.share, `400 15px ${font}`, pick.kind === 'tag' ? tagColor(pick, R) : 'rgb(190,190,190)']);
      const gap = 30, top = C.y - ((lines.length - 1) * gap) / 2 + 8;
      lines.forEach(([txt, f, col], i) => { ctx.font = f; ctx.fillStyle = col; ctx.fillText(txt, C.x, top + i * gap + dy); });
    }
    ctx.globalAlpha = 1; ctx.textAlign = 'left';
  };
}

function tagColor(p: Pick, R: Ring) { return p.a0 === R.tags[0][0] ? '#818CF8' : '#2DD4BF'; }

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
