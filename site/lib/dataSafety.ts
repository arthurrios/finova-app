import { ANDROID_V2_LIVE, SYNC_LIVE } from '@/lib/flags';
/**
 * Privacy as a headline: the home section and the /[lang]/your-data page. DRAFT (2026-12-10).
 *
 * Every claim checked on release/v2.0.0 (8c4ce858):
 *  - iOS pods: Firebase Auth, Messaging, Remote Config, Google Mobile Ads, Google Sign-In, SQLite.
 *    Android: Firebase Auth, Remote Config, play-services-ads (+ UMP), Credentials/Google ID.
 *    No Firebase Analytics, Crashlytics, Firestore or Storage on either app.
 *  - Hosts in app code: api.frankfurter.dev, economia.awesomeapi.com.br (both apps), itunes.apple.com
 *    lookup (iOS). The import code (iOS Services/Import + Scenes/DataImport, Android importer) has no
 *    network call; PDFs are read with PDFKit / pdfbox on the device.
 *  - Sync ships in 2.0 with Nituva Plus (Arthur, 2026-12-10; code on feature/cloud-sync: iCloud or Google
 *    Drive app folder on iPhone, Google Drive app folder on Android, no Nituva server).
 *  - Android: android:allowBackup="false", so the app's data is not in Google's backup.
 */
export type SafetyCopy = {
  kicker: string;
  title: string;
  body: string;
  pillars: { title: string; body: string; tag?: string }[];
  soon: { badge: string; title: string; body: string };
  leaves: string;
  more: string;
  diagram: { bank: string; pdf: string; phone: string; server: string; none: string; cloud: string; soon: string };
};

export type SafetyPage = {
  metaTitle: string;
  h1: string;
  lead: string;
  stays: { title: string; intro: string; items: string[] };
  leaves: { title: string; intro: string; rows: [string, string, string][]; head: [string, string, string]; note: string };
  cloud: { badge: string; title: string; items: string[] };
  faq: { title: string; intro: string; contact: string; items: [string, string][] };
  policy: string;
};

export const SAFETY: Record<'pt' | 'en', SafetyCopy> = {
  pt: {
    kicker: 'Privacidade',
    title: 'Seu dinheiro é assunto seu',
    body: (SYNC_LIVE ? 'Seus dados financeiros ficam no seu telefone, e na sua própria nuvem só se você ligar a sincronização. O Nituva não tem servidor nem banco de dados com os seus lançamentos.' : 'Seus dados financeiros ficam no seu telefone. O Nituva não tem servidor nem banco de dados com os seus lançamentos.'),
    pillars: [
      { title: 'Nenhum servidor com seus lançamentos', body: 'Lançamentos, cartões, faturas e orçamentos ficam só no aparelho. Não existe uma cópia deles com a gente.' },
      { title: 'O PDF é lido no telefone', tag: 'Na versão 2.0', body: 'Ao importar uma fatura ou um extrato, o Nituva lê o arquivo no próprio aparelho. O PDF não é enviado para lugar nenhum.' },
      { title: 'Sem acesso à sua conta do banco', body: 'O Nituva não pede senha nem acesso ao seu banco. Você lança ou importa e decide o que entra.' },
    ],
    soon: {
      badge: (SYNC_LIVE ? 'Nituva Plus, na versão 2.0' : 'Em breve no Nituva Plus'),
      title: 'Sincronize na sua própria nuvem',
      body: (SYNC_LIVE ? 'Se quiser, guarde uma cópia no seu iCloud ou Google Drive no iPhone, ou no Google Drive no Android. Troque de iPhone para Android e veja os mesmos dados, na sua conta, sem servidor do Nituva no meio. Faz parte do Nituva Plus, a assinatura do app.' : 'Se quiser, guarde uma cópia no seu iCloud ou Google Drive no iPhone, ou no Google Drive no Android. Troque de iPhone para Android e veja os mesmos dados, na sua conta, sem servidor do Nituva no meio. Vai fazer parte do Nituva Plus, a assinatura do app.'),
    },
    leaves: (SYNC_LIVE ? 'O que sai do telefone: o seu login, os anúncios do plano grátis e as cotações de moedas. Nada disso leva os seus lançamentos. Eles só saem com a sincronização, para a sua nuvem.' : 'O que sai do telefone: o seu login, os anúncios do plano grátis e as cotações de moedas. Nada disso leva os seus lançamentos.'),
    more: 'Veja tudo o que sai do telefone',
    diagram: { bank: 'PDF do banco (2.0)', pdf: 'lida aqui', phone: 'Seu telefone', server: 'Servidor do Nituva', none: 'não existe', cloud: 'Seu iCloud ou Google Drive', soon: (SYNC_LIVE ? 'no Plus, na 2.0' : 'em breve, no Plus') },
  },
  en: {
    kicker: 'Privacy',
    title: 'Your money is your business',
    body: (SYNC_LIVE ? 'Your financial data stays on your phone, and in your own cloud only if you turn on sync. Nituva has no server and no database with your entries.' : 'Your financial data stays on your phone. Nituva has no server and no database with your entries.'),
    pillars: [
      { title: 'No server with your entries', body: 'Entries, cards, statements and budgets are stored only on the device. We have no copy of them.' },
      { title: 'PDFs are read on the phone', tag: 'In version 2.0', body: 'When you import a card or bank statement, Nituva reads the file on the device itself. The PDF is not sent anywhere.' },
      { title: 'No access to your bank account', body: 'Nituva never asks for your bank password or access to your account. You add or import, and you decide what goes in.' },
    ],
    soon: {
      badge: (SYNC_LIVE ? 'Nituva Plus, in version 2.0' : 'Coming soon with Nituva Plus'),
      title: 'Sync to your own cloud',
      body: (SYNC_LIVE ? 'If you want, keep a copy in your iCloud or Google Drive on iPhone, or in Google Drive on Android. Move from iPhone to Android and see the same data, in your own account, with no Nituva server in between. It is part of Nituva Plus, the app\u2019s subscription.' : 'If you want, keep a copy in your iCloud or Google Drive on iPhone, or in Google Drive on Android. Move from iPhone to Android and see the same data, in your own account, with no Nituva server in between. It will be part of Nituva Plus, the app\u2019s subscription.'),
    },
    leaves: (SYNC_LIVE ? 'What leaves the phone: your sign-in, the ads in the free plan, and exchange rates. None of it carries your entries. They leave only with sync, to your own cloud.' : 'What leaves the phone: your sign-in, the ads in the free plan, and exchange rates. None of it carries your entries.'),
    more: 'See everything that leaves the phone',
    diagram: { bank: 'PDF statement (2.0)', pdf: 'read here', phone: 'Your phone', server: 'Nituva server', none: 'does not exist', cloud: 'Your iCloud or Google Drive', soon: (SYNC_LIVE ? 'with Plus, in 2.0' : 'coming soon, in Plus') },
  },
};

export const SAFETY_PAGE: Record<'pt' | 'en', SafetyPage> = {
  pt: {
    metaTitle: 'Privacidade: o que fica no seu celular · Nituva',
    h1: 'Por que seus dados financeiros estão seguros no Nituva',
    lead: (SYNC_LIVE ? 'Seus dados financeiros ficam no seu telefone, no iPhone e no Android, e só vão para a sua própria nuvem se você quiser. Aqui está o que fica, o que sai e por quê.' : 'Seus dados financeiros ficam no seu telefone, no iPhone e no Android. Aqui está o que fica, o que sai e por quê.'),
    stays: {
      title: (SYNC_LIVE ? 'O que fica no seu telefone' : 'O que fica só no seu telefone'),
      intro: (SYNC_LIVE ? 'Tudo o que você lança ou importa mora no armazenamento privado do app. Não existe outra cópia, a não ser que você ligue a sincronização do Nituva Plus. Aí a cópia fica na sua própria nuvem.' : 'Tudo o que você lança ou importa mora no armazenamento privado do app. Não existe outra cópia.'),
      items: [
        'Lançamentos: valores, descrições, datas, categorias e observações',
        'Cartões, faturas, parcelas e contas que se repetem',
        'Orçamentos, alocações, etiquetas e carteiras em outra moeda',
        'Os PDFs que você importa e o texto lido deles (importação na versão 2.0)',
        'Sua foto de perfil e os ajustes do app',
      ],
    },
    leaves: {
      title: 'O que sai do telefone, e por quê',
      intro: (SYNC_LIVE ? 'Poucas coisas saem. Seus lançamentos só saem se você ligar a sincronização, e vão para a sua própria nuvem.' : 'Poucas coisas saem, e nenhuma delas leva seus lançamentos.'),
      head: ['O quê', 'Para quem', 'Por quê'],
      rows: [
        ...(SYNC_LIVE ? [['Uma cópia dos seus dados, só se você ligar a sincronização (Nituva Plus)', 'O seu próprio iCloud (Apple) ou o seu Google Drive, numa pasta só do app', 'Para o iPhone, o iPad e o Android mostrarem os mesmos dados. O Nituva não tem servidor para isso e não lê essa cópia'] as [string, string, string]] : []),
        ['E-mail, nome e um identificador', 'Google (Firebase Authentication). Apple (só no iPhone) ou Google, se você entrar com eles', 'Para você entrar na sua conta'],
        ['Identificadores do aparelho e interação com anúncios', 'Google AdMob, só no plano grátis', (ANDROID_V2_LIVE ? 'Para mostrar anúncios. Onde a lei exige, o app pede seu consentimento antes. No Android, os anúncios nunca são personalizados. No iPhone, também não, se você não permitir o rastreamento' : 'Para mostrar anúncios. Onde a lei exige, o app pede seu consentimento antes. No iPhone, os anúncios não são personalizados se você não permitir o rastreamento')],
        ['Versão do app e dados básicos do aparelho', 'Google (Firebase Remote Config)', 'Para ligar ou desligar alguns recursos, como os anúncios'],
        ['Códigos de moeda e datas', 'Frankfurter e AwesomeAPI', 'Para buscar cotações quando você usa outra moeda'],
        ['Um código de notificação (iPhone)', 'Google (Firebase Cloud Messaging)', 'Para avisos sobre o app. Lembretes de contas são feitos no aparelho'],
        ['Um pedido de versão (iPhone)', 'Apple (App Store)', 'Para saber se existe uma versão nova'],
      ],
      note: 'O app não usa ferramentas de análise de uso nem de relatório de falhas.',
    },
    cloud: {
      badge: (SYNC_LIVE ? 'Nituva Plus, na versão 2.0' : 'Em breve no Nituva Plus'),
      title: 'Sincronização na sua própria nuvem',
      items: [
        'Um recurso do Nituva Plus, a assinatura do app. Sem ele, nada muda: tudo continua só no telefone.',
        'No iPhone e no iPad: o seu iCloud ou o seu Google Drive. No Android: o seu Google Drive.',
        'No Drive, os dados ficam numa pasta do app dentro da sua conta.',
        'Use o Google Drive nos dois aparelhos para trocar de iPhone para Android e ver os mesmos dados.',
        'Sem servidor do Nituva no meio. A cópia é sua, na sua conta.',
      ],
    },
    faq: {
      title: 'Perguntas frequentes',
      intro: 'O que as pessoas mais perguntam sobre onde ficam os dados do Nituva.',
      contact: 'Ficou alguma dúvida? Escreva para',
      items: [
        ['O PDF da fatura ou do extrato passa por algum servidor?', 'Não. A importação de PDF chega na versão 2.0. O arquivo é aberto e lido no próprio aparelho. Ele não é enviado para nós nem para outra empresa.'],
        // NEEDS LAWYER REVIEW (2026-12-11): narrowed to financial data on Arthur's call; AdMob still gets device data (section 3).
        ['O Nituva vende meus dados?', 'Nunca vendemos seus dados financeiros. Eles ficam no seu aparelho e nunca chegam aos anúncios.'],
        ['E se eu perder o telefone?', (SYNC_LIVE ? 'No iPhone, se o Backup do iCloud estiver ligado, o iOS guarda os dados do app nesse backup. No Android, hoje os dados do Nituva não entram no backup do Google. A sincronização na sua nuvem, do Nituva Plus, resolve isso nos dois.' : 'No iPhone, se o Backup do iCloud estiver ligado, o iOS guarda os dados do app nesse backup. No Android, hoje os dados do Nituva não entram no backup do Google. A sincronização na sua nuvem, que chega em breve no Nituva Plus, resolve isso nos dois.')],
        ['Por que preciso de uma conta?', 'A conta separa os seus dados financeiros dos de outras pessoas que usem o mesmo aparelho. O login fica com o Google (Firebase). Seus lançamentos, não.'],
        ['Como apago minha conta?', 'Nos Ajustes do app, ou pela página Excluir conta. A política de privacidade diz exatamente o que é apagado.'],
      ],
    },
    policy: 'Ler a política de privacidade completa',
  },
  en: {
    metaTitle: 'Privacy: what stays on your phone · Nituva',
    h1: 'Why your financial data is safe with Nituva',
    lead: (SYNC_LIVE ? 'Your financial data stays on your phone, on iPhone and on Android, and goes to your own cloud only if you want. Here is what stays, what leaves and why.' : 'Your financial data stays on your phone, on iPhone and on Android. Here is what stays, what leaves and why.'),
    stays: {
      title: (SYNC_LIVE ? 'What stays on your phone' : 'What stays only on your phone'),
      intro: (SYNC_LIVE ? 'Everything you add or import lives in the app\u2019s private storage. There is no other copy, unless you turn on Nituva Plus sync. Then the copy is in your own cloud.' : 'Everything you add or import lives in the app\u2019s private storage. There is no other copy.'),
      items: [
        'Entries: amounts, descriptions, dates, categories and notes',
        'Cards, statements, installments and repeating bills',
        'Budgets, allocations, tags and wallets in other currencies',
        'The PDFs you import and the text read from them (import comes in version 2.0)',
        'Your profile photo and app settings',
      ],
    },
    leaves: {
      title: 'What leaves the phone, and why',
      intro: (SYNC_LIVE ? 'Only a few things leave. Your entries leave only if you turn on sync, and they go to your own cloud.' : 'Only a few things leave, and none of them carries your entries.'),
      head: ['What', 'To whom', 'Why'],
      rows: [
        ...(SYNC_LIVE ? [['A copy of your data, only if you turn on sync (Nituva Plus)', 'Your own iCloud (Apple) or your Google Drive, in an app-only folder', 'So your iPhone, iPad and Android show the same data. Nituva has no server for this and cannot read that copy'] as [string, string, string]] : []),
        ['Email, name and a user ID', 'Google (Firebase Authentication). Apple (iPhone only) or Google, if you sign in with them', 'So you can sign in to your account'],
        ['Device identifiers and how you interact with ads', 'Google AdMob, only in the free plan', (ANDROID_V2_LIVE ? 'To show ads. Where the law requires it, the app asks for your consent first. On Android, ads are never personalized. On iPhone, they are not either, unless you allow tracking' : 'To show ads. Where the law requires it, the app asks for your consent first. On iPhone, ads are not personalized unless you allow tracking')],
        ['App version and basic device information', 'Google (Firebase Remote Config)', 'To turn some features on or off, such as ads'],
        ['Currency codes and dates', 'Frankfurter and AwesomeAPI', 'To get exchange rates when you use another currency'],
        ['A notification token (iPhone)', 'Google (Firebase Cloud Messaging)', 'For notices about the app. Bill reminders are made on the device'],
        ['A version check (iPhone)', 'Apple (App Store)', 'To see if a new version is out'],
      ],
      note: 'The app uses no usage-analytics or crash-reporting tools.',
    },
    cloud: {
      badge: (SYNC_LIVE ? 'Nituva Plus, in version 2.0' : 'Coming soon with Nituva Plus'),
      title: 'Sync to your own cloud',
      items: [
        'A Nituva Plus feature, the app\u2019s subscription. Without it, nothing changes: everything stays on the phone.',
        'On iPhone and iPad: your iCloud or your Google Drive. On Android: your Google Drive.',
        'In Drive, the data sits in an app folder inside your own account.',
        'Use Google Drive on both devices to move from iPhone to Android and see the same data.',
        'No Nituva server in between. The copy is yours, in your account.',
      ],
    },
    faq: {
      title: 'Frequently Asked Questions',
      intro: 'What people ask most about where Nituva keeps their data.',
      contact: 'Still have a question? Write to',
      items: [
        ['Does my statement PDF go through a server?', 'No. PDF import comes in version 2.0. The file is opened and read on the device itself. It is not sent to us or to any other company.'],
        // NEEDS LAWYER REVIEW (2026-12-11): narrowed to financial data on Arthur's call; AdMob still gets device data (section 3).
        ['Does Nituva sell my data?', 'We never sell your financial data. It stays on your device and never reaches the ads.'],
        ['What if I lose my phone?', (SYNC_LIVE ? 'On iPhone, if iCloud Backup is on, iOS keeps the app’s data in that backup. On Android, Nituva’s data is not in Google’s backup today. Sync to your own cloud, with Nituva Plus, solves this on both.' : 'On iPhone, if iCloud Backup is on, iOS keeps the app’s data in that backup. On Android, Nituva’s data is not in Google’s backup today. Sync to your own cloud, coming soon with Nituva Plus, solves this on both.')],
        ['Why do I need an account?', 'The account keeps your financial data apart from other people who use the same device. Your sign-in is held by Google (Firebase). Your entries are not.'],
        ['How do I delete my account?', 'In the app’s Settings, or on the Delete account page. The privacy policy says exactly what is deleted.'],
      ],
    },
    policy: 'Read the full privacy policy',
  },
};

/**
 * Opt-in bank accuracy count (decided 2026-12-09, NOT in release/v2.0.0 yet). Ready but hidden:
 * set BANK_COUNT_LIVE = true in the same release that ships it. It adds a row to the "what leaves"
 * table here and a paragraph to section 3 of the privacy policy (lib/privacy.ts).
 */
export const BANK_COUNT_LIVE = false;

export const BANK_COUNT_ROW: Record<'pt' | 'en', [string, string, string]> = {
  pt: ['Só se você permitir: o banco da fatura e se o total bateu (sim ou não)', 'Um pequeno serviço do Nituva (Google Cloud Functions)', 'Para mostrar a taxa de acerto de cada banco na importação. Sem documento, texto, nomes, valores ou datas. O IP e os dados do aparelho não são guardados'],
  en: ['Only if you allow it: the statement’s bank and whether the total matched (yes or no)', 'A small Nituva service (Google Cloud Functions)', 'To show how accurate the import is for each bank. No document, text, names, amounts or dates. Your IP address and device details are not stored'],
};

export const BANK_COUNT_POLICY: Record<'pt' | 'en', { h: string; p: string }> = {
  pt: {
    h: 'Taxa de acerto dos bancos (opcional)',
    p: 'Se você permitir, depois de importar uma fatura o app envia só duas coisas: qual é o banco e se o total lido bateu com o total da fatura (sim ou não). Nenhum documento, texto, nome, valor ou data sai do aparelho. O envio vai para um pequeno serviço nosso no Google Cloud Functions, protegido pelo Firebase App Check e com limite de envios por instalação. Esse serviço não registra nem guarda seu endereço IP ou dados do aparelho. Você pode desligar isso quando quiser.',
  },
  en: {
    h: 'Bank accuracy (optional)',
    p: 'If you allow it, after you import a statement the app sends only two things: which bank it is, and whether the total it read matched the statement total (yes or no). No document, text, name, amount or date leaves the device. It goes to a small service of ours on Google Cloud Functions, protected by Firebase App Check and limited per installation. This service does not log or store your IP address or device details. You can turn this off at any time.',
  },
};
