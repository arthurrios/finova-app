// Makes the share images (Open Graph, 1200x630) for every page and language: public/og/{lang}/{key}.png.
// Run by hand after a headline or screenshot changes: `node scripts/og.mjs`. Needs Google Chrome for Testing
// (Playwright's copy) or set CHROME to a Chrome binary. Each page gets its own picture; none is repeated.
import { execFileSync } from 'node:child_process';
import { mkdirSync, writeFileSync, existsSync, rmSync } from 'node:fs';
import { join, dirname } from 'node:path';
import { fileURLToPath } from 'node:url';
import { tmpdir, homedir } from 'node:os';

const ROOT = join(dirname(fileURLToPath(import.meta.url)), '..');
const PUB = join(ROOT, 'public');
const CHROME = process.env.CHROME ?? join(homedir(), 'Library/Caches/ms-playwright/chromium-1248/chrome-mac-arm64/Google Chrome for Testing.app/Contents/MacOS/Google Chrome for Testing');
if (!existsSync(CHROME)) { console.error('Chrome not found. Set CHROME=/path/to/chrome'); process.exit(1); }

// key, then per language: small label over the headline, the headline (the page's own h1), and the visual.
// visual: a screen name from public/screens, or a drawn one: 'android' | 'data' | 'policy' | 'sync'.
const PAGES = [
  { key: 'home', shot: 'dashboard', pt: ['Para iPhone, iPad e iPhone Duo', 'Seu dinheiro, mês a mês'], en: ['For iPhone, iPad and iPhone Duo', 'Your money, month by month'] },
  { key: 'cards-installments', shot: 'statement', pt: ['Cartões, faturas e parcelas', 'Uma compra, doze meses no lugar certo'], en: ['Cards, statements and installments', 'One purchase, twelve months in the right place'] },
  { key: 'budgets', shot: 'allocations', pt: ['Orçamento e alocações', 'Cada real do mês já tem um lugar'], en: ['Budgets and allocations', 'Every dollar of the month already has a place'] },
  { key: 'recurring-bills', shot: 'notifications', pt: ['Contas que se repetem e lembretes', 'Lance a conta uma vez. O Nituva lembra todo mês'], en: ['Repeating bills and reminders', 'Add the bill once. Nituva reminds you every month'] },
  { key: 'month-ahead', shot: 'ahead', pt: ['O mês que vem, hoje', 'Saiba hoje quanto vai sobrar em fevereiro'], en: ['Next month, today', 'Know today what is left in February'] },
  { key: 'wallets', shot: 'wallets', pt: ['Carteiras em outra moeda', 'Seu dinheiro em dólar, sem misturar com o real'], en: ['Wallets in other currencies', 'Your money in euros, kept apart from your dollars'] },
  { key: 'pdf-import', shot: 'pdf-review', pt: ['Fatura em PDF', 'A fatura do banco entra no Nituva em um minuto'], en: ['PDF statements', 'Your bank statement in Nituva in a minute'] },
  { key: 'categories', shot: 'category-picker', pt: ['Categorias', 'As categorias da sua vida, não as de um app'], en: ['Categories', 'The categories of your life, not of an app'] },
  { key: 'sync', draw: 'sync', pt: ['Nituva Plus', 'Seu iPhone e seu Android com os mesmos dados, na sua nuvem'], en: ['Nituva Plus', 'Your iPhone and your Android with the same data, in your own cloud'] },
  { key: 'your-data', draw: 'data', pt: ['Privacidade', 'Por que seus dados financeiros estão seguros no Nituva'], en: ['Privacy', 'Why your financial data is safe with Nituva'] },
  { key: 'android', draw: 'android', pt: ['Android', 'Teste o Nituva no Android antes de todo mundo'], en: ['Android', 'Try Nituva on Android before everyone else'] },
  { key: 'clean-pdf', draw: 'clean', pt: ['Adicione seu banco ao Nituva', 'Limpar um PDF de banco'], en: ['Add your bank to Nituva', 'Clean a bank PDF'] },
  { key: 'plans', draw: 'plans', pt: ['Planos', 'Comece grátis. Assine quando quiser mais.'], en: ['Plans', 'Start free. Subscribe when you want more.'] },
  { key: 'groups', draw: 'groups', pt: ['Grupos da família', 'Um orçamento da casa, cada um no seu celular'], en: ['Family groups', 'One budget for the home, each on their own phone'] },
  { key: 'privacy', draw: 'policy', pt: ['Nituva', 'Política de privacidade'], en: ['Nituva', 'Privacy policy'] },
];

const MARK = `<svg width="40" height="40" viewBox="0 0 144 144"><polygon points="47,23 103,23 65,88 9,88" fill="#7A2F7C" stroke="#7A2F7C" stroke-width="9" stroke-linejoin="round"/><polygon points="94,55 136,55 96,120 40,120 52,95 67,95" fill="#DA4BDD" stroke="#DA4BDD" stroke-width="9" stroke-linejoin="round"/></svg>`;
const font = (w, f) => `@font-face{font-family:Lato;font-weight:${w};src:url('file://${PUB}/fonts/${f}')}`;

function drawn(kind, lang) {
  const pt = lang === 'pt';
  if (kind === 'android') {
    const days = Array.from({ length: 14 }, (_, i) => `<li${i === 13 ? ' class="on"' : ''}>${i + 1}</li>`).join('');
    return `<div class="card"><div class="row"><b>12+</b><span>${pt ? 'pessoas no teste' : 'people in the test'}</span></div><div class="row"><b>14</b><span>${pt ? 'dias seguidos' : 'days in a row'}</span></div><ol class="days">${days}</ol></div>`;
  }
  if (kind === 'data') {
    const items = pt ? ['Lançamentos', 'Cartões e faturas', 'Orçamentos', 'Categorias'] : ['Entries', 'Cards and statements', 'Budgets', 'Categories'];
    return `<div class="card"><p class="cap">${pt ? 'Fica no seu celular' : 'Stays on your phone'}</p>${items.map((t) => `<div class="chk"><i>✓</i>${t}</div>`).join('')}</div>`;
  }
  if (kind === 'clean') {
    // A statement whose names and amounts turn into fake ones. Made-up rows only; never a real PDF.
    const rows = pt
      ? [['Padaria Sol Nascente', 'Loja Exemplo 1', 'R$ 23,90', 'R$ 41,17'], ['PIX Ana Ribeiro', 'PIX Pessoa A', 'R$ 150,00', 'R$ 96,40'], ['Mercado Bom Preço', 'Loja Exemplo 2', 'R$ 312,58', 'R$ 287,03']]
      : [['Sunrise Bakery', 'Example Shop 1', 'R$ 23,90', 'R$ 41,17'], ['PIX Ana Ribeiro', 'PIX Person A', 'R$ 150,00', 'R$ 96,40'], ['Good Price Market', 'Example Shop 2', 'R$ 312,58', 'R$ 287,03']];
    return `<div class="card doc clean"><p class="h">${pt ? 'Fatura · dezembro' : 'Card bill · December'}</p>${rows.map(([a, b, x, y]) => `<div class="cr"><span><s>${a}</s><b>${b}</b></span><span class="v"><s>${x}</s><b>${y}</b></span></div>`).join('')}<p class="dev">${pt ? 'Tudo neste aparelho' : 'All on this device'}</p></div>`;
  }
  if (kind === 'plans') {
    const rows = pt ? [['Grátis', 'R$ 0'], ['Nituva Plus', 'R$ 79,90/ano'], ['Família', 'R$ 119,90/ano']] : [['Free', '$0'], ['Nituva Plus', '$24.99/year'], ['Family', '$39.99/year']];
    return `<div class="card">${rows.map(([n, v], i) => `<div class="row${i === 1 ? ' hi' : ''}"><span>${n}</span><b class="pv">${v}</b></div>`).join('')}</div>`;
  }
  if (kind === 'groups') {
    const ppl = pt ? [['A', 'Ana', 'Dona do grupo'], ['B', 'Bruno', 'Pode lançar'], ['C', 'Clara', 'Só vê']] : [['A', 'Ana', 'Group owner'], ['B', 'Ben', 'Can add'], ['C', 'Clara', 'View only']];
    return `<div class="card"><p class="cap">${pt ? 'Casa · 3 de 6 pessoas' : 'Home · 3 of 6 people'}</p>${ppl.map(([a, n, r]) => `<div class="chk"><i>${a}</i>${n}<small class="sm">${r}</small></div>`).join('')}</div>`;
  }
  if (kind === 'policy') {
    const lines = [88, 72, 80, 64, 76, 58].map((w) => `<span style="width:${w}%"></span>`);
    const heads = pt ? ['1. Quem somos', '2. O que coletamos', '3. Por que usamos'] : ['1. Who we are', '2. What we collect', '3. Why we use it'];
    return `<div class="card doc">${heads.map((h, i) => `<p class="h">${h}</p><div class="lines">${lines.slice(i, i + 3).join('')}</div>`).join('')}</div>`;
  }
  // sync: an iPhone and an Android phone showing the same entries, joined through the user's own cloud.
  const rows = pt
    ? [['Mercado', '−R$ 412,37'], ['Salário', '+R$ 8.500,00'], ['Academia', '−R$ 129,90'], ['Internet', '−R$ 119,90'], ['Farmácia', '−R$ 86,45']]
    : [['Groceries', '−$412.37'], ['Salary', '+$8,500.00'], ['Gym', '−$129.90'], ['Internet', '−$59.90'], ['Pharmacy', '−$86.45']];
  const list = rows.map(([t, v], i) => `<div class="sr${i === 1 ? ' new' : ''}"><i></i><span>${t}</span><b class="${v.startsWith('+') ? 'in' : ''}">${v}</b></div>`).join('');
  const phone = (cls, name) => `<div class="sp ${cls}"><div class="cam"></div><p class="st">${name}</p><div class="bal"><small>${pt ? 'Saldo no dia 31' : 'Balance on the 31st'}</small><b>${pt ? 'R$ 71.718,30' : '$14,575.69'}</b><span><i></i></span></div><p class="sh">${pt ? 'Lançamentos' : 'Entries'}</p>${list}</div>`;
  return `<div class="sync">${phone('ios', 'iPhone')}<div class="link"><svg width="64" height="64" viewBox="0 0 24 24" fill="none" stroke="#fff" stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round"><path d="M7 18a5 5 0 0 1-.6-9.96A6 6 0 0 1 18 9a4.5 4.5 0 0 1-.5 9z"/><path d="m10 13 1.6 1.6L15 11"/></svg><small>${pt ? 'Sua nuvem' : 'Your cloud'}</small></div>${phone('and', 'Android')}</div>`;
}

function html(p, lang) {
  const [kicker, title] = p[lang];
  const right = p.shot
    ? `<div class="phone"><img src="file://${PUB}/screens/${lang}-${p.shot}.webp"></div>`
    : `<div class="draw">${drawn(p.draw, lang)}</div>`;
  const size = title.length > 52 ? 54 : title.length > 36 ? 62 : 72;
  return `<!doctype html><meta charset="utf-8"><style>
${font(400, 'Lato-Regular.ttf')}${font(700, 'Lato-Bold.ttf')}${font(900, 'Lato-Black.ttf')}
*{box-sizing:border-box;margin:0;padding:0}
html,body{width:1200px;height:630px;overflow:hidden}
body{font-family:Lato;color:#fff;background:#0F0F0F;position:relative}
.bg{position:absolute;inset:0;background:
 radial-gradient(70% 90% at 100% 100%, #6E1F70 0%, rgba(110,31,112,0) 70%),
 radial-gradient(60% 70% at 85% 10%, rgba(218,75,221,.55) 0%, rgba(218,75,221,0) 70%),
 radial-gradient(50% 60% at 0% 100%, #160816 0%, rgba(22,8,22,0) 80%)}
.copy{position:absolute;left:72px;top:64px;bottom:64px;width:620px;display:flex;flex-direction:column}
.brand{display:flex;align-items:center;gap:14px;font-weight:900;font-size:30px;letter-spacing:-.01em}
.tile{width:56px;height:56px;border-radius:14px;background:#1B1B1B;display:grid;place-items:center;box-shadow:inset 0 0 0 1px rgba(255,255,255,.1)}
.mid{margin-top:auto;margin-bottom:auto}
.kicker{display:flex;align-items:center;gap:10px;font-size:22px;color:rgba(255,255,255,.75);margin-bottom:18px}
.kicker:before{content:"";width:8px;height:8px;border-radius:50%;background:#DA4BDD}
h1{text-wrap:balance;font-weight:900;font-size:${size}px;line-height:1.06;letter-spacing:-.02em}
.url{font-size:22px;font-weight:700;color:rgba(255,255,255,.6)}
.phone{position:absolute;right:88px;top:70px;width:330px;padding:10px;border-radius:52px;background:#111;box-shadow:0 30px 80px rgba(0,0,0,.5),inset 0 0 0 1px rgba(255,255,255,.12);transform:rotate(4deg)}
.phone img{display:block;width:100%;border-radius:42px}
.draw{position:absolute;right:72px;top:0;bottom:0;width:420px;display:flex;align-items:center;justify-content:center}
.card{width:100%;padding:36px;border-radius:28px;background:rgba(20,20,20,.65);box-shadow:inset 0 0 0 1px rgba(255,255,255,.14)}
.row{display:flex;align-items:baseline;gap:16px;margin-bottom:14px}
.row b{font-size:64px;font-weight:900;line-height:1;min-width:120px}
.row span{font-size:24px;color:rgba(255,255,255,.8)}
.days{list-style:none;display:grid;grid-template-columns:repeat(7,1fr);gap:8px;margin-top:10px}
.days li{aspect-ratio:1;display:grid;place-items:center;border-radius:10px;font-size:16px;font-weight:700;background:rgba(218,75,221,.18);box-shadow:inset 0 0 0 1px rgba(218,75,221,.35)}
.days li.on{background:#DA4BDD;box-shadow:none}
.row.hi{padding:12px 16px;margin:0 -16px 14px;border-radius:16px;background:rgba(218,75,221,.18);box-shadow:inset 0 0 0 1px rgba(218,75,221,.45)}
.row b.pv{font-size:34px;min-width:0;margin-left:auto}
.chk .sm{margin-left:auto;font-size:20px;font-weight:400;color:rgba(255,255,255,.7)}
.cap{font-size:22px;color:rgba(255,255,255,.7);margin-bottom:18px}
.chk{display:flex;align-items:center;gap:14px;font-size:28px;font-weight:700;padding:12px 0;border-top:1px solid rgba(255,255,255,.08)}
.chk i{font-style:normal;width:34px;height:34px;border-radius:50%;background:#DA4BDD;display:grid;place-items:center;font-size:18px}
.doc{background:#F9FBF9;color:#171717;transform:rotate(3deg)}
.doc .h{font-weight:900;font-size:22px;margin:4px 0 12px}
.lines span{display:block;height:10px;border-radius:5px;background:#D9DCD9;margin-bottom:10px}
.lines{margin-bottom:16px}
.sync{position:relative;display:flex;align-items:center;gap:0;width:470px;justify-content:space-between}
.sync:before{content:"";position:absolute;left:150px;right:150px;top:50%;border-top:2px dashed rgba(218,75,221,.6)}
.sp{position:relative;width:200px;height:410px;padding:40px 14px 14px;background:#F9FBF9;color:#171717;box-shadow:0 24px 60px rgba(0,0,0,.5),0 0 0 8px #111,0 0 0 9px rgba(255,255,255,.14)}
.sp.ios{border-radius:34px;transform:rotate(-5deg)}
.sp.and{border-radius:22px;transform:rotate(5deg)}
.sp .cam{position:absolute;top:12px;left:50%;transform:translateX(-50%);background:#111}
.sp.ios .cam{width:64px;height:18px;border-radius:10px}
.sp.and .cam{width:12px;height:12px;border-radius:50%}
.st{font-size:11px;font-weight:700;color:#8A8F8A;text-transform:none}
.sh{font-size:15px;font-weight:900;margin:12px 0 8px}
.bal{margin-top:6px;padding:12px;border-radius:14px;background:#171717;color:#fff;display:flex;flex-direction:column;gap:2px}
.bal small{font-size:10px;color:rgba(255,255,255,.6)}
.bal b{font-size:19px;font-weight:900;font-variant-numeric:tabular-nums}
.bal span{display:block;height:4px;border-radius:2px;background:rgba(255,255,255,.15);margin-top:8px}
.bal span i{display:block;width:72%;height:100%;border-radius:2px;background:#DA4BDD}
.sr{display:flex;align-items:center;gap:8px;padding:7px 8px;border-radius:10px;font-size:12px;margin-bottom:4px;background:#fff;box-shadow:0 0 0 1px rgba(23,23,23,.06)}
.sr i{width:18px;height:18px;border-radius:6px;background:#F3E3F3;flex:none}
.sr span{flex:1;font-weight:700;white-space:nowrap;overflow:hidden;text-overflow:ellipsis}
.sr b{font-weight:700;font-variant-numeric:tabular-nums;white-space:nowrap}
.sr b.in{color:#1F9D6B}
.sr.new{box-shadow:0 0 0 2px #DA4BDD;background:#FDF5FD}
.clean{transform:rotate(-2deg)}
.cr{display:flex;justify-content:space-between;gap:16px;padding:12px 0;border-top:1px solid #E5E6E5;font-size:17px}
.cr span{display:flex;flex-direction:column;gap:2px}.cr .v{text-align:right}
.cr s{color:#A1A2A1}.cr b{color:#A52FA8;font-weight:900}
.dev{display:flex;align-items:center;gap:8px;margin-top:14px;font-size:15px;font-weight:700;color:#1FA342}
.dev:before{content:"";width:8px;height:8px;border-radius:50%;background:#1FA342}
.link{position:relative;z-index:1;display:flex;flex-direction:column;align-items:center;gap:6px;padding:16px 12px;border-radius:20px;background:#1B1B1B;box-shadow:inset 0 0 0 1px rgba(255,255,255,.16);font-size:14px;color:rgba(255,255,255,.8)}
</style><div class="bg"></div>${right}
<div class="copy"><div class="brand"><span class="tile">${MARK}</span>Nituva</div>
<div class="mid"><p class="kicker">${kicker}</p><h1>${title}</h1></div><p class="url">nituva.com</p></div>`;
}

const tmp = join(tmpdir(), `nituva-og-${process.pid}`);
mkdirSync(tmp, { recursive: true });
for (const lang of ['pt', 'en']) {
  mkdirSync(join(PUB, 'og', lang), { recursive: true });
  for (const p of PAGES.filter((q) => !process.env.ONLY || process.env.ONLY.split(',').includes(q.key))) {
    const file = join(tmp, `${lang}-${p.key}.html`);
    writeFileSync(file, html(p, lang));
    const png = join(PUB, 'og', lang, `${p.key}.png`);
    execFileSync(CHROME, ['--headless=new', '--hide-scrollbars', '--force-device-scale-factor=1', '--allow-file-access-from-files',
      '--virtual-time-budget=3000', `--window-size=1200,630`, `--screenshot=${png}`, `file://${file}`], { stdio: 'ignore' });
    console.log('og', lang, p.key);
  }
}
rmSync(tmp, { recursive: true, force: true });
