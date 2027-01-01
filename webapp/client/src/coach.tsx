// Guides that point at the real buttons while the person uses them. The list and the texts belong to the phone apps
// (coachMarks.<guide>.<step>); the ones in `webStart` are only here. A guide never saves anything by itself.
import { useEffect, useLayoutEffect, useRef, useState } from 'react';
import { monthOf } from './model';
import { go, usePath } from './router';
import { useStore, type Layer, type Store } from './store';
import { Button, Icon, Panel } from './ui';

type Find = () => Element | null | undefined;
interface Step { id: string; text: string; /** What it points at. Missing: a card in the middle. */ at?: Find; /** The window it belongs to. */ layer?: Layer['kind']; /** Their turn: no Next, it goes on when this is true. */ done?: (s: Store, path: string) => boolean }
interface Guide { id: string; title: string; sub: string; steps: (s: Store) => Step[]; /** Did the window save something? */ saved?: (s: Store) => number }

const q = (css: string): Find => () => [...document.querySelectorAll(css)].find((e) => e.getClientRects().length > 0);
const field = (label: RegExp): Find => () => [...document.querySelectorAll('.modal .fld')].find((f) => label.test(f.firstElementChild?.textContent ?? ''));
const add = q('.side .btn[aria-expanded], .tabbar .add'), menu = q('.pop[aria-label="New"]');
const choice = (name: string): Find => () => [...document.querySelectorAll('.pop[aria-label="New"] .mi')].find((b) => b.textContent?.trim().startsWith(name));
const panel = (title: string): Find => () => [...document.querySelectorAll('.card')].find((c) => c.querySelector('h2')?.textContent === title);
const nav = (to: string): Find => q(`.nav a[href="${to}"], .tabbar a[href="${to}"]`), save = q('.modal .mf button[type=submit]');
/** The + button, then the line in its menu. */
const opens = (text: string, name: string, kind: Layer['kind']): Step[] => [
  { id: 'add', text, at: add, done: (s) => !!menu() || s.layer?.kind === kind },
  { id: 'webStart.choose', text: `Tap ${name} to continue.`, at: choice(name), done: (s) => s.layer?.kind === kind },
];
const inLayer = (layer: Layer['kind'], steps: Step[]): Step[] => steps.map((x) => ({ ...x, layer }));
const sure = (word = 'Save'): Step => ({ id: 'save', text: `Check the details. Tap ${word} to continue.`, at: save, done: () => false });

export const GUIDES: Guide[] = [
  { id: 'salaryAndExpenses', title: 'Salary and main expenses', sub: 'Add what repeats every month.', saved: (s) => s.data.txs.length, steps: (s) => (s.data.txs.some((t) => t.repeats && t.cents > 0) ? [
    { id: 'existingList', text: 'Your salary and bills show up here on the day they fall.', at: panel('Transactions') },
    { id: 'existingAdd', text: 'To add one, tap +, then Transaction, and choose Every month.', at: add },
  ] : [
    ...opens('Start with your salary. Tap + to continue.', 'Transaction', 'tx'),
    ...inLayer('tx', [
      { id: 'title', text: 'Name it, like Salary.', at: field(/title/) },
      { id: 'type', text: 'Salary is money coming in. Tap Income to continue.', at: q('.modal [aria-label="Type"] button'), done: () => q('.modal [aria-label="Type"] button')()?.getAttribute('aria-pressed') === 'true' },
      { id: 'amount', text: 'Type how much you receive each month.', at: field(/value/i) },
      { id: 'date', text: 'Pick the day you get paid. It repeats every month.', at: field(/date/i) },
      { id: 'mode', text: 'Your salary repeats every month. Tap Every month to continue.', at: q('.modal .seg[aria-label="Transaction mode"]'), done: () => q('.modal .seg[aria-label="Transaction mode"] .on')()?.textContent === 'Every month' },
      sure(),
    ]),
    { id: 'note', text: 'Use + the same way for rent and your other main bills.', at: add },
  ]) },
  { id: 'firstBudget', title: 'First budget', sub: 'Set how much you plan to spend in a month.', steps: (s) => (s.plan.budget ? [
    { id: 'existingCard', text: 'This card shows your budget for the month and what is left.', at: q('.dk') },
    { id: 'existingConfig', text: 'Here you change a budget or plan other months. Tap here to continue.', at: q('.dk button[aria-label="Edit budget"]'), done: (_, path) => path === '/budgets/monthly' },
    { id: 'existingForm', text: 'Your budgets are listed here. Tap an amount to change it, then press Enter.', at: q('.main table, .main .body .card') },
  ] : [
    { id: 'define', text: 'Now set your budget: how much you plan to spend this month. Tap here to continue.', at: q('[data-coach="set-budget"] button'), done: (_, path) => path === '/budgets/monthly' },
    { id: 'form', text: `${s.data.txs.some((t) => t.cents > 0 && monthOf(t.date) === s.month) ? 'A good budget is what comes in each month. ' : ''}Type an amount for this month, then press Enter to continue.`, at: q('.main .body input[inputmode="decimal"]'), done: (x) => !!x.plan.budget },
    { id: 'back', text: 'Your budget is saved. Tap Home to continue.', at: nav('/'), done: (_, path) => path === '/' },
  ]) },
  { id: 'allocations', title: 'Budget by category', sub: 'Split your budget into category limits.', saved: (s) => s.plan.allocations.length, steps: (s) => (s.plan.allocations.length ? [
    { id: 'existingList', text: 'Your category limits are here, with what you used of each one.', at: panel('Allocations') },
    { id: 'existingAdd', text: 'To add another category limit, tap +, then Allocation.', at: add },
  ] : [
    ...opens('You add a limit for each category with +. Tap + to continue.', 'Allocation', 'allocation'),
    ...inLayer('allocation', [
      { id: 'category', text: 'Pick the category for this limit.', at: field(/category/i) },
      { id: 'amount', text: 'Type the most you want to spend on it each month.', at: field(/amount/i) },
      { id: 'recurring', text: 'Turn this on to keep the limit every month.', at: () => q('.modal .sw')()?.parentElement },
      sure('Create Allocation'),
    ]),
    { id: 'note', text: 'Your limits appear here. Add one for each big spending area.', at: panel('Allocations') },
    { id: 'allSet', text: 'You are all set. To see a guide again, go to Settings, App guides.' },
  ]) },
  { id: 'firstTransaction', title: 'Add a transaction', sub: 'Record money in or out.', saved: (s) => s.data.txs.length, steps: () => [
    ...opens('You record money in or out with +. Tap + to continue.', 'Transaction', 'tx'),
    ...inLayer('tx', [
      { id: 'title', text: 'Give it a name.', at: field(/title/) }, { id: 'type', text: 'Is it money coming in or going out?', at: q('.modal [aria-label="Type"]') },
      { id: 'amount', text: 'Type the amount.', at: field(/value/i) }, { id: 'date', text: 'Pick the date.', at: field(/date/i) }, { id: 'category', text: 'Pick a category.', at: field(/category/i) }, sure(),
    ]),
    { id: 'note', text: 'Your transactions for the month appear here.', at: panel('Transactions') },
  ] },
  { id: 'creditCard', title: 'Credit cards and statements', sub: 'Add a card and follow its statements.', saved: (s) => s.data.cards.length, steps: () => [
    ...opens('Add your card with +. Tap + to continue.', 'Credit card', 'card'),
    ...inLayer('card', [
      { id: 'name', text: 'Name the card, for example: Main card.', at: field(/name/i) }, { id: 'lastFour', text: 'Type its last 4 digits, to tell your cards apart.', at: field(/digits/i) }, { id: 'brand', text: 'Check the card brand.', at: field(/brand/i) },
      { id: 'closingDay', text: 'Pick the day your statement closes.', at: field(/closing/i) }, { id: 'dueDay', text: 'Pick the day your statement is due.', at: field(/due/i) }, { id: 'limit', text: 'Type your credit limit. This one is optional.', at: field(/limit/i) }, sure(),
    ]),
    { id: 'webStart.cards', text: 'Your cards and their statements are here. Tap Cards to continue.', at: nav('/cards'), done: (_, path) => path === '/cards' },
    { id: 'noteNeutral', text: 'Your cards appear here, with the statements below them.', at: q('.main .body') },
  ] },
  { id: 'dashboardTour', title: 'Home tour', sub: 'See what each part of the home screen does.', steps: () => [
    { id: 'months', text: 'Go to another month with the arrows. A tap on the name comes back to this month.', at: q('.top .month') },
    { id: 'card', text: 'This card is your month. Drag the dot to see your balance on any day.', at: q('.dk') },
    { id: 'transactions', text: 'The transactions of the month are listed here.', at: panel('Transactions') },
    { id: 'add', text: '+ adds a transaction, an allocation or a card.', at: add },
    { id: 'budgets', text: 'Your budgets and their history are here.', at: nav('/budgets') },
    { id: 'wallets', text: 'Your balances in each currency are here.', at: nav('/wallets') },
  ] },
];
const SETUP = ['salaryAndExpenses', 'firstBudget', 'allocations'];
const mouse = () => matchMedia('(hover: hover) and (pointer: fine)').matches;
/** The phones say "tap". With a mouse it is a click. */
export const words = (text: string, click = mouse()) => (click ? text.replace(/\bTap\b/g, 'Click').replace(/\btap\b/g, 'click') : text);

const seen = (me: string): string[] => { try { return JSON.parse(localStorage.getItem(`guides-${me}`) ?? '[]') as string[]; } catch { return []; } };
const note = (me: string, id: string) => { try { localStorage.setItem(`guides-${me}`, JSON.stringify([...new Set([...seen(me), id])])); } catch { /* it asks again next time */ } };
const start = (id: string) => dispatchEvent(new CustomEvent('guide', { detail: id }));

/** Where the card goes: below what it points at, above it, or beside it. */
function place(r: DOMRect | null, w: number, h: number, beside = false): { left: number; top: number } {
  const W = innerWidth, H = innerHeight, mid = (v: number, max: number) => Math.min(Math.max(v, 12), Math.max(max - 12, 12));
  if (!r) return { left: (W - w) / 2, top: (H - h) / 2 };
  const left = mid(r.left + r.width / 2 - w / 2, W - w);
  if (beside && r.right + 22 + w < W) return { left: r.right + 22, top: mid(r.top, H - h) };
  if (beside && r.top - 14 - h > 0) return { left, top: r.top - 14 - h };
  if (r.bottom + 14 + h < H) return { left, top: r.bottom + 14 };
  if (r.top - 14 - h > 0) return { left, top: r.top - 14 - h };
  if (r.right + 14 + w < W) return { left: r.right + 14, top: mid(r.top, H - h) };
  if (r.left - 14 - w > 0) return { left: r.left - 14 - w, top: mid(r.top, H - h) };
  return { left, top: H - h - 12 };
}

export function Coach() {
  const s = useStore(), path = usePath(), me = s.me.id ?? '';
  /** Nothing here yet, and it may be changed: the setup offers itself. Someone with data is never interrupted. */
  const [setup, setSetup] = useState(() => s.own && s.real?.place.kind === 'personal' && !s.data.txs.length && !s.data.cards.length && !Object.keys(s.data.budgets).length);
  const [welcome, setWelcome] = useState(setup && !seen(me).length);
  const [now, setNow] = useState<{ guide: Guide; steps: Step[]; at: number; had: number } | null>(null);
  const [rect, setRect] = useState<DOMRect | null>(null);
  const card = useRef<HTMLDivElement>(null), [size, setSize] = useState({ w: 340, h: 150 });
  const state = useRef({ s, path }); state.current = { s, path };
  const begin = (id: string) => { const guide = GUIDES.find((g) => g.id === id)!; go('/'); s.close(); s.setMonth(monthOf(s.today)); setNow({ guide, steps: guide.steps(s), at: 0, had: guide.saved?.(s) ?? 0 }); };
  const end = () => { if (now) note(me, now.guide.id); setNow(null); };
  const next = setup && !now ? SETUP.find((id) => !seen(me).includes(id)) : undefined, ask = next && !s.layer ? GUIDES.find((g) => g.id === next) : undefined;

  useEffect(() => { const on = (e: Event) => { setWelcome(false); begin((e as CustomEvent<string>).detail); }; addEventListener('guide', on); return () => removeEventListener('guide', on); });
  const step = now?.steps[now.at];
  useEffect(() => {
    if (!now || !step) return;
    let old = '', last: Element | null = null, tries = 0;
    const to = (at: number) => (at >= now.steps.length ? end() : setNow({ ...now, at, had: now.had }));
    const look = () => {
      const { s, path } = state.current;
      if (step.layer && s.layer?.kind !== step.layer) {
        // The window closed: after a save the guide goes on, otherwise it goes back to the button.
        const saved = (now.guide.saved?.(s) ?? 0) > now.had, after = now.steps.findLastIndex((x) => x.layer) + 1;
        return to(saved ? after : now.steps.findIndex((x) => x.id === 'add'));
      }
      if (step.done?.(s, path)) return to(now.at + 1);
      const el = step.at?.() ?? null;
      if (step.id === 'webStart.choose' && !el && !s.layer) return to(now.at - 1);
      // What it points at is not on this screen. It waits a little, then the card stands alone.
      if (el && el !== last) { last = el; el.scrollIntoView({ block: 'nearest' }); }
      if (!el && step.at && ++tries < 8) return;
      const r = el?.getBoundingClientRect() ?? null, key = r ? [r.left, r.top, r.width, r.height].map(Math.round).join() : 'none';
      if (key !== old) { old = key; setRect(r); }
    };
    // Never at once: two steps that disagree would otherwise turn round for ever.
    const first = setTimeout(look, 0), id = setInterval(look, 80);
    return () => { clearTimeout(first); clearInterval(id); };
  }, [now]);
  useLayoutEffect(() => { const b = card.current; if (b && (b.offsetWidth !== size.w || b.offsetHeight !== size.h)) setSize({ w: b.offsetWidth, h: b.offsetHeight }); });

  if (welcome) return <div className="coach-mid"><div className="coach" role="dialog" aria-label="Welcome"><b className="t-md">Welcome to Nituva</b><p>{words('Everything you add here is saved in your own Google Drive. Let’s set up three things together. You tap, I show the way.')}</p><div className="row"><Button look="sm q" onClick={() => { setWelcome(false); setSetup(false); }}>Not now</Button><span className="sp" /><Button look="sm" onClick={() => { setWelcome(false); begin(SETUP[0]); }}>Start</Button></div></div></div>;
  if (ask) return <div className="coach-mid"><div className="coach" role="dialog" aria-label={ask.title}><b className="t-md">{ask.title}</b><p>{ask.sub}</p><div className="row"><Button look="sm q" onClick={() => { note(me, ask.id); setSetup(false); }}>Not now</Button><span className="sp" /><Button look="sm" onClick={() => begin(ask.id)}>Start</Button></div></div></div>;
  if (!now || !step) return null;
  const spot = step.at ? rect : null, turn = !!step.done, ends = now.at === now.steps.length - 1;
  return <>
    {spot && <div className="coach-spot" aria-hidden style={{ left: spot.left - 6, top: spot.top - 6, width: spot.width + 12, height: spot.height + 12 }} />}
    <div ref={card} className="coach at" role="status" style={place(spot, size.w, size.h, step.id === 'add' || step.id === 'webStart.choose')}>
      <p>{words(step.text)}</p>
      <div className="row"><button type="button" className="lk" onClick={() => { end(); setSetup(false); }}>{ends ? '' : 'Stop the guide'}</button><span className="sp" /><span className="xs mut">{now.at + 1} of {now.steps.length}</span>{!turn && <Button look="sm" onClick={() => (ends ? end() : setNow({ ...now, at: now.at + 1 }))}>{ends ? 'Done' : 'Next'}</Button>}</div>
    </div>
  </>;
}

/** Settings, App guides: every guide again. */
export function GuideList() {
  const s = useStore();
  if (!s.can) return null;
  return <Panel title="App guides">{GUIDES.map((g) => <button key={g.id} type="button" className="li" style={{ width: '100%' }} onClick={() => start(g.id)}><span className="tx"><b>{g.title}</b><span className="xs mut">{g.sub}</span></span><span className="mut"><Icon n="chevron-right" s={18} /></span></button>)}</Panel>;
}
