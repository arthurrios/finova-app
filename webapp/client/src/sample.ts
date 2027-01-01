// Made-up data around today, for the first private test. No real person, bank or amount.
import { addMonths, dayIn, iso, type Data, type Month, type Tx } from './model';

const MADE_UP: Record<string, string> = {
  'Home Maintenance': 'HomeMaintenance', Market: 'Market', Groceries: 'Groceries', Meals: 'Meals', Utilities: 'Utilities', Transportation: 'Transportation',
  Healthcare: 'Healthcare', Education: 'Education', Travel: 'Travel', Entertainment: 'Entertainment', Subscriptions: 'Subscriptions', Clothing: 'Clothing',
  Fitness: 'Fitness', Pets: 'Pets', Gifts: 'Gifts', Insurance: 'Insurance', Loans: 'Loans', Taxes: 'Taxes', Savings: 'Savings', Investments: 'Investments',
  Donations: 'Donations', Salary: 'Salary', 'Credit Card': 'CreditCard',
};
/** Name to icon, in the order of the lists. Real data brings its own, with the person's colors. */
export const CATEGORIES: Record<string, string> = { ...MADE_UP };
export const TINTS: Record<string, number> = {};
export function showCategories(list?: { name: string; icon: string; tint?: number }[]) {
  for (const o of [CATEGORIES, TINTS]) for (const k of Object.keys(o)) delete o[k];
  if (!list) Object.assign(CATEGORIES, MADE_UP);
  for (const c of list ?? []) { CATEGORIES[c.name] = c.icon; if (c.tint != null) TINTS[c.name] = c.tint; }
}
export const INCOME_CATEGORIES = ['Salary', 'Investments', 'Gifts'];
export const EUR_RATE = 1.081;

const PLAN: [string, number][] = [['Home Maintenance', 260000], ['Taxes', 120000], ['Travel', 63000], ['Investments', 53000], ['Loans', 51000], ['Savings', 42000], ['Market', 33000], ['Meals', 30000], ['Utilities', 26000], ['Transportation', 20000], ['Insurance', 15000], ['Healthcare', 15000], ['Clothing', 12000], ['Subscriptions', 9000], ['Education', 8000], ['Entertainment', 6100], ['Fitness', 5000]];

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
    add(m, 1, 'Rent', 'Home Maintenance', -210000, rep);
    add(m, 4, 'Electricity', 'Utilities', -v(7040, 900), rep);
    add(m, 6, 'Savings', 'Savings', -40000, rep);
    add(m, 7, 'Investments', 'Investments', -50000, rep);
    add(m, 8, 'Water', 'Utilities', -4800, rep);
    add(m, 15, 'Auto loan', 'Loans', -48900, { installment: [15 + k, 60] });
    add(m, 15, 'Phone and internet', 'Utilities', -8500, rep);
    add(m, 15, 'Paycheck Acme Corp', 'Salary', 340000, rep);
    add(m, 20, 'Auto insurance', 'Insurance', -14620, rep);
    add(m, 31, 'Paycheck Acme Corp', 'Salary', 340000, rep);
    add(m, 9, 'Streaming and music', 'Subscriptions', -2798, { ...gold, ...rep });
    add(m, 15, 'Gym', 'Fitness', -2499, { ...gold, ...rep });
    add(m, 12, 'Cloud storage', 'Subscriptions', -2999, { ...blue, ...rep });
    if (k >= 3 && k <= 11) add(m, 6, 'New phone', 'Entertainment', -9991, { ...gold, installment: [k - 2, 9] });
    if (k >= 5 && k <= 7) add(m, 9, 'Flights NYC to Miami', 'Travel', -22800, { ...gold, installment: [k - 4, 3] });
    if (ahead) return;
    add(m, 5, 'Green Valley Market', 'Market', -v(15630, 2400));
    add(m, 10, 'Bayside Gas', 'Transportation', -v(5420, 700));
    add(m, 18, 'Corner Coffee', 'Meals', -1840, gold);
    add(m, 19, 'Trattoria Roma', 'Meals', -v(8800, 2600), blue);
    add(m, 22, 'Green Valley Market', 'Market', -v(14200, 2200), blue);
    add(m, 23, 'Fresh Fields Grocery', 'Groceries', -v(21287, 5200), gold);
    add(m, 25, 'City Rideshare', 'Transportation', -4200, gold);
    add(m, 27, 'Pharmacy', 'Healthcare', -4500, blue);
    if (k % 3 === 0) add(m, 11, 'Plumber repair', 'Home Maintenance', -35000);
    if (k % 3 === 1) add(m, 12, 'Vet and vaccine', 'Pets', -21450);
    if (k % 2 === 0) add(m, 16, 'Winter coat', 'Clothing', -6980, blue);
    if (k === 2) add(m, 13, 'New laptop', 'Education', -148000);
    if (k === 5) { add(m, 18, 'Holiday bonus', 'Salary', 250000); add(m, 19, 'Gifts', 'Gifts', -31240); }
    if (k === 6) add(m, 18, 'Concert tickets', 'Entertainment', -13960);
  });
  const eur = { wallet: 'wise' };
  const last = addMonths(now, -1);
  add(addMonths(now, -2), 28, 'Main to Wise', 'Travel', -97290, { transfer: true, move: 'a' });
  add(addMonths(now, -2), 28, 'From Main', 'Travel', 90000, { ...eur, transfer: true, move: 'a' });
  add(last, 26, 'Main to Wise', 'Travel', -49726, { transfer: true, move: 'b' });
  add(last, 26, 'From Main', 'Travel', 46000, { ...eur, transfer: true, move: 'b' });
  add(last, 27, 'Museum tickets', 'Entertainment', -8200, eur);
  add(last, 28, 'Padaria Alvalade', 'Meals', -1800, eur);
  add(last, 28, 'Metro card', 'Transportation', -4150, eur);
  add(last, 30, 'Apartment in Lisbon', 'Travel', -31000, eur);

  const allocations = Object.fromEntries(months.map((m) => [m, Object.fromEntries(PLAN)]));
  const budgets = Object.fromEntries(months.map((m, k) => [m, k < 4 ? 780000 : k < 6 ? 800000 : 810000]));
  const data: Data = {
    txs, allocations, budgets, paid: {}, rates: { EUR: EUR_RATE },
    cards: [
      { id: 'gold', name: 'Northwind Gold', last4: '1009', brand: 'Visa', color: 'gold', closes: 4, due: 13, limit: 1200000, main: true },
      { id: 'blue', name: 'Summit Bank Preferred', last4: '4471', brand: 'Mastercard', color: 'blue', closes: 13, due: 22, limit: 800000 },
    ],
    wallets: [
      { id: 'main', name: 'Main', currency: 'USD', opening: 612041, main: true },
      { id: 'wise', name: 'Wise', currency: 'EUR', opening: 109126 },
    ],
    tags: [
      { id: 'essentials', name: 'Essentials', color: '#38BDF8', cats: ['Home Maintenance', 'Taxes', 'Loans', 'Market', 'Utilities', 'Transportation', 'Insurance', 'Healthcare'] },
      { id: 'lifestyle', name: 'Lifestyle', color: '#FB923C', cats: ['Travel', 'Meals', 'Clothing', 'Subscriptions', 'Entertainment', 'Fitness'] },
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
