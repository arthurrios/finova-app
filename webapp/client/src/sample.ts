// Made-up data around today, for the first private test. No real person, bank or amount.
import { tr } from './i18n';
import { byItself } from './categories';
import { addMonths, dayIn, iso, type Category, type Data, type Month, type Tx } from './model';

const MADE_UP: Record<string, string> = {
  [tr('Home Maintenance')]: 'HomeMaintenance', [tr('Market')]: 'Market', [tr('Groceries')]: 'Groceries', [tr('Meals')]: 'Meals', [tr('Utilities')]: 'Utilities', [tr('Transportation')]: 'Transportation',
  [tr('Healthcare')]: 'Healthcare', [tr('Education')]: 'Education', [tr('Travel')]: 'Travel', [tr('Entertainment')]: 'Entertainment', [tr('Subscriptions')]: 'Subscriptions', [tr('Clothing')]: 'Clothing',
  [tr('Fitness')]: 'Fitness', [tr('Pets')]: 'Pets', [tr('Gifts')]: 'Gifts', [tr('Insurance')]: 'Insurance', [tr('Loans')]: 'Loans', [tr('Taxes')]: 'Taxes', [tr('Savings')]: 'Savings', [tr('Investments')]: 'Investments',
  [tr('Donations')]: 'Donations', [tr('Salary')]: 'Salary', [tr('Credit Card')]: 'CreditCard',
};
/** Made-up data: the same, as a list that can be changed. */
export const MADE_UP_LIST: Category[] = Object.entries(MADE_UP).map(([name, icon], order) => ({ name, icon, order, key: icon[0].toLowerCase() + icon.slice(1), ...(icon === 'Pets' ? {} : { base: name, plain: icon }) }));
/** Name to icon, in the order of the lists. Real data brings its own, with the person's colors. */
export const CATEGORIES: Record<string, string> = { ...MADE_UP };
export const TINTS: Record<string, number> = {};
let list = MADE_UP_LIST;
export function showCategories(now: Category[] = MADE_UP_LIST) {
  if (now === list) return;
  list = now;
  for (const o of [CATEGORIES, TINTS]) for (const k of Object.keys(o)) delete o[k];
  for (const c of now) { CATEGORIES[c.name] = c.icon; if (c.tint != null) TINTS[c.name] = c.tint; }
}
/** The name that one of the app's own categories has now. */
export const nameOf = (key: string) => list.find((c) => c.key === key)?.name ?? '';
const INCOME = ['salary', 'investments', 'gifts'];
/** What a list offers: nothing hidden, and nothing that Nituva writes itself. Salary is for income, and then comes first. `now`: always offered. */
export function pickable(income = false, now = ''): string[] {
  const shown = list.filter((c) => c.name === now || (!c.hidden && !byItself(c) && (income || c.key !== 'salary') && c.order < 9999));
  return (income ? [...INCOME.flatMap((k) => shown.filter((c) => c.key === k)), ...shown.filter((c) => !INCOME.includes(c.key ?? ''))] : shown).map((c) => c.name);
}
export const EUR_RATE = 1.081;

const PLAN: [string, number][] = [[tr('Home Maintenance'), 260000], [tr('Taxes'), 120000], [tr('Travel'), 63000], [tr('Investments'), 53000], [tr('Loans'), 51000], [tr('Savings'), 42000], [tr('Market'), 33000], [tr('Meals'), 30000], [tr('Utilities'), 26000], [tr('Transportation'), 20000], [tr('Insurance'), 15000], [tr('Healthcare'), 15000], [tr('Clothing'), 12000], [tr('Subscriptions'), 9000], [tr('Education'), 8000], [tr('Entertainment'), 6100], [tr('Fitness'), 5000]];

export const todayIso = (now = new Date()) => iso(now.getFullYear(), now.getMonth() + 1, now.getDate());

export function sample(today: string): Data {
  const now: Month = today.slice(0, 7);
  const months = Array.from({ length: 13 }, (_, k) => addMonths(now, k - 6));
  const txs: Tx[] = [];
  let n = 0;
  const add = (m: Month, day: number, title: string, cat: string, cents: number, more: Partial<Tx> = {}) =>
    txs.push({ id: `s${++n}`, date: dayIn(m, day), title, cat, cents, wallet: 'main', ...(more.repeats || more.installment ? { series: `${title}|${day}` } : {}), ...more });
  const gold = { card: 'gold' };
  const blue = { card: 'blue' };
  months.forEach((m, k) => {
    // Small changes from month to month, always the same ones, so a reload shows the same numbers.
    const v = (base: number, spread: number) => base + Math.round(Math.sin((k + 1) * 2.4 + base) * spread);
    const ahead = k > 6;
    const rep = { repeats: true };
    add(m, 1, tr('Rent'), tr('Home Maintenance'), -210000, rep);
    add(m, 4, tr('Electricity'), tr('Utilities'), -v(7040, 900), rep);
    add(m, 6, tr('Savings'), tr('Savings'), -40000, rep);
    add(m, 7, tr('Investments'), tr('Investments'), -50000, rep);
    add(m, 8, tr('Water'), tr('Utilities'), -4800, rep);
    add(m, 15, tr('Auto loan'), tr('Loans'), -48900, { installment: [15 + k, 60] });
    add(m, 15, tr('Phone and internet'), tr('Utilities'), -8500, rep);
    add(m, 15, tr('Paycheck Acme Corp'), tr('Salary'), 340000, rep);
    add(m, 20, tr('Auto insurance'), tr('Insurance'), -14620, rep);
    add(m, 31, tr('Paycheck Acme Corp'), tr('Salary'), 340000, rep);
    add(m, 9, tr('Streaming and music'), tr('Subscriptions'), -2798, { ...gold, ...rep });
    add(m, 15, tr('Gym'), tr('Fitness'), -2499, { ...gold, ...rep });
    add(m, 12, tr('Cloud storage'), tr('Subscriptions'), -2999, { ...blue, ...rep });
    if (k >= 3 && k <= 11) add(m, 6, tr('New phone'), tr('Entertainment'), -9991, { ...gold, installment: [k - 2, 9] });
    if (k >= 5 && k <= 7) add(m, 9, tr('Flights NYC to Miami'), tr('Travel'), -22800, { ...gold, installment: [k - 4, 3] });
    if (ahead) return;
    add(m, 5, tr('Green Valley Market'), tr('Market'), -v(15630, 2400));
    add(m, 10, tr('Bayside Gas'), tr('Transportation'), -v(5420, 700));
    add(m, 18, tr('Corner Coffee'), tr('Meals'), -1840, gold);
    add(m, 19, tr('Trattoria Roma'), tr('Meals'), -v(8800, 2600), blue);
    add(m, 22, tr('Green Valley Market'), tr('Market'), -v(14200, 2200), blue);
    add(m, 23, tr('Fresh Fields Grocery'), tr('Groceries'), -v(21287, 5200), gold);
    add(m, 25, tr('City Rideshare'), tr('Transportation'), -4200, gold);
    add(m, 27, tr('Pharmacy'), tr('Healthcare'), -4500, blue);
    if (k % 3 === 0) add(m, 11, tr('Plumber repair'), tr('Home Maintenance'), -35000);
    if (k % 3 === 1) add(m, 12, tr('Vet and vaccine'), tr('Pets'), -21450);
    if (k % 2 === 0) add(m, 16, tr('Winter coat'), tr('Clothing'), -6980, blue);
    if (k === 2) add(m, 13, tr('New laptop'), tr('Education'), -148000);
    if (k === 5) { add(m, 18, tr('Holiday bonus'), tr('Salary'), 250000); add(m, 19, tr('Gifts'), tr('Gifts'), -31240); }
    if (k === 6) add(m, 18, tr('Concert tickets'), tr('Entertainment'), -13960);
  });
  const eur = { wallet: 'wise' };
  const last = addMonths(now, -1);
  add(addMonths(now, -2), 28, tr('Main to Wise'), tr('Travel'), -97290, { transfer: true, move: 'a' });
  add(addMonths(now, -2), 28, tr('From Main'), tr('Travel'), 90000, { ...eur, transfer: true, move: 'a' });
  add(last, 26, tr('Main to Wise'), tr('Travel'), -49726, { transfer: true, move: 'b' });
  add(last, 26, tr('From Main'), tr('Travel'), 46000, { ...eur, transfer: true, move: 'b' });
  add(last, 27, tr('Museum tickets'), tr('Entertainment'), -8200, eur);
  add(last, 28, tr('Padaria Alvalade'), tr('Meals'), -1800, eur);
  add(last, 28, tr('Metro card'), tr('Transportation'), -4150, eur);
  add(last, 30, tr('Apartment in Lisbon'), tr('Travel'), -31000, eur);

  const allocations = Object.fromEntries(months.map((m) => [m, Object.fromEntries(PLAN)]));
  const budgets = Object.fromEntries(months.map((m, k) => [m, k < 4 ? 780000 : k < 6 ? 800000 : 810000]));
  const data: Data = {
    txs, allocations, budgets, paid: {}, rates: { EUR: EUR_RATE },
    cards: [
      { id: 'gold', name: tr('Northwind Gold'), last4: '1009', brand: 'Visa', color: 'gold', closes: 4, due: 13, limit: 1200000, main: true },
      { id: 'blue', name: tr('Summit Bank Preferred'), last4: '4471', brand: 'Mastercard', color: 'blue', closes: 13, due: 22, limit: 800000 },
    ],
    wallets: [
      { id: 'main', name: tr('Main'), currency: 'USD', opening: 612041, main: true },
      { id: 'wise', name: tr('Wise'), currency: 'EUR', opening: 109126 },
    ],
    tags: [
      { id: 'essentials', name: tr('Essentials'), color: '#38BDF8', cats: [tr('Home Maintenance'), tr('Taxes'), tr('Loans'), tr('Market'), tr('Utilities'), tr('Transportation'), tr('Insurance'), tr('Healthcare')] },
      { id: 'lifestyle', name: tr('Lifestyle'), color: '#FB923C', cats: [tr('Travel'), tr('Meals'), tr('Clothing'), tr('Subscriptions'), tr('Entertainment'), tr('Fitness')] },
    ],
  };
  // Every statement already due was paid on its day.
  for (const m of months) {
    for (const c of data.cards) {
      const due = dayIn(m, c.due);
      if (due < today) data.paid[`${c.id}_${due}`] = due;
    }
  }
  return data;
}
