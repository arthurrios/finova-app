// Guides that point at the real buttons while the person uses them. The list and the texts belong to the phone apps
// (coachMarks.<guide>.<step>); the ones in `webStart` are only here. A guide never saves anything by itself.
import { useEffect, useLayoutEffect, useRef, useState } from 'react';
import { canHaveCards } from './accounts';
import { seesAll } from './family';
import { monthOf } from './model';
import { go, usePath } from './router';
import { useStore, type Layer, type Store } from './store';
import { Button, Icon, Panel } from './ui';

type Find = () => Element | null | undefined;
interface Step { id: string; text: string; /** What it points at. Missing: a card in the middle. */ at?: Find; /** The window it belongs to. */ layer?: Layer['kind']; /** The page it is on. Somebody who went elsewhere is taken back. */ page?: string; /** Left out when the thing is not on the screen. */ maybe?: boolean; /** Their turn: no Next, it goes on when this is true. */ done?: (s: Store, path: string) => boolean }
interface Guide { id: string; title: string; sub: string; /** What the screens add up while it runs. Missing: only the main wallet, where every button does what the guide says. */ view?: 'all'; /** Missing: for everyone. */ show?: (s: Store) => boolean; steps: (s: Store) => Step[]; /** Did the window save something? */ saved?: (s: Store) => number }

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
/** The steps of one page. */
const onPage = (page: string, steps: Step[]): Step[] => steps.map((x) => (x.done ? x : { ...x, page }));
const text = (css: string, t: string): Find => () => [...document.querySelectorAll(css)].find((e) => e.getClientRects().length > 0 && e.textContent?.trim().startsWith(t));
const part = (k: number): Find => () => [...document.querySelectorAll('.main .dk')][k], wallets = q('[data-view]'), space = q('[data-coach="place"]');
const to = (id: string, text: string, page: string): Step => ({ id, text, at: nav(page), done: (_, path) => path === page });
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
    { id: 'allSet', text: 'You are all set. Wallets and your data have guides too. Go to Settings, App guides.' },
  ]) },
  { id: 'firstTransaction', title: 'Add a transaction', sub: 'Record money in or out.', saved: (s) => s.data.txs.length, steps: (s) => [
    ...opens('You record money in or out with +. Tap + to continue.', 'Transaction', 'tx'),
    ...inLayer('tx', [
      { id: 'title', text: 'Give it a name.', at: field(/title/) }, { id: 'type', text: 'Is it money coming in or going out?', at: q('.modal [aria-label="Type"]') },
      ...(s.data.wallets.length > 1 ? [{ id: 'wallet', text: 'Is this the right wallet? Change it here if not.', at: field(/^wallet/i) }] : []),
      { id: 'amount', text: 'Type the amount.', at: field(/value/i) }, { id: 'date', text: 'Pick the date.', at: field(/date/i) }, { id: 'category', text: 'Pick a category.', at: field(/category/i) }, sure(),
    ]),
    { id: 'note', text: 'Your transactions for the month appear here.', at: panel('Transactions') },
  ] },
  { id: 'creditCard', title: 'Credit cards and statements', sub: 'Add a card and follow its statements.', saved: (s) => s.data.cards.length, steps: (s) => [
    ...opens('Add your card with +. Tap + to continue.', 'Credit card', 'card'),
    ...inLayer('card', [
      { id: 'name', text: 'Name the card, for example: Main card.', at: field(/name/i) }, { id: 'lastFour', text: 'Type its last 4 digits, to tell your cards apart.', at: field(/digits/i) }, ...(canHaveCards(s.data).length > 1 ? [{ id: 'account', text: 'Choose the wallet this card belongs to. Its purchases count there.', at: field(/^wallet/i), done: () => !!field(/^wallet/i)()?.querySelector('select')?.value }] : []), { id: 'brand', text: 'Check the card brand.', at: field(/brand/i) },
      { id: 'closingDay', text: 'Pick the day your statement closes.', at: field(/closing/i) }, { id: 'dueDay', text: 'Pick the day your statement is due.', at: field(/due/i) }, { id: 'limit', text: 'Type your credit limit. This one is optional.', at: field(/limit/i) }, sure(),
    ]),
    { id: 'webStart.cards', text: 'Your cards and their statements are here. Tap Cards to continue.', at: nav('/cards'), done: (_, path) => path === '/cards' },
    { id: 'noteNeutral', text: 'Your cards appear here, with the statements below them.', at: q('.main .body') },
  ] },
  { id: 'dashboardTour', title: 'Home tour', sub: 'See what each part of the home screen does.', steps: (s) => onPage('/', [
    { id: 'months', text: 'Go to another month with the arrows. A tap on the name comes back to this month.', at: q('.top .month') },
    { id: 'card', text: 'This card is your month. Drag the dot to see your balance on any day.', at: q('.dk') },
    { id: 'hide', text: 'Tap the eye to hide your amounts when someone is near.', at: q('.top button[aria-label="Hide values"], .top button[aria-label="Show values"]') },
    { id: 'transactions', text: 'The transactions of the month are listed here.', at: panel('Transactions') },
    { id: 'search', text: 'Find a transaction in any month, or filter the list.', at: () => q('.searchbox')() ?? panel('Transactions')()?.querySelector('.ch a') },
    { id: 'add', text: '+ adds a transaction, an allocation or a card.', at: add },
    ...(s.data.wallets.length > 1 ? [{ id: 'switcher', text: 'Switch wallets here, or see all of them together.', at: wallets }] : []),
    ...(s.real && s.places.length > 1 ? [{ id: 'space', text: 'This is the space you are in: Personal or a family group. Tap it to switch.', at: space, maybe: true }] : []),
    { id: 'budgets', text: 'Your budgets and their history are here.', at: nav('/budgets') },
    { id: 'wallets', text: 'Your wallets and their total are here.', at: nav('/wallets') },
  ]) },
  { id: 'budgetHistory', title: 'Budget history', sub: 'Compare your months with your plan.', steps: (s) => [
    { ...to('open', 'Here you compare your months with your plan. Tap here to continue.', '/budgets'), done: (_, path) => path.startsWith('/budgets') },
    { id: 'webHistory.tab', text: 'Tap History to continue.', at: q('.tabs a[href="/budgets/history"]'), done: (_, path) => path === '/budgets/history' },
    ...onPage('/budgets/history', [
      { id: 'chart', text: Object.values(s.data.budgets).some((c) => c > 0) ? 'Each bar is a month against its plan. Tap a bar to open that month.' : 'Each month with a budget gets a bar here, next to its plan.', at: q('section[aria-label="Spent and planned for each month"]') },
      { id: 'range', text: 'Switch between 6 and 12 months.', at: q('.seg[aria-label="How many months"]') },
      { id: 'webHistory.done', text: 'This is how often you stayed on plan. Only finished months count.', at: q('.main .cols.c3'), maybe: true },
      { id: 'note', text: 'That is your history. You can replay this guide in Settings.' },
    ]),
  ] },
  { id: 'wallets', title: 'Wallets', sub: 'Keep each bank or currency apart and see the total.', steps: (s) => [
    to('open', 'Wallets show all your balances in one place. Tap here to continue.', '/wallets'),
    ...onPage('/wallets', [
      { id: 'list', text: 'Each wallet has its own balance. Later, tap one to see its transactions.', at: panel('Your wallets') },
      ...(s.manages && s.real?.place.kind !== 'group' ? [{ id: 'rename', text: 'Is your main wallet at a bank? Later, open it and tap Rename to give it that bank’s name.', at: () => panel('Your wallets')()?.querySelector('.li') }] : []),
      ...(s.data.wallets.length > 1 ? [{ id: 'total', text: 'This is everything added up in your main currency.', at: part(0) }] : []),
      { id: 'income', text: 'This is what came in this month, from every wallet.', at: () => [...document.querySelectorAll('.card')].find((c) => c.querySelector('h2')?.textContent?.startsWith('Income in')), maybe: true },
      { id: 'transfer', text: 'Transfer moves money between your wallets.', at: text('.top .btn', 'Transfer'), maybe: true },
      ...(s.manages ? [{ id: 'new', text: 'Do you use another bank or currency? Create a wallet for it here.', at: text('.top .btn', 'New wallet') }] : []),
    ]),
  ] },
  { id: 'allWallets', title: 'All wallets together', sub: 'See every wallet added up and choose what counts.', view: 'all', steps: (s) => (s.data.wallets.length > 1 ? onPage('/', [
    { id: 'switcher', text: 'This button switches wallets. All wallets is at the top of its list, with each wallet below.', at: wallets },
    { id: 'card', text: 'This is All wallets: every wallet that counts, added up in your main currency.', at: part(0) },
    { id: 'transactions', text: 'The transactions of these wallets are together here. Each one shows its wallet.', at: panel('Transactions') },
    { id: 'budget', text: 'The gear sets one total for all these wallets. If you want, split it between them with the sliders.', at: q('.dk button[aria-label="Edit budget"]') },
    // On the phones + asks for the wallet first.
    { id: 'add', text: 'In this view, + opens the form with the wallet you used last. You can change it there.', at: add },
    { id: 'count', text: 'You choose which wallets count. Later, tap here and open Wallets in this view.', at: wallets },
    { id: 'views', text: 'You can also make your own views with just some wallets. Later, tap here and choose New view.', at: wallets },
  ]) : [
    to('open', 'All wallets appears once you have a second wallet. Tap here to continue.', '/wallets'),
    ...onPage('/wallets', [s.manages ? { id: 'new', text: 'Create a wallet here for each bank or currency. Then look for the wallet button at the top of Home.', at: text('.top .btn', 'New wallet') } : { id: 'webWallets.owner', text: 'Here the owner of the group creates the wallets.', at: panel('Your wallets') }]),
  ]) },
  // A group starts on a phone. Here a person opens it, sees its people and invites them.
  { id: 'familyGroup', title: 'Family group', sub: 'Share a budget and choose what each person sees.', show: (s) => s.real?.place.kind === 'group' || !!s.real && (!!s.join || s.places.some((p) => p.kind === 'group')), steps: (s) => {
    const me = s.real?.people.find((p) => p.id === s.me.id), group = s.real?.place.kind === 'group', many: Step[] = s.places.length < 2 ? [] : [{ id: 'spaces', text: 'Personal and each group keep separate data. This button switches everything you see here.', at: space, maybe: true, page: '/' }];
    if (group) return [...many, ...(s.real!.people.length ? [
      { id: 'webGroup.people', text: 'The people of this group are here. Tap here to continue.', at: q('a.linkrow[href="/people"]'), done: (_: Store, path: string) => path === '/people' },
      ...onPage('/people', [
        { id: 'people', text: !me || seesAll(me) ? 'Choose a person to see what is open to them, their limits and their alerts. The owner can change these.' : 'Choose yourself to see what is open to you and your limits. The owner of the group chose them.', at: q('.faces') },
        { id: 'webGroup.invite', text: 'Invite someone who uses the website or Android here.', at: text('.top .btn', 'Invite'), maybe: true },
      ]),
    ] : [])];
    return [...many, { ...to('webGroup.settings', 'A group is a shared space, apart from Personal. Tap here to continue.', '/settings') }, ...onPage('/settings', [{ id: 'webGroup.panel', text: s.places.some((p) => p.kind === 'group') ? 'To invite someone or see the people, open your group first.' : 'A group starts on a phone. If someone invited you, paste the link here to join.', at: panel('Family group'), maybe: true }])];
  } },
  { id: 'yourData', title: 'Sync, backups and import', sub: 'Keep your data safe and bring in bank statements.', show: (s) => !!s.real, steps: (s) => [
    to('webData.settings', 'Your data options are in Settings. Tap here to continue.', '/settings'),
    ...onPage('/settings', [
      { id: 'sync', text: 'Your data is kept in your own Google Drive. A phone that syncs with this same Google account gets what you change here.', at: () => panel('Your data in Google Drive')() ?? panel('Your data from Google Drive')() },
      { id: 'webData.read', text: 'To bring in newer changes from a phone, read your data again.', at: text('.main .btn', 'Read again') },
      ...(s.own ? [{ id: 'webData.back', text: 'This takes back what was changed on the web. What the phones saved stays.', at: () => text('.main .btn', 'Take back')()?.closest('.bn'), maybe: true }] : []),
      { id: 'backups', text: 'Backups and bank statement import are in the phone app: My Account, then Settings.' },
    ]),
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
  /** A guide that waits for its view and month to be on the screen: what it says depends on them. */
  const [coming, setComing] = useState<Guide | null>(null);
  const begin = (id: string) => { const guide = GUIDES.find((g) => g.id === id)!; go('/'); s.close(); s.setMonth(monthOf(s.today)); s.hold(guide.view ?? 'main'); setNow(null); setComing(guide); };
  useEffect(() => { if (!coming || s.held !== (coming.view ?? 'main') || s.month !== monthOf(s.today)) return; setComing(null); setNow({ guide: coming, steps: coming.steps(s), at: 0, had: coming.saved?.(s) ?? 0 }); });
  const end = () => { if (now) note(me, now.guide.id); setNow(null); s.hold(null); };
  const next = setup && !now && !coming ? SETUP.find((id) => !seen(me).includes(id)) : undefined, ask = next && !s.layer ? GUIDES.find((g) => g.id === next) : undefined;

  useEffect(() => { const on = (e: Event) => { setWelcome(false); begin((e as CustomEvent<string>).detail); }; addEventListener('guide', on); return () => removeEventListener('guide', on); });
  const step = now?.steps[now.at];
  useEffect(() => {
    if (!now || !step) return;
    let old = '', last: Element | null = null, tries = 0;
    const to = (at: number) => (at >= now.steps.length ? end() : setNow({ ...now, at, had: now.had }));
    if (step.page && state.current.path !== step.page) go(step.page);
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
      if (!el && step.maybe) return to(now.at + 1);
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
      <div className="row"><button type="button" className="lk" onClick={() => { end(); setSetup(false); }}>{ends ? '' : 'Stop the guide'}</button><span className="sp" /><span className="xs mut">{now.at + 1} of {now.steps.length}</span>{!turn && <Button look="sm" onClick={() => { if (ends) return end(); if (s.layer && !now.steps[now.at + 1].layer) s.close(); setNow({ ...now, at: now.at + 1 }); }}>{ends ? 'Done' : 'Next'}</Button>}</div>
    </div>
  </>;
}

/** Settings, App guides: every guide again. */
export function GuideList() {
  const s = useStore();
  if (!s.can) return null;
  return <Panel title="App guides">{GUIDES.filter((g) => (!s.mine || g.id === 'familyGroup') && (!g.show || g.show(s))).map((g) => <button key={g.id} type="button" className="li" style={{ width: '100%' }} onClick={() => start(g.id)}><span className="tx"><b>{g.title}</b><span className="xs mut">{g.sub}</span></span><span className="mut"><Icon n="chevron-right" s={18} /></span></button>)}</Panel>;
}
