export type Lang = 'pt' | 'en';
export const LANGS: Lang[] = ['pt', 'en'];

export const SITE_URL = 'https://nituva.com';
export const APP_STORE_URL = 'https://apps.apple.com/app/id6748543666';

/** Keep false until the 2.0 release. While false every page says noindex and robots.txt blocks all. */
export const SITE_PUBLIC = false;

export type Month = {
  short: string;
  label: string;
  balance: number;
  used: number;
  limit: number;
  projected?: boolean;
};

export type Step = { key: string; month: string; title: string; body: string; screen: string; alt: string };

const pt = {
  lang: 'pt' as Lang,
  htmlLang: 'pt-BR',
  locale: 'pt-BR',
  currency: 'BRL',
  meta: {
    title: 'Nituva · Seu dinheiro, mês a mês',
    description:
      'Lance gastos, parcelas e faturas do cartão e veja quanto sobra no fim de cada mês. Seus lançamentos ficam no seu aparelho.',
  },
  nav: { how: 'Como funciona', new: 'Novo no 2.0', privacy: 'Privacidade', download: 'Baixar', other: 'English', otherHref: '/en' },
  hero: {
    eyebrow: 'Para iPhone, iPad e iPhone Duo',
    title: 'Seu dinheiro, mês a mês',
    body: 'Lance gastos, parcelas e faturas do cartão. O Nituva mostra quanto vai sobrar no último dia de cada mês, antes do mês chegar.',
    primary: 'Baixar na App Store',
    secondary: 'Ver como funciona',
    cardBalance: 'Saldo no dia',
    used: 'Usado',
    limit: 'Limite',
    projected: 'Previsto',
    hide: 'Esconder valores',
    show: 'Mostrar valores',
    hint: 'Toque nos meses',
  },
  months: [
    { short: 'NOV', label: 'NOV / 2026', balance: 79512.4, used: 14912.77, limit: 15000 },
    { short: 'DEZ', label: 'DEZ / 2026', balance: 82897.62, used: 10807.19, limit: 16000 },
    { short: 'JAN', label: 'JAN / 2027', balance: 84380.37, used: 12087.19, limit: 17000 },
    { short: 'FEV', label: 'FEV / 2027', balance: 86102.44, used: 6214.9, limit: 15000, projected: true },
    { short: 'MAR', label: 'MAR / 2027', balance: 88731.05, used: 4120.0, limit: 15000, projected: true },
  ] as Month[],
  how: {
    kicker: 'Como funciona',
    title: 'Um mês de cada vez, do jeito que o dinheiro chega e sai',
    steps: [
      {
        key: 'dashboard',
        month: 'DEZ',
        title: 'Veja qualquer dia do mês',
        body: 'Arraste o controle do cartão até qualquer dia e veja quanto vai ter na conta naquele dia, antes de ele chegar. Do dia do salário até o dia 31.',
        screen: 'dashboard',
        alt: 'Tela inicial com o saldo de dezembro e a lista de lançamentos',
      },
      {
        key: 'categories',
        month: 'DEZ',
        title: 'Divida o orçamento',
        body: 'Separe o mês em alocações como Casa, Mercado e Lazer. Agrupe com etiquetas e veja o que ainda não tem destino.',
        screen: 'categories',
        alt: 'Orçamento de dezembro dividido em alocações e etiquetas',
      },
      {
        key: 'statement',
        month: 'DEZ',
        title: 'Faturas do cartão',
        body: 'Cada cartão tem a sua fatura, com período, fechamento e vencimento. Pague ou marque como paga quando quiser.',
        screen: 'statement',
        alt: 'Fatura de um cartão com datas, total e lançamentos',
      },
      {
        key: 'installments',
        month: 'JAN',
        title: 'Parcelas e contas fixas',
        body: 'Lance uma compra em 12 vezes uma só vez. Cada parcela aparece no mês certo, com 3/12, 4/12 e assim por diante.',
        screen: 'installments',
        alt: 'Mês de janeiro com parcelas e contas recorrentes',
      },
      {
        key: 'ahead',
        month: 'FEV',
        title: 'Veja os próximos meses',
        body: 'O histórico mostra o que você gastou em cada mês e o que já está previsto para os próximos, com parcelas e contas fixas incluídas.',
        screen: 'ahead',
        alt: 'Histórico do orçamento com meses passados e previstos',
      },
    ] as Step[],
  },
  installments: {
    title: 'Celular novo',
    note: 'em 12 vezes',
    caption: 'Uma compra, doze meses no lugar certo',
    amount: 799.91,
  },
  v2: {
    kicker: 'Novo no 2.0',
    title: 'Mais moedas, menos digitação',
    body: 'A versão 2.0 traz carteiras em outra moeda, importação da fatura em PDF e categorias que você mesmo cria.',
    wallets: {
      title: 'Carteiras em outra moeda',
      body: 'Guarde dólares ou euros em uma carteira separada. O saldo fica na moeda dela e nunca se mistura com o principal.',
      header: 'Saldos',
      main: 'Principal',
      wallet: 'Carteira em dólar',
      total: 'Total aproximado',
      transfer: 'Transferência',
      rate: 'Cotação usada',
    },
    pdf: {
      title: 'Fatura em PDF',
      body: 'Escolha o PDF da fatura do cartão. O aparelho lê as linhas, confere com o total da fatura e você revisa antes de salvar.',
      file: 'fatura-dezembro.pdf',
      check: 'Bate com o total da fatura',
      rows: [
        ['Mercado do bairro', 312.48],
        ['Posto Serra Azul', 186.9],
        ['Restaurante', 89.98],
        ['Farmácia', 54.26],
        ['Passagens 4/6', 230.0],
        ['Celular novo 5/12', 799.91],
        ['Streaming de música', 46.09],
      ] as [string, number][],
      total: 'Total',
    },
    categories: {
      title: 'Categorias suas',
      body: 'Crie, renomeie, esconda e reordene categorias. O app passa a se organizar do seu jeito.',
      items: ['Casa', 'Mercado', 'Pet', 'Academia', 'Viagem', 'Presentes'],
      added: 'Pet',
    },
  },
  features: {
    title: 'Pequenas coisas que fazem diferença',
    hide: { title: 'Esconda os valores', body: 'Um toque no olho troca todos os valores por pontos. Bom para abrir o app no ônibus. Experimente aqui.' },
    fx: {
      title: 'Renda em outra moeda',
      body: 'Recebe em euro ou dólar? Lance no valor original e veja quanto chega em reais, com a cotação do mercado.',
      from: '€ 4.500,00',
      you: 'Você recebe',
      rateLabel: 'Mercado 5,7651',
    },
    devices: { title: 'iPhone, iPad e iPhone Duo', body: 'O mesmo app no telefone, no tablet e no Duo, aberto ou fechado, com a tela organizada para cada tamanho. Android em breve.' },
  },
  privacy: {
    kicker: 'Privacidade',
    title: 'Seus lançamentos ficam no seu aparelho',
    body: 'O Nituva não se conecta ao seu banco. Você lança os valores ou importa a fatura, e os dados ficam guardados no telefone. A leitura do PDF também acontece no aparelho.',
    link: 'Política de privacidade',
  },
  download: {
    title: 'Comece pelo mês que vem',
    body: 'Na App Store para iPhone, iPad e iPhone Duo. Android em breve.',
    cta: 'Baixar na App Store',
    android: 'Android em breve',
  },
  footer: {
    privacy: 'Política de privacidade',
    deleteAccount: 'Excluir conta',
    rights: 'Nituva',
    lang: 'English',
  },
};

export type Dict = typeof pt;

const en: Dict = {
  lang: 'en',
  htmlLang: 'en',
  locale: 'en-US',
  currency: 'USD',
  meta: {
    title: 'Nituva · Your money, month by month',
    description:
      'Add spending, installments and card statements, and see what is left at the end of each month. Your entries stay on your phone.',
  },
  nav: { how: 'How it works', new: 'New in 2.0', privacy: 'Privacy', download: 'Download', other: 'Português', otherHref: '/pt' },
  hero: {
    eyebrow: 'For iPhone, iPad and iPhone Duo',
    title: 'Your money, month by month',
    body: 'Add spending, installments and card statements. Nituva shows what you will have left on the last day of each month, before the month arrives.',
    primary: 'Download on the App Store',
    secondary: 'See how it works',
    cardBalance: 'Balance on the',
    used: 'Used',
    limit: 'Limit',
    projected: 'Projected',
    hide: 'Hide values',
    show: 'Show values',
    hint: 'Tap the months',
  },
  months: [
    { short: 'NOV', label: 'NOV / 2026', balance: 18412.3, used: 8288.14, limit: 8400 },
    { short: 'DEC', label: 'DEC / 2026', balance: 19309.62, used: 5051.38, limit: 8600 },
    { short: 'JAN', label: 'JAN / 2027', balance: 20071.79, used: 5601.38, limit: 8400 },
    { short: 'FEB', label: 'FEB / 2027', balance: 21140.5, used: 3112.4, limit: 8400, projected: true },
    { short: 'MAR', label: 'MAR / 2027', balance: 22305.95, used: 2410.0, limit: 8400, projected: true },
  ],
  how: {
    kicker: 'How it works',
    title: 'One month at a time, the way money comes in and goes out',
    steps: [
      {
        key: 'dashboard',
        month: 'DEC',
        title: 'See any day of the month',
        body: 'Drag the slider on the card to any day and see what you will have on that day, before it arrives. From payday to the 31st.',
        screen: 'dashboard',
        alt: 'Home screen with the December balance and the list of entries',
      },
      {
        key: 'categories',
        month: 'DEC',
        title: 'Split the budget',
        body: 'Split the month into allocations like Home, Groceries and Fun. Group them with tags and see what has no place yet.',
        screen: 'categories',
        alt: 'December budget split into allocations and tags',
      },
      {
        key: 'statement',
        month: 'DEC',
        title: 'Card statements',
        body: 'Each card has its own statement, with period, closing date and due date. Pay it or mark it as paid when you want.',
        screen: 'statement',
        alt: 'A card statement with dates, total and entries',
      },
      {
        key: 'installments',
        month: 'JAN',
        title: 'Installments and fixed bills',
        body: 'Add a purchase in 12 installments once. Each one shows up in the right month, as 3/12, 4/12 and so on.',
        screen: 'installments',
        alt: 'January with installments and recurring bills',
      },
      {
        key: 'ahead',
        month: 'FEB',
        title: 'See the months ahead',
        body: 'The history shows what you spent each month and what is already planned for the next ones, with installments and fixed bills included.',
        screen: 'ahead',
        alt: 'Budget history with past and projected months',
      },
    ],
  },
  installments: {
    title: 'New phone',
    note: 'in 12 installments',
    caption: 'One purchase, twelve months in the right place',
    amount: 99.91,
  },
  v2: {
    kicker: 'New in 2.0',
    title: 'More currencies, less typing',
    body: 'Version 2.0 adds wallets in other currencies, card statement import from PDF and categories you create yourself.',
    wallets: {
      title: 'Wallets in other currencies',
      body: 'Keep euros or pounds in a separate wallet. Its balance stays in its own currency and never mixes with the main one.',
      header: 'Balances',
      main: 'Main',
      wallet: 'Euro wallet',
      total: 'Approximate total',
      transfer: 'Transfer',
      rate: 'Rate used',
    },
    pdf: {
      title: 'Statements from PDF',
      body: 'Pick the PDF of your card statement. Your phone reads the rows, checks them against the statement total, and you review before saving.',
      file: 'statement-december.pdf',
      check: 'Matches the statement total',
      rows: [
        ['Corner grocery', 64.12],
        ['Gas station', 41.3],
        ['Food delivery', 35.52],
        ['Pharmacy', 18.74],
        ['Flights 4/6', 58.0],
        ['New phone 5/12', 99.91],
        ['Music streaming', 11.99],
      ],
      total: 'Total',
    },
    categories: {
      title: 'Your own categories',
      body: 'Create, rename, hide and reorder categories. The app follows the way you sort your money.',
      items: ['Home', 'Groceries', 'Pet', 'Gym', 'Travel', 'Gifts'],
      added: 'Pet',
    },
  },
  features: {
    title: 'Small things that matter',
    hide: { title: 'Hide the values', body: 'One tap on the eye turns every amount into dots. Handy on the bus. Try it here.' },
    fx: {
      title: 'Income in another currency',
      body: 'Paid in euros? Add it in the original amount and see what arrives in dollars, at the market rate.',
      from: '€4,500.00',
      you: 'You receive',
      rateLabel: 'Market 1.0810',
    },
    devices: { title: 'iPhone, iPad and iPhone Duo', body: 'The same app on your phone, your tablet and the Duo, open or closed, laid out for each size. Android is coming soon.' },
  },
  privacy: {
    kicker: 'Privacy',
    title: 'Your entries stay on your phone',
    body: 'Nituva does not connect to your bank. You add the amounts or import the statement, and the data is stored on your phone. Reading the PDF happens on the phone too.',
    link: 'Privacy policy',
  },
  download: {
    title: 'Start with next month',
    body: 'On the App Store for iPhone, iPad and iPhone Duo. Android is coming soon.',
    cta: 'Download on the App Store',
    android: 'Android coming soon',
  },
  footer: {
    privacy: 'Privacy policy',
    deleteAccount: 'Delete account',
    rights: 'Nituva',
    lang: 'Português',
  },
};

export const dicts: Record<Lang, Dict> = { pt, en };

export function formatMoney(value: number, d: Dict) {
  return new Intl.NumberFormat(d.locale, { style: 'currency', currency: d.currency, minimumFractionDigits: 2 }).format(value);
}
