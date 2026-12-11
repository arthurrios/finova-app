/**
 * The Nituva privacy policy, in English and Portuguese. Live on nituva.com since 2026-12-11 (Arthur approved it;
 * the lawyer review is still open).
 *
 * Written from the release/v2.0.0 code, not from the old page:
 *  - Podfile: Firebase Auth, Firebase Messaging, Firebase Remote Config, Google Mobile Ads, Google Sign-In.
 *    No Firestore, Storage, Analytics or Crashlytics. Sign in with Apple is in AuthenticationManager.
 *  - Android (release/v2.0.0): Firebase Auth + Remote Config, AdMob + UMP, npa=1 on every ad request and
 *    Google's restricted data processing (gad_rdp=1) (Arthur chose this 2026-12-10; ships with Android 2.0;
 *    iOS does NOT send RDP), Google sign-in only, no FCM, allowBackup=false, pdfbox import.
 *  - Ads: Remote Config switch → Google UMP consent → App Tracking Transparency → non-personalized ads
 *    ("npa") unless tracking is allowed (Core/Ads/AdsManager.swift).
 *  - Exchange rates: api.frankfurter.dev and economia.awesomeapi.com.br. Version check: itunes.apple.com/lookup.
 *  - Financial data lives in the app's SQLite database on the device. There is no cloud sync.
 *  - Deleting the account removes the Firebase account, then only this user's Transactions and Budgets
 *    rows, profile photo and settings (SettingsViewModel.clearCurrentUserDataForDeletion). Cards,
 *    statements, allocations, tags and wallets stay on the device: the text says so. App gap, not fixed here.
 *  - "CloudKit"/"CKRecord" in the code are only column names (ck_record_id...) and comments: no file
 *    imports CloudKit, the entitlements have no iCloud key, and nothing links Crashlytics.
 * The old policy (finova-privacy-policy.vercel.app, 7/12/2025) claimed cross-device sync, iCloud sync,
 * multi-factor sign-in and crash analytics. None of those is in the app, so they are gone.
 */
import { BANK_COUNT_LIVE, BANK_COUNT_POLICY } from './dataSafety';
/** In 'p' and list text, [label](https://…) becomes a link (see app/[lang]/privacy/page.tsx). */
export type Block = { t: 'p' | 'h3'; text: string } | { t: 'ul'; items: string[] };
export type Section = { title: string; blocks: Block[] };
export type Policy = { title: string; updated: string; draft: boolean; sections: Section[] };

export const CONTACT_EMAIL = 'contact@nituva.com';
// Arthur approved this text to go live on 2026-12-11 (lawyer review still open; see the NEEDS LAWYER REVIEW notes).
const DRAFT = false;

const en: Policy = {
  title: 'Nituva privacy policy',
  updated: 'December 11, 2026',
  draft: DRAFT,
  sections: [
    {
      title: '1. Introduction',
      blocks: [
        { t: 'p', text: 'Nituva (formerly Finova) is a personal finance app for iPhone, iPad and Android. This policy explains what information the app handles, where it is kept, who receives it and what you can do about it.' },
        { t: 'p', text: 'In short: your financial data stays on your device. We do not send it to our servers, because we have none for it, and we never sell it. To sign in, send notifications, show ads and look up exchange rates, the app uses a few outside services, listed below.' },
      ],
    },
    {
      title: '2. Information that stays on your device',
      blocks: [
        { t: 'p', text: 'This information is stored only in the app’s private storage on your device:' },
        { t: 'ul', items: [
          'Entries: income and spending, with amounts, descriptions, dates, categories and notes',
          'Budgets: monthly limits, allocations, tags and your own categories',
          'Cards and statements: card names, the last four digits you type, closing and due days, limits and statements',
          'Installments, repeating entries and wallets, including entries in other currencies',
          'Imported files: when you import a statement, the app reads the file on your device. The file’s contents are not sent anywhere',
          'Your profile photo, currency and app settings',
          'Face ID, Touch ID or Android fingerprint and face unlock: only the on/off setting. The phone’s system checks your face or finger; the app never receives that data',
        ] },
        { t: 'p', text: 'On iPhone and iPad, if you use iCloud Backup or a computer backup, iOS can include the app’s data in that backup, under Apple’s terms. On Android, the app’s data is not included in Google’s device backup. The app itself has no cloud sync yet.' },
      ],
    },
    {
      title: '3. Information that leaves your device',
      blocks: [
        { t: 'h3', text: 'Your account' },
        { t: 'p', text: 'To create and sign in to your account, the app uses Firebase Authentication (Google). It receives your email address, your name and a user ID. If you choose Sign in with Google or Sign in with Apple, that service also takes part in the sign-in. Sign in with Apple, on iPhone and iPad only, can hide your real email address.' },
        { t: 'h3', text: 'Notifications' },
        { t: 'p', text: 'On iPhone and iPad, to send you notices, such as news about app updates, the app registers your device with Firebase Cloud Messaging (Google), which gives it a notification token. The Android app does not use this service. On both, reminders about your bills and statements are made on your device.' },
        { t: 'h3', text: 'Remote settings' },
        { t: 'p', text: 'The app uses Firebase Remote Config (Google) to turn some features on or off, for example ads. To do this, Google receives basic information about the app and the device, such as the app version.' },
        { t: 'h3', text: 'Ads' },
        { t: 'p', text: 'The app shows ads from Google AdMob. Where the law requires it, the app first asks for your consent with Google’s consent form. On iPhone and iPad, iOS then asks if the app may track you. If you do not allow tracking, the ads are not personalized. On Android, the ads are never personalized, and the app turns on Google’s restricted data processing, which limits how Google uses the data for ads. AdMob can collect device identifiers, your IP address and how you interact with ads, as described in [Google’s privacy policy](https://policies.google.com/privacy). Google explains how it uses this data in [How Google uses information from sites or apps that use our services](https://policies.google.com/technologies/partner-sites). Ads never receive your financial data.' },
        { t: 'h3', text: 'Exchange rates' },
        { t: 'p', text: 'When you use another currency, the app gets exchange rates from Frankfurter (api.frankfurter.dev) and AwesomeAPI (economia.awesomeapi.com.br). The request contains only currency codes and dates. Like any website, these services can see your IP address.' },
        { t: 'h3', text: 'App version' },
        { t: 'p', text: 'On iPhone and iPad, the app asks Apple’s App Store if a newer version is available. On Android, it asks Google Play, which receives basic information about the app and the device.' },
      ],
    },
    {
      title: '4. How we use information',
      blocks: [
        { t: 'ul', items: [
          'To create your account, sign you in and keep your data apart from other accounts on the same device',
          'To send notifications you agreed to receive',
          'To show ads, following the choices you made about consent and tracking',
          'To answer you when you write to us',
          'To obey the law',
        ] },
        { t: 'p', text: 'We do not use your financial data for ads, profiles or any purpose outside the app, because it does not leave your device.' },
      ],
    },
    {
      title: '5. Sharing',
      blocks: [
        // NEEDS LAWYER REVIEW (2026-12-11): narrowed to financial data on Arthur's call; AdMob still gets device data (section 3).
        { t: 'p', text: 'We never sell or rent your financial data. Only these services receive the information described in section 3:' },
        { t: 'ul', items: [
          'Google: Firebase Authentication, Firebase Cloud Messaging, Firebase Remote Config, Google AdMob, Google Sign-In and Google Play (app updates on Android)',
          'Apple: Sign in with Apple and the App Store',
          'Frankfurter and AwesomeAPI: exchange rates',
        ] },
        { t: 'p', text: 'Each of these services processes data under its own privacy policy. We use only services that protect your data in the same way as this policy, or better. Some of them process data outside your country, including in the United States. We can also share information if the law, a court order or a public authority requires it.' },
      ],
    },
    {
      title: '6. Security',
      blocks: [
        { t: 'p', text: 'Your data is kept in the app’s private storage, which other apps cannot read. On iPhone and iPad, iOS protects it with your device passcode. You can also lock the app with Face ID or Touch ID, or on Android with fingerprint or face unlock. The app connects to the services above over encrypted connections (HTTPS). No system is completely secure, so we recommend a strong passcode or screen lock on your device.' },
      ],
    },
    {
      title: '7. Keeping and deleting your data',
      blocks: [
        { t: 'p', text: 'Data on your device stays there until you delete it, delete your account or delete the app.' },
        { t: 'p', text: 'You can delete your account in the app’s Settings, or by following the steps at /delete-account. This deletes your sign-in account. Then, on that device, it deletes your entries, budgets, profile photo and settings. Other data, such as cards, statements, allocations and wallets, stays on the device until you delete the app. Google and Apple keep sign-in, notification and ad records under their own policies.' },
      ],
    },
    {
      title: '8. Your choices',
      blocks: [
        { t: 'ul', items: [
          'Ad consent: open Settings in the app and choose Privacy choices (shown where the law requires it)',
          'Tracking on iPhone and iPad: iOS Settings, then Privacy & Security, then Tracking',
          'Notifications: iOS Settings, then Notifications, then Nituva; on Android, Settings, then Apps, then Nituva, then Notifications',
          'Your account: sign out or delete your account at any time',
        ] },
      ],
    },
    {
      title: '9. Your rights in Brazil (LGPD)',
      blocks: [
        { t: 'p', text: 'If you are in Brazil, the Lei Geral de Proteção de Dados (Law 13.709/2018) gives you the right to: confirm whether we process your data; access it; correct it; have it anonymized, blocked or deleted; move it to another provider; know who we share it with; and withdraw your consent. Most of your data is only on your device, where you control it directly. For the rest, write to us at the email below. You can also complain to the ANPD (Autoridade Nacional de Proteção de Dados).' },
      ],
    },
    {
      // NEEDS LAWYER REVIEW (2026-12-10): AdMob ads, even non-personalized and with RDP on Android, may count as
      // "sharing" under the CPRA. Keep the 'do not sell or share' wording only if a lawyer agrees. Same for the pt copy.
      title: '10. California',
      blocks: [
        // NEEDS LAWYER REVIEW (2026-12-11): narrowed to financial data on Arthur's call; AdMob still gets device data (section 3).
        { t: 'p', text: 'We never sell your financial data. We do not share personal information with third parties for their own direct marketing. If you live in California, you can ask us once a year, free of charge, for information about such sharing under Civil Code Section 1798.83.' },
      ],
    },
    {
      title: '11. Children',
      blocks: [
        { t: 'p', text: 'Nituva is not meant for children under 13, and we do not knowingly collect their information. If you think a child under 13 has given us information, write to us and we will delete it.' },
      ],
    },
    {
      title: '12. Do Not Track',
      blocks: [
        { t: 'p', text: 'There is no common standard for Do Not Track signals, so the app does not respond to them. On iPhone and iPad, tracking for ads is controlled by the iOS tracking setting in section 8. On Android, the ads are never personalized, as section 3 says.' },
      ],
    },
    {
      title: '13. Changes to this policy',
      blocks: [
        { t: 'p', text: 'When we change this policy, we update the date at the top of this page.' },
      ],
    },
    {
      title: '14. Contact',
      blocks: [
        { t: 'p', text: 'Questions or requests about your privacy: Arthur Rios, developer of Nituva.' },
        { t: 'p', text: `Email: ${CONTACT_EMAIL}` },
      ],
    },
  ],
};

const pt: Policy = {
  title: 'Política de privacidade do Nituva',
  updated: '11 de dezembro de 2026',
  draft: DRAFT,
  sections: [
    {
      title: '1. Introdução',
      blocks: [
        { t: 'p', text: 'O Nituva (antes Finova) é um app de finanças pessoais para iPhone, iPad e Android. Esta política explica quais informações o app usa, onde elas ficam, quem as recebe e o que você pode fazer.' },
        { t: 'p', text: 'Em resumo: seus dados financeiros ficam no seu aparelho. Não enviamos esses dados para servidores nossos, porque não temos servidores para eles, e nunca os vendemos. Para entrar na conta, enviar notificações, mostrar anúncios e buscar cotações de moedas, o app usa alguns serviços de fora, listados abaixo.' },
      ],
    },
    {
      title: '2. Informações que ficam no seu aparelho',
      blocks: [
        { t: 'p', text: 'Estas informações ficam guardadas só no armazenamento privado do app, no seu aparelho:' },
        { t: 'ul', items: [
          'Lançamentos: entradas e gastos, com valores, descrições, datas, categorias e observações',
          'Orçamentos: limites do mês, alocações, etiquetas e suas próprias categorias',
          'Cartões e faturas: nome do cartão, os quatro últimos dígitos que você digita, dias de fechamento e vencimento, limites e faturas',
          'Parcelas, lançamentos que se repetem e carteiras, inclusive lançamentos em outras moedas',
          'Arquivos importados: quando você importa uma fatura, o app lê o arquivo no seu aparelho. O conteúdo do arquivo não é enviado para lugar nenhum',
          'Sua foto de perfil, a moeda e os ajustes do app',
          'Face ID, Touch ID ou desbloqueio por digital e rosto do Android: só a opção ligada ou desligada. Quem confere seu rosto ou dedo é o sistema do telefone; o app nunca recebe esses dados',
        ] },
        { t: 'p', text: 'No iPhone e no iPad, se você usa o Backup do iCloud ou faz backup no computador, o iOS pode incluir os dados do app nesse backup, conforme as regras da Apple. No Android, os dados do app não entram no backup do Google. O app ainda não tem sincronização na nuvem.' },
      ],
    },
    {
      title: '3. Informações que saem do seu aparelho',
      blocks: [
        { t: 'h3', text: 'Sua conta' },
        { t: 'p', text: 'Para criar sua conta e entrar nela, o app usa o Firebase Authentication (Google). Ele recebe seu e-mail, seu nome e um identificador de usuário. Se você escolher Entrar com Google ou Entrar com a Apple, esse serviço também participa do login. Entrar com a Apple, só no iPhone e no iPad, pode esconder seu e-mail real.' },
        { t: 'h3', text: 'Notificações' },
        { t: 'p', text: 'No iPhone e no iPad, para enviar avisos, como novidades sobre atualizações do app, o app registra seu aparelho no Firebase Cloud Messaging (Google), que gera um código de notificação. O app de Android não usa esse serviço. Nos dois, os lembretes de contas e faturas são criados no seu aparelho.' },
        { t: 'h3', text: 'Ajustes remotos' },
        { t: 'p', text: 'O app usa o Firebase Remote Config (Google) para ligar ou desligar alguns recursos, por exemplo os anúncios. Para isso, o Google recebe informações básicas do app e do aparelho, como a versão do app.' },
        { t: 'h3', text: 'Anúncios' },
        { t: 'p', text: 'O app mostra anúncios do Google AdMob. Onde a lei exige, o app primeiro pede seu consentimento no formulário do Google. No iPhone e no iPad, o iOS depois pergunta se o app pode rastrear você. Se você não permitir, os anúncios não são personalizados. No Android, os anúncios nunca são personalizados, e o app liga o processamento restrito de dados do Google, que limita como o Google usa os dados para anúncios. O AdMob pode coletar identificadores do aparelho, seu endereço IP e como você interage com os anúncios, conforme a [política de privacidade do Google](https://policies.google.com/privacy). O Google explica como usa esses dados em [Como o Google usa informações de sites ou apps que usam nossos serviços](https://policies.google.com/technologies/partner-sites). Os anúncios nunca recebem seus dados financeiros.' },
        { t: 'h3', text: 'Cotações de moedas' },
        { t: 'p', text: 'Quando você usa outra moeda, o app busca cotações no Frankfurter (api.frankfurter.dev) e na AwesomeAPI (economia.awesomeapi.com.br). O pedido leva só os códigos das moedas e as datas. Como qualquer site, esses serviços podem ver seu endereço IP.' },
        { t: 'h3', text: 'Versão do app' },
        { t: 'p', text: 'No iPhone e no iPad, o app pergunta à App Store da Apple se existe uma versão mais nova. No Android, ele pergunta ao Google Play, que recebe informações básicas sobre o app e o aparelho.' },
      ],
    },
    {
      title: '4. Como usamos as informações',
      blocks: [
        { t: 'ul', items: [
          'Para criar sua conta, fazer seu login e manter seus dados separados de outras contas no mesmo aparelho',
          'Para enviar as notificações que você aceitou receber',
          'Para mostrar anúncios, seguindo suas escolhas de consentimento e rastreamento',
          'Para responder quando você fala com a gente',
          'Para cumprir a lei',
        ] },
        { t: 'p', text: 'Não usamos seus dados financeiros para anúncios, perfis ou qualquer outro fim fora do app, porque eles não saem do seu aparelho.' },
      ],
    },
    {
      title: '5. Compartilhamento',
      blocks: [
        // NEEDS LAWYER REVIEW (2026-12-11): narrowed to financial data on Arthur's call; AdMob still gets device data (section 3).
        { t: 'p', text: 'Nunca vendemos nem alugamos seus dados financeiros. Só estes serviços recebem as informações descritas na seção 3:' },
        { t: 'ul', items: [
          'Google: Firebase Authentication, Firebase Cloud Messaging, Firebase Remote Config, Google AdMob, Login com Google e Google Play (atualizações do app no Android)',
          'Apple: Entrar com a Apple e App Store',
          'Frankfurter e AwesomeAPI: cotações de moedas',
        ] },
        { t: 'p', text: 'Cada serviço trata os dados conforme a própria política de privacidade. Só usamos serviços que protegem seus dados da mesma forma que esta política, ou melhor. Alguns tratam dados fora do Brasil, inclusive nos Estados Unidos. Também podemos compartilhar informações se a lei, uma ordem judicial ou uma autoridade pública exigir.' },
      ],
    },
    {
      title: '6. Segurança',
      blocks: [
        { t: 'p', text: 'Seus dados ficam no armazenamento privado do app, que outros apps não conseguem ler. No iPhone e no iPad, o iOS protege esse armazenamento com o código do seu aparelho. Você também pode travar o app com Face ID ou Touch ID, ou, no Android, com o desbloqueio por digital ou rosto. O app se conecta aos serviços acima por conexões criptografadas (HTTPS). Nenhum sistema é totalmente seguro, então recomendamos um código ou bloqueio de tela forte no aparelho.' },
      ],
    },
    {
      title: '7. Por quanto tempo guardamos e como apagar',
      blocks: [
        { t: 'p', text: 'Os dados no seu aparelho ficam lá até você apagá-los, excluir sua conta ou apagar o app.' },
        { t: 'p', text: 'Você pode excluir sua conta nos Ajustes do app, ou seguindo os passos em /delete-account. Isso apaga sua conta de login. Depois, naquele aparelho, apaga seus lançamentos, orçamentos, foto de perfil e ajustes. Outros dados, como cartões, faturas, alocações e carteiras, ficam no aparelho até você apagar o app. Google e Apple guardam registros de login, notificações e anúncios conforme as próprias políticas.' },
      ],
    },
    {
      title: '8. Suas escolhas',
      blocks: [
        { t: 'ul', items: [
          'Consentimento de anúncios: abra os Ajustes do app e escolha Opções de privacidade (aparece onde a lei exige)',
          'Rastreamento no iPhone e no iPad: Ajustes do iOS, depois Privacidade e Segurança, depois Rastreamento',
          'Notificações: Ajustes do iOS, depois Notificações, depois Nituva; no Android, Configurações, depois Apps, depois Nituva, depois Notificações',
          'Sua conta: saia da conta ou exclua a conta quando quiser',
        ] },
      ],
    },
    {
      title: '9. Seus direitos no Brasil (LGPD)',
      blocks: [
        { t: 'p', text: 'A Lei Geral de Proteção de Dados (Lei 13.709/2018) garante a você o direito de: confirmar se tratamos seus dados; acessá-los; corrigi-los; pedir anonimização, bloqueio ou exclusão; levá-los para outro fornecedor; saber com quem os compartilhamos; e retirar seu consentimento. A maior parte dos seus dados fica só no seu aparelho, onde você mesmo controla. Para o restante, escreva para o e-mail abaixo. Você também pode reclamar na ANPD (Autoridade Nacional de Proteção de Dados).' },
      ],
    },
    {
      title: '10. Califórnia',
      blocks: [
        // NEEDS LAWYER REVIEW (2026-12-11): narrowed to financial data on Arthur's call; AdMob still gets device data (section 3).
        { t: 'p', text: 'Nunca vendemos seus dados financeiros. Não compartilhamos informações pessoais com terceiros para o marketing direto deles. Quem mora na Califórnia pode pedir, uma vez por ano e sem custo, informações sobre esse tipo de compartilhamento, conforme a Seção 1798.83 do Código Civil da Califórnia.' },
      ],
    },
    {
      title: '11. Crianças',
      blocks: [
        { t: 'p', text: 'O Nituva não é feito para menores de 13 anos, e não coletamos de propósito informações deles. Se você acha que uma criança com menos de 13 anos nos passou informações, escreva para a gente e vamos apagá-las.' },
      ],
    },
    {
      title: '12. Do Not Track',
      blocks: [
        { t: 'p', text: 'Não existe um padrão comum para os sinais de Do Not Track (não rastrear), então o app não responde a eles. No iPhone e no iPad, o rastreamento para anúncios é controlado pelo ajuste de rastreamento do iOS, na seção 8. No Android, os anúncios nunca são personalizados, como diz a seção 3.' },
      ],
    },
    {
      title: '13. Mudanças nesta política',
      blocks: [
        { t: 'p', text: 'Quando mudarmos esta política, vamos atualizar a data no topo desta página.' },
      ],
    },
    {
      title: '14. Contato',
      blocks: [
        { t: 'p', text: 'Dúvidas ou pedidos sobre sua privacidade: Arthur Rios, desenvolvedor do Nituva.' },
        { t: 'p', text: `E-mail: ${CONTACT_EMAIL}` },
      ],
    },
  ],
};

export const POLICY: Record<'pt' | 'en', Policy> = { pt, en };

// The opt-in bank accuracy count: hidden until BANK_COUNT_LIVE is true (see lib/dataSafety.ts).
if (BANK_COUNT_LIVE) {
  for (const l of ['pt', 'en'] as const) {
    const s3 = POLICY[l].sections[2];
    const at = s3.blocks.length - 2; // before "App version"
    s3.blocks.splice(at, 0, { t: 'h3', text: BANK_COUNT_POLICY[l].h }, { t: 'p', text: BANK_COUNT_POLICY[l].p });
  }
}

// ─── SYNC VERSION (2.0), DRAFT, NEEDS ARTHUR + LAWYER REVIEW ─────────────────────────────────────────────────────
// Written 2026-12-11 from release/v2.0.0 (c91b487d). Facts checked in code:
//  - Sync is optional. iPhone/iPad: iCloud (CloudKit private database, one zone per Nituva login) and/or
//    Google Drive; both at once allowed (SyncController keeps a list of places). Android: Google Drive only.
//  - Drive access scope is drive.appdata on iOS (DriveRESTClient) and Android (GoogleDriveAuth): an app-only folder.
//  - Tables synced (DatabaseSyncStore.applyOrder): cards, statements, wallets, categories, budgets, currency
//    budgets, allocations, transactions, wallet entries, plus a few settings (SyncedSettings). The profile photo
//    is NOT synced.
//  - Disconnecting a cloud keeps the copy there (cloudSync.disconnect.message).
//  - Joining a cloud that already has data keeps a backup of the device first (cloudSync.join.message).
//  - No Nituva Plus check exists in the sync code yet, so this text does not mention Plus.
//  - Legal basis for sync: consent (LGPD art. 7 I), Arthur's choice 2026-12-11.
//  - Sync is off by default (isEnabled reads debug.cloudSync.enabled, false when unset). Menu names differ per
//    platform (iOS row "iCloud Sync", screen "Sync"; Android "Sync"), so the text says "the app's sync settings".
// NEEDS LAWYER REVIEW: withdrawing consent (disconnecting) keeps the cloud copy until the user deletes it.
//    Is that OK under LGPD art. 8 §5 / art. 18 IX? (Also in the side note privacy-sync-version-for-lawyer.md.)
// RELEASE BLOCKER (app, not policy): on release/v2.0.0 sync runs only for test logins or one opted-in real login
//    (SyncController.syncAccount; Android subtitle "test logins only"). Open it to real users before 2.0.
// BLOCKER: "deleting the account deletes the cloud copy" is NOT built on release/v2.0.0 (deleteSpace() runs only
// from the debug wipe-cloud command). Session account-delete-also-dele is building it. Do not publish before it merges.
// LGPD additions (legal bases, refusal of consent, objection, international transfer, contact channel) follow the
// 2026-12-11 law-check note; each needs the lawyer's yes. Children's age (13 vs Brazil's 12 + ECA Digital) is left
// as is: Arthur and the lawyer decide.
// 'off': live policy unchanged. 'preview': sync text with the "Draft" banner (for the lawyer, never deploy).
// 'live': sync text, no banner (only after the lawyer's yes, the account-delete fix and a real date in SYNC_PATCH).
const SYNC_POLICY_MODE = 'off' as 'off' | 'preview' | 'live';

type Patch = { updated: string; sections: Record<number, Block[]> };
const SYNC_PATCH: Record<'pt' | 'en', Patch> = {
  en: {
    updated: 'DATE AT PUBLISH',
    sections: {
      0: [
        { t: 'p', text: 'Nituva (formerly Finova) is a personal finance app for iPhone, iPad and Android. This policy explains what information the app handles, where it is kept, who receives it and what you can do about it.' },
        { t: 'p', text: 'In short: your financial data stays on your device. Nituva has no server for it, and we never sell it. If you turn on sync, the app also keeps a copy in your own iCloud or Google Drive, which Nituva cannot access. To sign in, send notifications, show ads and look up exchange rates, the app uses a few outside services, listed below.' },
      ],
      1: [
        { t: 'p', text: 'This information is stored in the app’s private storage on your device. It leaves the device only if you turn on sync (section 3):' },
        { t: 'ul', items: [
          'Entries: income and spending, with amounts, descriptions, dates, categories and notes',
          'Budgets: monthly limits, allocations, tags and your own categories',
          'Cards and statements: card names, the last four digits you type, closing and due days, limits and statements',
          'Installments, repeating entries and wallets, including entries in other currencies',
          'Imported files: when you import a statement, the app reads the file on your device. The file itself is never sent anywhere, and sync does not copy it',
          'Your profile photo, currency and app settings. Sync does not copy your profile photo',
          'Face ID, Touch ID or Android fingerprint and face unlock: only the on/off setting. The phone’s system checks your face or finger; the app never receives that data',
        ] },
        { t: 'p', text: 'On iPhone and iPad, if you use iCloud Backup or a computer backup, iOS can include the app’s data in that backup, under Apple’s terms. On Android, the app’s data is not included in Google’s device backup.' },
      ],
      2: [
        { t: 'h3', text: 'Sync (optional)' },
        { t: 'p', text: 'Sync is off until you turn it on. When it is on, the app keeps a copy of your entries, budgets, categories, cards, statements, wallets and some app settings in your own storage, so your other devices show the same data. On iPhone and iPad you can use iCloud (Apple), Google Drive, or both. On Android you can use Google Drive.' },
        { t: 'p', text: 'In iCloud, the copy is in the private CloudKit database of your Apple ID. In Google Drive, it is in a hidden folder that only the Nituva app can open (Google’s drive.appdata access); the app cannot see your other files. Apple or Google stores the copy under their own terms. Nituva runs no server for this data and has no access to the copy.' },
        { t: 'p', text: 'The copy is linked to your Nituva account, so two Nituva accounts that use the same Apple ID or Google account keep separate copies. Your Apple ID or Google account is used only to store the copy.' },
      ],
      3: [
        { t: 'ul', items: [
          'To create your account, sign you in and keep your data apart from other accounts on the same device',
          'To keep your devices in step, only if you turn on sync',
          'To send notifications you agreed to receive',
          'To show ads, following the choices you made about consent and tracking',
          'To answer you when you write to us',
          'To obey the law',
        ] },
        { t: 'p', text: 'We do not use your financial data for ads, profiles or any purpose outside the app. It stays on your device, and with sync, in your own cloud storage, where Nituva cannot read it.' },
      ],
      4: [
        { t: 'p', text: 'We never sell or rent your financial data. Only these services receive the information described in section 3:' },
        { t: 'ul', items: [
          'Google: Firebase Authentication, Firebase Cloud Messaging, Firebase Remote Config, Google AdMob, Google Sign-In, Google Play (app updates on Android), and Google Drive if you turn on sync with it',
          'Apple: Sign in with Apple, the App Store, and iCloud if you turn on sync with it',
          'Frankfurter and AwesomeAPI: exchange rates',
        ] },
        { t: 'p', text: 'Each of these services processes data under its own privacy policy. We use only services that protect your data in the same way as this policy, or better. Some of them, including iCloud and Google Drive, process and store data outside your country, including in the United States. We can also share information if the law, a court order or a public authority requires it.' },
      ],
      5: [
        { t: 'p', text: 'Your data is kept in the app’s private storage, which other apps cannot read. On iPhone and iPad, iOS protects it with your device passcode. You can also lock the app with Face ID or Touch ID, or on Android with fingerprint or face unlock. The app connects to the services above, including iCloud and Google Drive, over encrypted connections (HTTPS). The sync copy is protected by your Apple ID or Google account, so use a strong password and two-step sign-in there. No system is completely secure, so we also recommend a strong passcode or screen lock on your device.' },
      ],
      6: [
        { t: 'p', text: 'Data on your device stays there until you delete it, delete your account or delete the app. A sync copy stays in your iCloud or Google Drive until you delete it or delete your Nituva account.' },
        { t: 'p', text: 'You can delete your account in the app’s Settings, or by following the steps at /delete-account. This deletes your sign-in account and the sync copy in your iCloud and Google Drive. Then, on that device, it deletes your entries, budgets, profile photo and settings. Other data, such as cards, statements, allocations and wallets, stays on the device until you delete the app. Google and Apple keep sign-in, notification and ad records under their own policies.' },
        { t: 'p', text: 'Turning sync off or disconnecting a cloud does not delete the copy there. You can delete it yourself in your iCloud or Google Drive storage settings.' },
      ],
      7: [
        { t: 'ul', items: [
          'Sync: in the app’s sync settings, connect or disconnect iCloud and Google Drive at any time',
          'Ad consent: open Settings in the app and choose Privacy choices (shown where the law requires it)',
          'Tracking on iPhone and iPad: iOS Settings, then Privacy & Security, then Tracking',
          'Notifications: iOS Settings, then Notifications, then Nituva; on Android, Settings, then Apps, then Nituva, then Notifications',
          'Your account: sign out or delete your account at any time',
        ] },
      ],
      8: [
        { t: 'p', text: 'If you are in Brazil, the Lei Geral de Proteção de Dados (Law 13.709/2018) gives you the right to: confirm whether we process your data; access it; correct it; have it anonymized, blocked or deleted; move it to another provider; know who we share it with; know that you can refuse consent and what happens if you do; withdraw your consent; and object to processing that is not based on consent.' },
        { t: 'p', text: 'Why we process data (legal bases): your account and exchange rates are needed to provide the app you asked for (performance of a contract); sync, notifications and personalized ads rely on your consent; non-personalized ads rely on our legitimate interest in funding the free plan; and we keep some records when the law requires it. If you refuse ad tracking, you still see ads, but they are not personalized. If you refuse notifications, the app works the same, without those notices. Sync stays off unless you turn it on, and you can withdraw that consent at any time by disconnecting each cloud in the app’s sync settings. Withdrawing consent does not delete the copy already in your cloud; section 7 explains how to delete it.' },
        { t: 'p', text: 'Some services in section 5 store data outside Brazil, including in the United States. This transfer is needed to provide sign-in and the other services you use, and with your consent, sync if you turn it on. These companies commit to protect the data.' },
        { t: 'p', text: 'Most of your data is only on your device or in your own cloud storage, where you control it directly. For the rest, write to us at the email in section 14, which is also our channel for data protection requests. You can also complain to the ANPD (Autoridade Nacional de Proteção de Dados).' },
      ],
    },
  },
  pt: {
    updated: 'DATA NA PUBLICAÇÃO',
    sections: {
      0: [
        { t: 'p', text: 'O Nituva (antes Finova) é um app de finanças pessoais para iPhone, iPad e Android. Esta política explica quais informações o app usa, onde elas ficam, quem as recebe e o que você pode fazer.' },
        { t: 'p', text: 'Em resumo: seus dados financeiros ficam no seu aparelho. O Nituva não tem servidor para eles, e nunca os vendemos. Se você ligar a sincronização, o app também guarda uma cópia no seu próprio iCloud ou Google Drive, que o Nituva não consegue acessar. Para entrar na conta, enviar notificações, mostrar anúncios e buscar cotações de moedas, o app usa alguns serviços de fora, listados abaixo.' },
      ],
      1: [
        { t: 'p', text: 'Estas informações ficam guardadas no armazenamento privado do app, no seu aparelho. Elas só saem do aparelho se você ligar a sincronização (seção 3):' },
        { t: 'ul', items: [
          'Lançamentos: entradas e gastos, com valores, descrições, datas, categorias e observações',
          'Orçamentos: limites do mês, alocações, etiquetas e suas próprias categorias',
          'Cartões e faturas: nome do cartão, os quatro últimos dígitos que você digita, dias de fechamento e vencimento, limites e faturas',
          'Parcelas, lançamentos que se repetem e carteiras, inclusive lançamentos em outras moedas',
          'Arquivos importados: quando você importa uma fatura ou um extrato, o app lê o arquivo no seu aparelho. O arquivo nunca é enviado para lugar nenhum, e a sincronização não copia o arquivo',
          'Sua foto de perfil, a moeda e os ajustes do app. A sincronização não copia sua foto de perfil',
          'Face ID, Touch ID ou desbloqueio por digital e rosto do Android: só a opção ligada ou desligada. Quem confere seu rosto ou dedo é o sistema do telefone; o app nunca recebe esses dados',
        ] },
        { t: 'p', text: 'No iPhone e no iPad, se você usa o Backup do iCloud ou faz backup no computador, o iOS pode incluir os dados do app nesse backup, conforme as regras da Apple. No Android, os dados do app não entram no backup do Google.' },
      ],
      2: [
        { t: 'h3', text: 'Sincronização (opcional)' },
        { t: 'p', text: 'A sincronização fica desligada até você ligar. Com ela ligada, o app guarda uma cópia dos seus lançamentos, orçamentos, categorias, cartões, faturas, carteiras e alguns ajustes do app no seu próprio armazenamento, para seus outros aparelhos mostrarem os mesmos dados. No iPhone e no iPad você pode usar o iCloud (Apple), o Google Drive, ou os dois. No Android você pode usar o Google Drive.' },
        { t: 'p', text: 'No iCloud, a cópia fica no banco de dados privado do CloudKit do seu Apple ID. No Google Drive, ela fica numa pasta oculta que só o app Nituva consegue abrir (acesso drive.appdata do Google); o app não vê seus outros arquivos. A Apple ou o Google guarda a cópia conforme os próprios termos. O Nituva não tem servidor para esses dados e não tem acesso à cópia.' },
        { t: 'p', text: 'A cópia é ligada à sua conta do Nituva, então duas contas do Nituva que usam o mesmo Apple ID ou a mesma conta Google têm cópias separadas. Seu Apple ID ou sua conta Google serve só para guardar a cópia.' },
      ],
      3: [
        { t: 'ul', items: [
          'Para criar sua conta, fazer seu login e manter seus dados separados de outras contas no mesmo aparelho',
          'Para manter seus aparelhos com os mesmos dados, só se você ligar a sincronização',
          'Para enviar as notificações que você aceitou receber',
          'Para mostrar anúncios, seguindo suas escolhas de consentimento e rastreamento',
          'Para responder quando você fala com a gente',
          'Para cumprir a lei',
        ] },
        { t: 'p', text: 'Não usamos seus dados financeiros para anúncios, perfis ou qualquer outro fim fora do app. Eles ficam no seu aparelho e, com a sincronização, no seu próprio armazenamento na nuvem, onde o Nituva não consegue ler.' },
      ],
      4: [
        { t: 'p', text: 'Nunca vendemos nem alugamos seus dados financeiros. Só estes serviços recebem as informações descritas na seção 3:' },
        { t: 'ul', items: [
          'Google: Firebase Authentication, Firebase Cloud Messaging, Firebase Remote Config, Google AdMob, Login com Google, Google Play (atualizações do app no Android) e Google Drive, se você ligar a sincronização com ele',
          'Apple: Entrar com a Apple, App Store e iCloud, se você ligar a sincronização com ele',
          'Frankfurter e AwesomeAPI: cotações de moedas',
        ] },
        { t: 'p', text: 'Cada serviço trata os dados conforme a própria política de privacidade. Só usamos serviços que protegem seus dados da mesma forma que esta política, ou melhor. Alguns, inclusive o iCloud e o Google Drive, tratam e guardam dados fora do Brasil, inclusive nos Estados Unidos. Também podemos compartilhar informações se a lei, uma ordem judicial ou uma autoridade pública exigir.' },
      ],
      5: [
        { t: 'p', text: 'Seus dados ficam no armazenamento privado do app, que outros apps não conseguem ler. No iPhone e no iPad, o iOS protege esse armazenamento com o código do seu aparelho. Você também pode travar o app com Face ID ou Touch ID, ou, no Android, com o desbloqueio por digital ou rosto. O app se conecta aos serviços acima, inclusive o iCloud e o Google Drive, por conexões criptografadas (HTTPS). A cópia da sincronização é protegida pelo seu Apple ID ou pela sua conta Google, então use uma senha forte e a verificação em duas etapas nelas. Nenhum sistema é totalmente seguro, então também recomendamos um código ou bloqueio de tela forte no aparelho.' },
      ],
      6: [
        { t: 'p', text: 'Os dados no seu aparelho ficam lá até você apagá-los, excluir sua conta ou apagar o app. A cópia da sincronização fica no seu iCloud ou Google Drive até você apagá-la ou excluir sua conta do Nituva.' },
        { t: 'p', text: 'Você pode excluir sua conta nos Ajustes do app, ou seguindo os passos em /delete-account. Isso apaga sua conta de login e a cópia da sincronização no seu iCloud e no seu Google Drive. Depois, naquele aparelho, apaga seus lançamentos, orçamentos, foto de perfil e ajustes. Outros dados, como cartões, faturas, alocações e carteiras, ficam no aparelho até você apagar o app. Google e Apple guardam registros de login, notificações e anúncios conforme as próprias políticas.' },
        { t: 'p', text: 'Desligar a sincronização ou desconectar uma nuvem não apaga a cópia que está lá. Você mesmo pode apagar a cópia nos ajustes de armazenamento do iCloud ou do Google Drive.' },
      ],
      7: [
        { t: 'ul', items: [
          'Sincronização: nos ajustes de sincronização do app, conecte ou desconecte o iCloud e o Google Drive quando quiser',
          'Consentimento de anúncios: abra os Ajustes do app e escolha Opções de privacidade (aparece onde a lei exige)',
          'Rastreamento no iPhone e no iPad: Ajustes do iOS, depois Privacidade e Segurança, depois Rastreamento',
          'Notificações: Ajustes do iOS, depois Notificações, depois Nituva; no Android, Configurações, depois Apps, depois Nituva, depois Notificações',
          'Sua conta: saia da conta ou exclua a conta quando quiser',
        ] },
      ],
      8: [
        { t: 'p', text: 'A Lei Geral de Proteção de Dados (Lei 13.709/2018) garante a você o direito de: confirmar se tratamos seus dados; acessá-los; corrigi-los; pedir anonimização, bloqueio ou exclusão; levá-los para outro fornecedor; saber com quem os compartilhamos; saber que pode negar o consentimento e o que acontece se negar; retirar seu consentimento; e se opor a um tratamento que não dependa do seu consentimento.' },
        { t: 'p', text: 'Por que tratamos os dados (bases legais): sua conta e as cotações de moedas são necessárias para entregar o app que você pediu (execução de contrato); a sincronização, as notificações e os anúncios personalizados dependem do seu consentimento; os anúncios não personalizados se baseiam no nosso legítimo interesse em manter o plano grátis; e guardamos alguns registros quando a lei exige. Se você negar o rastreamento, continua vendo anúncios, mas não personalizados. Se você negar as notificações, o app funciona igual, sem esses avisos. A sincronização fica desligada até você ligar, e você pode retirar esse consentimento quando quiser, desconectando cada nuvem nos ajustes de sincronização do app. Retirar o consentimento não apaga a cópia que já está na sua nuvem; a seção 7 explica como apagar.' },
        { t: 'p', text: 'Alguns serviços da seção 5 guardam dados fora do Brasil, inclusive nos Estados Unidos. Essa transferência é necessária para entregar o login e os outros serviços que você usa e, com o seu consentimento, a sincronização, se você ligar. Essas empresas se comprometem a proteger os dados.' },
        { t: 'p', text: 'A maior parte dos seus dados fica só no seu aparelho ou no seu próprio armazenamento na nuvem, onde você mesmo controla. Para o restante, escreva para o e-mail da seção 14, que também é nosso canal para pedidos sobre proteção de dados. Você também pode reclamar na ANPD (Autoridade Nacional de Proteção de Dados).' },
      ],
    },
  },
};

// Applies the sync version in place. Section 3 (index 2) gets the sync blocks first; the others are replaced.
if (SYNC_POLICY_MODE !== 'off') {
  for (const l of ['pt', 'en'] as const) {
    const P = POLICY[l]; const patch = SYNC_PATCH[l];
    if (SYNC_POLICY_MODE === 'live' && /PUBLISH|PUBLICAÇÃO/.test(patch.updated)) throw new Error('privacy: set the real date in SYNC_PATCH before going live');
    P.updated = patch.updated; P.draft = SYNC_POLICY_MODE === 'preview';
    for (const [k, blocks] of Object.entries(patch.sections)) {
      const i = Number(k);
      P.sections[i].blocks = i === 2 ? [...blocks, ...P.sections[i].blocks] : blocks;
    }
  }
}
