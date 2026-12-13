import type { ShotAnimName } from '@/components/ShotAnim';
import { SYNC_LIVE } from '@/lib/flags';
/**
 * Feature pages (/[lang]/features/[slug]) and the header's Features menu. DRAFT (2026-12-10).
 *
 * Status, checked on the code: 'store' = in release/v1.7.0 (what the App Store has now);
 * 'v2' = only in release/v2.0.0 (not in the stores yet); 'plus' = in release/v2.0.0, part of the Nituva Plus subscription.
 * Every number on a page comes from the Demo build's seeded fake data ("Banco Horizonte", the R$ 9.599 phone),
 * never from a real account or a bank PDF.
 */
export type Status = 'store' | 'v2' | 'plus' | 'family';
export type L = 'pt' | 'en';

export type FeatureMeta = {
  slug: string;
  icon: 'card' | 'pie' | 'repeat' | 'chart' | 'globe' | 'file' | 'tag' | 'shield' | 'cloud' | 'users';
  status: Status;
  ready: boolean; // the page is built
  title: Record<L, string>;
  blurb: Record<L, string>;
  href?: string; // a page that already exists elsewhere
  hidden?: boolean; // built but not linked anywhere; live hosting redirects it to home (firebase.json)
};

/** Every feature, hidden ones too. Only the feature page itself reads this; menus and lists use FEATURES. */
export const ALL_FEATURES: FeatureMeta[] = [
  { slug: 'budgets', icon: 'pie', status: 'store', ready: true,
    title: { pt: 'Orçamento e alocações', en: 'Budgets and allocations' },
    blurb: { pt: 'Divida o mês em partes e veja o resto se ajustar', en: 'Split the month into parts and watch the rest adjust' } },
  { slug: 'cards-installments', icon: 'card', status: 'store', ready: true,
    title: { pt: 'Cartões, faturas e parcelas', en: 'Cards, statements and installments' },
    blurb: { pt: 'Cada parcela no mês certo, a fatura antes de fechar', en: 'Every installment in the right month, the statement before it closes' } },
  { slug: 'recurring-bills', icon: 'repeat', status: 'store', ready: true,
    title: { pt: 'Contas que se repetem e lembretes', en: 'Repeating bills and reminders' },
    blurb: { pt: 'Lance uma vez, receba o aviso antes de vencer', en: 'Add it once, get a reminder before it is due' } },
  { slug: 'month-ahead', icon: 'chart', status: 'store', ready: true,
    title: { pt: 'O mês que vem, hoje', en: 'Next month, today' },
    blurb: { pt: 'Quanto sobra no último dia, e o histórico de cada mês', en: 'What is left on the last day, and the history of every month' } },
  { slug: 'wallets', icon: 'globe', status: 'v2', ready: true,
    title: { pt: 'Carteiras em outra moeda', en: 'Wallets in other currencies' },
    blurb: { pt: 'Salário em dólar, saldo em reais, cotação real', en: 'A salary in dollars, the balance at home, the real rate' } },
  { slug: 'pdf-import', icon: 'file', status: 'v2', ready: true,
    title: { pt: 'Fatura e extrato em PDF', en: 'PDF statements' },
    blurb: { pt: 'O telefone lê a fatura ou o extrato e confere o total', en: 'The phone reads card and bank statements and checks the total' } },
  { slug: 'categories', icon: 'tag', status: 'v2', ready: true,
    title: { pt: 'Categorias suas', en: 'Your own categories' },
    blurb: { pt: 'Crie as categorias e escolha os ícones', en: 'Create categories and pick their icons' } },
  { slug: 'your-data', icon: 'shield', status: 'store', ready: true, href: 'your-data',
    title: { pt: 'Privacidade', en: 'Privacy' },
    blurb: { pt: 'Seus dados financeiros ficam no telefone', en: 'Your financial data stays on your phone' } },
  { slug: 'sync', icon: 'cloud', status: 'plus', ready: true,
    title: { pt: 'Sincronização', en: 'Sync' },
    blurb: { pt: 'Na sua própria nuvem, iPhone e Android', en: 'In your own cloud, iPhone and Android' } },
  // HIDDEN PREVIEW (Arthur, 2026-12-12): family groups are not in the app yet. Not linked; nituva.com redirects it home.
  { slug: 'groups', icon: 'users', status: 'family', ready: true, hidden: true,
    title: { pt: 'Grupos da família', en: 'Family groups' },
    blurb: { pt: 'Um orçamento da casa, cada um no seu celular', en: 'One budget for the home, each on their own phone' } },
];

/** The features shown in menus, lists and the sitemap. */
export const FEATURES: FeatureMeta[] = ALL_FEATURES.filter((f) => !f.hidden);

export const STATUS_LABEL: Record<Status, Record<L, string>> = {
  store: { pt: '', en: '' },
  v2: { pt: 'Na versão 2.0', en: 'In version 2.0' },
  family: { pt: 'Plano Família, na versão 2.0', en: 'Family plan, in version 2.0' },
  plus: { pt: (SYNC_LIVE ? 'Nituva Plus, na versão 2.0' : 'Em breve no Nituva Plus'), en: (SYNC_LIVE ? 'Nituva Plus, in version 2.0' : 'Coming soon with Nituva Plus') },
};

import type { VisualName } from '@/components/FeatureVisuals';
import { MORE_PAGES } from './featurePages';

/** A step shows an app screenshot ('shot'), the 12-month card ('installments'), or a drawn visual ('drawn'). */
export type Step = { title: string; body: string; visual: 'shot' | 'installments' | 'drawn'; shot?: string; alt?: string; callouts?: string[]; crop?: boolean; drawn?: VisualName; anim?: ShotAnimName };
export type FeaturePage = {
  kicker: string;
  title: string;
  problem: string;
  heroAnim?: ShotAnimName; // a play-once motion on the hero screenshot
  metaDescription?: string; // search and share text when title + problem is too long to fit
  heroShot?: string; // a screenshot in the hero; or heroVisual (drawn); or neither (text only)
  heroAlt?: string;
  heroVisual?: VisualName;
  story: { title: string; body: string[] };
  stepsTitle: string;
  steps: Step[];
  extras: { title: string; items: string[] };
  /** PDF import: the banks supported today (Arthur, 2026-12-11: Nubank, BB, Caixa, C6; the app also knows
   *  Itaú, Bradesco, Santander, Inter and BTG by name, but they are not supported yet). */
  banks?: { title: string; body: string; names: string[]; note: string; invite: string; cta: string };
  closing: string; // the screen on the download section's phone: never one this page already shows
};

export const PAGES: Record<string, Record<L, FeaturePage>> = {
  ...MORE_PAGES,
  'cards-installments': {
    pt: {
      kicker: 'Cartões, faturas e parcelas',
      title: 'Uma compra, doze meses no lugar certo',
      metaDescription: 'Uma compra, doze meses no lugar certo. Lance a compra parcelada uma vez e veja cada parcela na fatura certa, mês a mês.',
      problem: 'Parcela é fácil de fazer e difícil de acompanhar. Em três meses, você já não lembra quanto ainda falta, nem quanto da fatura é compra antiga.',
      heroShot: 'statement',
      heroAlt: 'Fatura de dezembro do cartão Banco Horizonte Black no Nituva: total de R$ 1.799,49, vencimento em 13/12, com o celular novo na parcela 4 de 12',
      story: {
        title: 'Um caso real',
        body: [
          'Em setembro, você compra um celular de R$ 9.599,00 em 12 vezes. Em dezembro, a fatura chega com R$ 1.799,49.',
          'Quanto disso é o celular? E as passagens em 6 vezes, e o fone em 5? Quando o celular termina? Sem anotar, a resposta fica espalhada em quatro faturas.',
        ],
      },
      stepsTitle: 'Como o Nituva resolve',
      steps: [
        { visual: 'shot', shot: 'installments', callouts: ['Parcela 4 de 12', 'Última em 13/08/2027'], title: 'Lance a compra uma vez', body: 'Escolha o cartão e o número de parcelas. O Nituva cria as 12 parcelas, mostra o valor total e a data da última.', alt: 'Detalhes do celular novo: R$ 799,91, parcela 4 de 12, valor total R$ 9.599,00, última parcela em 13/08/2027' },
        { visual: 'installments', title: 'Cada parcela cai no mês certo', body: 'Cada parcela entra na fatura do mês dela, de setembro a agosto. Você vê o que já passou e o que ainda vem.' },
        { visual: 'drawn', drawn: 'early', title: 'Sobrou dinheiro? Antecipe parcelas', body: 'Escolha as parcelas que quer pagar agora. Cada parcela antecipada deixa de contar no mês dela, e você vê o valor total antes de confirmar.' },
      ],
      extras: {
        title: 'Também aqui',
        items: [
          'A fatura antes de fechar, com fechamento, vencimento e total',
          'Vários cartões, cada um com seu fechamento e vencimento',
          'O saldo do fim do mês já conta com a fatura',
          'Importe faturas e extratos em PDF (na versão 2.0)',
        ],
      },
      closing: 'dashboard',
    },
    en: {
      kicker: 'Cards, statements and installments',
      title: 'One purchase, twelve months in the right place',
      metaDescription: 'One purchase, twelve months in the right place. Add an installment purchase once and see each installment on the right statement.',
      problem: 'Installments are easy to start and hard to follow. Three months later, you no longer know how much is left, or how much of the statement is an old purchase.',
      heroShot: 'statement',
      heroAlt: 'The December statement of the Northwind Gold card in Nituva: $1,184.41 due on 12/13, with the new phone on installment 4 of 12',
      story: {
        title: 'A real case',
        body: [
          'In September, you buy a $1,199 phone in 12 installments. In December, the card statement arrives: $1,184.41.',
          'How much of it is the phone? And the flights in 3 installments, and the headphones in 5? When does the phone end? Unless you write it down, the answer is spread over four statements.',
        ],
      },
      stepsTitle: 'How Nituva solves it',
      steps: [
        { visual: 'shot', shot: 'installments', callouts: ['Installment 4 of 12', '$1,199 in total'], title: 'Add the purchase once', body: 'Pick the card and the number of installments. Nituva creates all 12, and shows the total and the date of the last one.', alt: 'The new phone in detail: $99.91, installment 4 of 12, the total amount and the last installment date' },
        { visual: 'installments', title: 'Every installment lands in the right month', body: 'Each installment goes on its own month’s statement, from September to August. You see what is paid and what is still coming.' },
        { visual: 'drawn', drawn: 'early', title: 'Money left over? Pay installments early', body: 'Pick the installments you want to pay now. Each one you pay early stops counting in its own month, and you see the total before you confirm.' },
      ],
      extras: {
        title: 'Also here',
        items: [
          'The statement before it closes, with closing date, due date and total',
          'Several cards, each with its own closing and due day',
          'The end-of-month balance already counts the statement',
          'Import card and bank statements from a PDF (in version 2.0)',
        ],
      },
      closing: 'dashboard',
    },
  },
};
