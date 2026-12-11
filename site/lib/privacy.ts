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

export const CONTACT_EMAIL = 'arthur.rios007@gmail.com';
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
        // NEEDS LAWYER REVIEW (2026-12-10): "do not sell" claim; AdMob ads may count as sale/sharing under US state laws.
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
        // NEEDS LAWYER REVIEW (2026-12-10): "do not sell" claim; AdMob ads may count as sale/sharing under US state laws.
        { t: 'p', text: 'We do not sell or rent your information. Only these services receive the information described in section 3:' },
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
        // NEEDS LAWYER REVIEW (2026-12-10): "do not sell" claim; AdMob ads may count as sale/sharing under US state laws.
        { t: 'p', text: 'We do not sell personal information and do not share it with third parties for their own direct marketing. If you live in California, you can ask us once a year, free of charge, for information about such sharing under Civil Code Section 1798.83.' },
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
        // NEEDS LAWYER REVIEW (2026-12-10): "do not sell" claim; AdMob ads may count as sale/sharing under US state laws.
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
        // NEEDS LAWYER REVIEW (2026-12-10): "do not sell" claim; AdMob ads may count as sale/sharing under US state laws.
        { t: 'p', text: 'Não vendemos nem alugamos suas informações. Só estes serviços recebem as informações descritas na seção 3:' },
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
        // NEEDS LAWYER REVIEW (2026-12-10): "do not sell" claim; AdMob ads may count as sale/sharing under US state laws.
        { t: 'p', text: 'Não vendemos informações pessoais e não as compartilhamos com terceiros para o marketing direto deles. Quem mora na Califórnia pode pedir, uma vez por ano e sem custo, informações sobre esse tipo de compartilhamento, conforme a Seção 1798.83 do Código Civil da Califórnia.' },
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

// DRAFT (2026-12-10), NEEDS ARTHUR + LAWYER REVIEW: sync ships in 2.0 with Nituva Plus.
// Facts from the coordinator (feature/cloud-sync): optional, off by default, Plus only; the copy is in the user's
// own iCloud (CloudKit private database) or Google Drive (app folder, drive.appdata), one place at a time; no
// Nituva server; identity = Nituva login (Firebase uid), the Apple ID / Google account is storage only; a
// "Plus until <date>" record may sit in the user's Drive space; turning sync off or ending Plus deletes nothing.
// Arthur chose 2026-12-11: deleting the Nituva account MUST delete the sync copy (CloudKit zone / Drive space).
// Not built yet on feature/cloud-sync df288930 (deleteSpace() runs only in the debug "wipe-cloud" command).
// Lines this touches but that are NOT changed here (the lawyer must review them with this text):
// section 1 ("stays on your device"), 2 ("stored only" + "no cloud sync yet"), 4 ("does not leave your device"),
// 5 (Apple iCloud and Google Drive are not in the list), 6 (security of the cloud copy), 7 (the cloud copy is not
// deleted with the account or the app), 8 (turning sync off), 9 (LGPD: where the copy is and who processes it).
export const SYNC_POLICY_DRAFT: Record<'pt' | 'en', Block[]> = {
  en: [
    { t: 'h3', text: 'Sync with Nituva Plus (draft)' },
    { t: 'p', text: 'Sync is optional. It is part of Nituva Plus, the app’s subscription, and it stays off until you turn it on.' },
    { t: 'p', text: 'When sync is on, the app keeps a copy of your data in your own storage: your iCloud (Apple), in the private CloudKit database of your Apple ID, or your Google Drive, in a folder that only the app can use (Google’s drive.appdata access). The copy is in one of these places at a time. Nituva runs no server for this data and cannot read the copy there.' },
    { t: 'p', text: 'Sync is linked to your Nituva account (your Firebase user ID). Your Apple ID or Google account is used only to store the copy. The app’s Sync settings show which account is used.' },
    { t: 'p', text: 'So that Nituva Plus works on both iPhone and Android, the app can keep a small record in your Google Drive space that says your Plus plan is active until a date.' },
    { t: 'p', text: 'Turning sync off or ending Nituva Plus does not delete the copy in your iCloud or Google Drive. You can delete it yourself.' },
    { t: 'p', text: 'Deleting your Nituva account also deletes the sync copy in your iCloud or Google Drive.' },
  ],
  pt: [
    { t: 'h3', text: 'Sincronização com o Nituva Plus (rascunho)' },
    { t: 'p', text: 'A sincronização é opcional. Ela faz parte do Nituva Plus, a assinatura do app, e fica desligada até você ligar.' },
    { t: 'p', text: 'Com a sincronização ligada, o app guarda uma cópia dos seus dados no seu próprio armazenamento: o seu iCloud (Apple), no banco de dados privado do CloudKit do seu Apple ID, ou o seu Google Drive, numa pasta que só o app pode usar (acesso drive.appdata do Google). A cópia fica em um desses lugares por vez. O Nituva não tem servidor para esses dados e não consegue ler a cópia lá.' },
    { t: 'p', text: 'A sincronização é ligada à sua conta do Nituva (o seu identificador no Firebase). O seu Apple ID ou a sua conta Google serve só para guardar a cópia. Os ajustes de sincronização do app mostram qual conta é usada.' },
    { t: 'p', text: 'Para o Nituva Plus funcionar no iPhone e no Android, o app pode guardar um pequeno registro no espaço do seu Google Drive, dizendo até que data o seu plano Plus está ativo.' },
    { t: 'p', text: 'Desligar a sincronização ou encerrar o Nituva Plus não apaga a cópia no seu iCloud ou Google Drive. Você pode apagar essa cópia quando quiser.' },
    { t: 'p', text: 'Excluir a sua conta do Nituva também apaga a cópia da sincronização no seu iCloud ou Google Drive.' },
  ],
};
// Off by default: section 2 still says the app has no cloud sync. Set to true to read the draft in place.
const SHOW_SYNC_POLICY_DRAFT = false;
if (SHOW_SYNC_POLICY_DRAFT) {
  for (const l of ['pt', 'en'] as const) POLICY[l].sections[2].blocks.push(...SYNC_POLICY_DRAFT[l]);
}
