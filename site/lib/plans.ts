/**
 * The plans page (/[lang]/plans): Free, Nituva Plus and Family, what each has, the prices and how to subscribe.
 * Source: docs/subscription-plan.md (plan/subscriptions) and Arthur's picks of 2026-12-10/11.
 * DRAFT PRICES (Arthur chose "show draft prices", 2026-12-12). Plans are NOT on sale yet: they come with 2.0,
 * in the App Store and Google Play only. Check every price against the stores before 2.0 ships.
 * Held out of search (SEARCH_HOLD in lib/seo.ts) until the plans are on sale.
 */

type Plan = {
  id: 'free' | 'plus' | 'family';
  name: string;
  tagline: string;
  price: string;
  priceNote: string;
  extra?: string;
  items: string[];
};
type Step = { title: string; body: string };
type Page = {
  metaTitle: string; kicker: string; h1: string; lead: string; soon: string;
  plansTitle: string; plansLead: string; plans: Plan[]; popular: string;
  stepsTitle: string; stepsLead: string; steps: Step[];
  promisesTitle: string; promises: Step[];
  faqTitle: string; faqIntro: string; contact: string; faq: { q: string; a: string }[];
};

export const PLANS_PAGE: Record<'pt' | 'en', Page> = {
  pt: {
    metaTitle: 'Planos do Nituva: Grátis, Plus e Família · Nituva',
    kicker: 'Planos',
    h1: 'Comece grátis. Assine quando quiser mais.',
    lead: 'O Nituva tem um plano grátis para sempre. O Nituva Plus tira os anúncios e libera tudo. O Família leva o Plus para até 6 pessoas.',
    soon: 'Os planos chegam com o Nituva 2.0. Os preços abaixo ainda podem mudar.',
    plansTitle: 'Os planos',
    plansLead: 'Tudo o que você usa hoje continua grátis. Os planos pagos somam o que é novo na 2.0.',
    popular: 'Recomendado',
    plans: [
      {
        id: 'free', name: 'Grátis', tagline: 'Para organizar o mês', price: 'R$ 0', priceNote: 'para sempre',
        items: ['Lançamentos, parcelas, cartões e faturas', 'Orçamentos e categorias padrão', 'Contas que se repetem e lembretes', 'Com anúncios'],
      },
      {
        id: 'plus', name: 'Nituva Plus', tagline: 'Para quem quer tudo', price: 'R$ 79,90/ano', priceNote: 'ou R$ 9,90/mês',
        extra: '7 dias grátis no plano anual. Ou pague uma vez: R$ 199,90 para sempre.',
        items: ['Tudo do Grátis', 'Sem anúncios', 'Carteiras em outra moeda', 'Categorias suas', 'Importação de fatura e extrato em PDF, vários arquivos de uma vez', 'Orçamentos em todas as moedas', 'Sincronização entre iPhone, iPad e Android, na sua nuvem'],
      },
      {
        id: 'family', name: 'Família', tagline: 'Para a casa toda', price: 'R$ 119,90/ano', priceNote: 'ou R$ 14,90/mês',
        extra: '7 dias grátis no plano anual. Até 6 pessoas: você e mais 5. Os grupos começam no iPhone e no iPad; Android depois.',
        items: ['Nituva Plus para cada pessoa do grupo', 'Orçamentos e lançamentos em conjunto', 'Cada pessoa vê o que as outras fazem no grupo', 'Só quem assina paga. Quem entra no grupo não paga nada'],
      },
    ],
    stepsTitle: 'Como assinar',
    stepsLead: 'Você assina dentro do app. O pagamento é feito pela App Store ou pelo Google Play, com a conta que você já usa.',
    steps: [
      { title: 'Baixe o Nituva', body: 'Na App Store para iPhone e iPad. No Android, o Nituva ainda está em teste fechado no Google Play: entre no teste em nituva.com/pt/android.' },
      { title: 'Abra Configurações → Nituva Plus', body: 'Ou toque em algo do Plus, como uma segunda carteira ou a sincronização. O app mostra os planos.' },
      { title: 'Escolha o plano', body: 'Plus ou Família. Mensal, anual ou, no Plus, pagamento único.' },
      { title: 'Confirme na loja', body: 'A App Store ou o Google Play cobra e mostra a renovação. Você cancela quando quiser, nos ajustes da loja.' },
    ],
    promisesTitle: 'O que não muda',
    promises: [
      { title: 'Seus dados nunca ficam presos', body: 'Se a assinatura acabar, tudo o que você criou continua lá. Para criar carteiras ou categorias novas e importar PDFs, você precisa do Plus.' },
      { title: 'Quem já usa é Fundador', body: 'Quem usa o Nituva antes da 2.0 ganha o Nituva Plus grátis, para sempre.' },
      { title: 'Sem cartão no site', body: 'O site não vende nada. Toda compra é feita na App Store ou no Google Play.' },
    ],
    faqTitle: 'Perguntas',
    faqIntro: 'Ainda não há planos à venda. Eles chegam com o Nituva 2.0.',
    contact: 'Ainda com dúvida? Escreva para',
    faq: [
      { q: 'O plano grátis vai acabar?', a: 'Não. O plano grátis é para sempre e mantém tudo o que o app faz hoje.' },
      { q: 'Já uso o Nituva. Vou ter que pagar?', a: 'Não. Quem usa o Nituva antes da 2.0 é Fundador e ganha o Nituva Plus grátis, para sempre. O plano Família é à parte: para criar um grupo, o Fundador assina o Família. Para entrar no grupo de outra pessoa, não paga nada.' },
      { q: 'Comprei no iPhone. Vale no Android?', a: 'Sim, para a sincronização. Quando os dois aparelhos sincronizam pelo Google Drive, o Plus comprado em um vale no outro.' },
      { q: 'Posso testar o Plus e depois o Família?', a: 'Na App Store, o teste grátis de 7 dias vale uma vez para o Plus e o Família juntos. Quem já testou o Plus não ganha outro teste no Família.' },
      { q: 'Como cancelo?', a: 'Nos ajustes de assinaturas da App Store ou do Google Play. O Plus continua até o fim do período pago.' },
      { q: 'O que acontece se eu cancelar?', a: 'Você volta para o plano grátis. Nada é apagado: carteiras, categorias e lançamentos importados continuam lá. Para criar carteiras ou categorias novas e importar PDFs, você precisa do Plus de novo.' },
      { q: 'Posso pagar com Pix ou boleto?', a: 'Por enquanto, não. Na 2.0, o pagamento é só pela App Store ou pelo Google Play, com as formas que a loja aceita.' },
    ],
  },
  en: {
    metaTitle: 'Nituva plans: Free, Plus and Family · Nituva',
    kicker: 'Plans',
    h1: 'Start free. Subscribe when you want more.',
    lead: 'Nituva has a free plan, for good. Nituva Plus removes the ads and opens everything. Family brings Plus to up to 6 people.',
    soon: 'The plans come with Nituva 2.0. The prices below can still change.',
    plansTitle: 'The plans',
    plansLead: 'Everything you use today stays free. The paid plans add what is new in 2.0.',
    popular: 'Recommended',
    plans: [
      {
        id: 'free', name: 'Free', tagline: 'To plan your month', price: '$0', priceNote: 'for good',
        items: ['Entries, installments, cards and statements', 'Budgets and the default categories', 'Repeating bills and reminders', 'With ads'],
      },
      {
        id: 'plus', name: 'Nituva Plus', tagline: 'For people who want it all', price: '$39.99/year', priceNote: 'or $4.99/month',
        extra: '7 days free on the yearly plan. Or pay once: $79.99 for good.',
        items: ['Everything in Free', 'No ads', 'Wallets in other currencies', 'Your own categories', 'Card and bank statement import from PDF, many files at once', 'Budgets in every currency', 'Sync between iPhone, iPad and Android, in your own cloud'],
      },
      {
        id: 'family', name: 'Family', tagline: 'For the whole home', price: '$59.99/year', priceNote: 'or $7.99/month',
        extra: '7 days free on the yearly plan. Up to 6 people: you and 5 more. Groups start on iPhone and iPad; Android later.',
        items: ['Nituva Plus for each person in the group', 'Shared budgets and entries', 'Everyone sees what the others do in the group', 'Only the buyer pays. People who join pay nothing'],
      },
    ],
    stepsTitle: 'How to subscribe',
    stepsLead: 'You subscribe inside the app. You pay through the App Store or Google Play, with the account you already use.',
    steps: [
      { title: 'Get Nituva', body: 'On the App Store for iPhone and iPad. On Android, Nituva is still in a closed test on Google Play: join it at nituva.com/en/android.' },
      { title: 'Open Settings → Nituva Plus', body: 'Or tap something in Plus, like a second wallet or sync. The app shows the plans.' },
      { title: 'Pick a plan', body: 'Plus or Family. Monthly, yearly or, for Plus, one payment.' },
      { title: 'Confirm in the store', body: 'The App Store or Google Play charges you and shows the renewal. Cancel at any time in the store settings.' },
    ],
    promisesTitle: 'What does not change',
    promises: [
      { title: 'Your data is never locked', body: 'If your subscription ends, everything you made stays. To make new wallets or categories and import PDFs, you need Plus.' },
      { title: 'Current users are Founders', body: 'People who use Nituva before 2.0 get Nituva Plus for free, for good.' },
      { title: 'No card on the website', body: 'The website sells nothing. Every purchase happens in the App Store or Google Play.' },
    ],
    faqTitle: 'Questions',
    faqIntro: 'No plan is on sale yet. They come with Nituva 2.0.',
    contact: 'Still have a question? Write to',
    faq: [
      { q: 'Will the free plan go away?', a: 'No. The free plan is for good and keeps everything the app does today.' },
      { q: 'I already use Nituva. Do I have to pay?', a: 'No. People who use Nituva before 2.0 are Founders and get Nituva Plus for free, for good. Family is separate: to make a group, a Founder buys Family. To join someone else’s group, they pay nothing.' },
      { q: 'I bought on iPhone. Does it work on Android?', a: 'Yes, for sync. When both devices sync through Google Drive, Plus bought on one works on the other.' },
      { q: 'Can I try Plus and then Family?', a: 'On the App Store, the 7-day free trial counts once for Plus and Family together. If you already tried Plus, you do not get another trial for Family.' },
      { q: 'How do I cancel?', a: 'In the subscription settings of the App Store or Google Play. Plus stays until the end of the paid period.' },
      { q: 'What happens if I cancel?', a: 'You go back to the free plan. Nothing is deleted: your wallets, categories and imported entries stay. To make new wallets or categories and import PDFs, you need Plus again.' },
      { q: 'Can I pay another way?', a: 'Not for now. In 2.0 you pay only through the App Store or Google Play, with the ways the store takes.' },
    ],
  },
};
