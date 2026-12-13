/**
 * The Nituva privacy policy, in English and Portuguese. Served at /privacy (root, Portuguese),
 * /pt/privacy and /en/privacy: the apps, Google Play and Google sign-in link there.
 *
 * 2.0 version, written 2026-12-13 from the code (Arthur: "correct the privacy policy copy"). Not deployed:
 * the deploy waits for Arthur's yes. The lawyer review is still open (see the NEEDS LAWYER REVIEW notes).
 *
 * Facts checked in release/v2.0.0-testers (8ae1f684) unless a line says otherwise:
 *  - Podfile: Firebase Auth, Firebase Messaging, Firebase Remote Config, Google Mobile Ads, Google Sign-In.
 *    No Firestore, Storage, Analytics or Crashlytics, and no other analytics SDK. Sign in with Apple in
 *    AuthenticationManager. Android: Firebase Auth + Remote Config, AdMob + UMP, Credential Manager,
 *    play-services-auth (Drive permission), Play Billing. Android sends npa=1 and gad_rdp=1; iOS does not send RDP.
 *  - Network hosts in the app code: googleapis.com (Drive), api.frankfurter.dev, economia.awesomeapi.com.br,
 *    itunes.apple.com (version check), plus the store and Firebase SDKs.
 *  - Sync (optional, off until turned on): iPhone/iPad → iCloud (CloudKit private database of
 *    iCloud.com.arthurrios.FinanceApp.sync, one zone per Nituva login, row data in CKRecord.encryptedValues)
 *    and/or Google Drive. Android → Google Drive. Drive scope drive.appdata on both (DriveRESTClient,
 *    GoogleDriveAuth): hidden app folder, the app cannot see other files. Drive files are plain JSON (no app
 *    encryption), so the text does not claim encryption for Drive.
 *  - Synced tables (DatabaseSyncStore.applyOrder): cards, statements, wallets, categories, budgets, currency
 *    budgets, allocations, transactions, wallet entries; settings: balance offset and history start
 *    (SyncedSettings); plus a "Plus until" date (EntitlementPolicy.syncSpacePlusUntilToWrite). NOT synced:
 *    profile photo, tags, imported files.
 *  - Purchases: StoreKit 2 / Play Billing. No appAccountToken or obfuscated account id is sent. Plus hides ads
 *    (EntitlementPolicy.hidesAds). Founders: Remote Config founder_cutoff / founder_uids, compared on the device.
 *  - Account delete (merged f0f6b3af): Firebase delete → cloud copy erase (iCloud zone + Drive files of that
 *    uid only) → local data. A failed erase shows "Try again" / "Delete it myself" and retries at next launch.
 *    Local data: Android deletes the whole account database, photo, settings, tags and notice history
 *    (AppContainer.clearLocalData). iOS deletes only transactions, budgets, profile photo and settings
 *    (SettingsViewModel.clearCurrentUserDataForDeletion): the text says so per platform. iOS gap, not fixed here.
 *  - Family groups: on claude/family-groups-505293 (294bed7e), not yet on the testers branch. iPhone/iPad and
 *    iCloud only: a CloudKit zone in the owner's private database shared with a zone-wide CKShare; invite by
 *    iCloud share link. Group tables: transactions, budgets, allocations, cards, statements, group info and
 *    members (name, role, permissions). Activity notices are LOCAL notifications made on each phone after a
 *    sync run (GroupActivityNotifier). "Start from my personal data" is a one-time copy (GroupPersonalCopy).
 *    Transparent Mode is built but off ("Coming soon"): the text says personal data is not shared; see the BLOCKER notes.
 *    Drive groups (drive.file) are NOT built: the text names iCloud only. Add Drive when it ships.
 * BLOCKERS (app, not this text), before this version goes live:
 *  - Sync runs only for test logins on the testers branch (SyncController testLoginPrefix). Open it first.
 *  - Sync is not gated by Plus in code yet (Entitlements.canSync is not called by the sync code).
 *  - Owner deletes account → owned groups deleted: decided (Arthur 2026-12-11) but OwnedGroupSpaces.
 *    deleteOwnedGroupSpaces is still an empty TODO, also on the groups branch.
 *  - The paywall links the OLD policy URL (finova-privacy-policy.vercel.app) in PurchaseProducts.swift and
 *    EntitlementPolicy.kt PRIVACY_URL. Point both to https://nituva.com/privacy.
 * Children's age (13 vs Brazil's 12 + ECA Digital) is left as is: Arthur and the lawyer decide.
 */
import { BANK_COUNT_LIVE, BANK_COUNT_POLICY } from './dataSafety';
/** In 'p' and list text, [label](https://…) becomes a link (see app/[lang]/privacy/page.tsx). */
export type Block = { t: 'p' | 'h3'; text: string } | { t: 'ul'; items: string[] };
export type Section = { title: string; blocks: Block[] };
export type Policy = { title: string; updated: string; draft: boolean; sections: Section[] };

export const CONTACT_EMAIL = 'contact@nituva.com';
// Arthur approved the policy to go live on 2026-12-11 (lawyer review still open; see the NEEDS LAWYER REVIEW notes).
const DRAFT = false;

const en: Policy = {
  title: 'Nituva privacy policy',
  updated: 'December 13, 2026',
  draft: DRAFT,
  sections: [
    {
      title: '1. Introduction',
      blocks: [
        { t: 'p', text: 'Nituva (formerly Finova) is a personal finance app for iPhone, iPad and Android. This policy explains what information the app handles, where it is kept, who receives it and what you can do about it.' },
        { t: 'p', text: 'In short: your financial data stays on your device. Nituva has no server for it, and we never sell it. If you turn on sync, the app also keeps a copy in your own iCloud or Google Drive, which Nituva cannot access. To sign in, send notifications, sell subscriptions, show ads and look up exchange rates, the app uses a few outside services, listed below.' },
      ],
    },
    {
      title: '2. Information that stays on your device',
      blocks: [
        { t: 'p', text: 'This information is stored in the app’s private storage on your device. It leaves the device only if you turn on sync or add it to a family group (section 3):' },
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
    },
    {
      title: '3. Information that leaves your device',
      blocks: [
        { t: 'h3', text: 'Your account' },
        { t: 'p', text: 'To create and sign in to your account, the app uses Firebase Authentication (Google). It receives your email address, your name and a user ID. If you choose Sign in with Google or Sign in with Apple, that service also takes part in the sign-in. Sign in with Apple, on iPhone and iPad only, can hide your real email address.' },
        { t: 'h3', text: 'Sync (optional)' },
        { t: 'p', text: 'Sync is part of Nituva Plus, and it is off until you turn it on. When it is on, the app keeps a copy of your entries, budgets, allocations, categories, cards, statements, wallets and a few app settings in your own cloud storage, so your other devices show the same data. On iPhone and iPad you can use iCloud (Apple), Google Drive, or both. On Android you can use Google Drive. Because Google Drive works on both, an iPhone and an Android phone with the same Nituva login can share one copy.' },
        { t: 'p', text: 'In iCloud, the copy is in the private CloudKit database of your Apple Account, and the app saves your data there in encrypted fields. In Google Drive, the copy is in a hidden folder that only the Nituva app can open (Google’s drive.appdata access); the app cannot see your other files. Apple or Google stores the copy under its own terms. Nituva runs no server for this data and has no access to the copy.' },
        { t: 'p', text: 'The copy is linked to your Nituva login, so two Nituva logins that use the same Apple Account or Google account keep separate copies. Your Apple Account or Google account is used only to store the copy. The copy also holds the date until which your Plus plan is active, so your other devices can use it.' },
        { t: 'h3', text: 'Family groups (optional)' },
        { t: 'p', text: 'With the Family plan, you can create a family group on iPhone and iPad and invite people with an iCloud share link. The group’s data is kept in iCloud, in a space of the group owner’s CloudKit database that is shared only with the group’s members, and it counts against the owner’s iCloud storage.' },
        // BLOCKER (2026-12-13): Transparent Mode (publishesPersonalLedger) is built on the groups branch but OFF
        // (GroupDetailsViewModel.transparentModeAvailable = false, "Coming soon"). Before it ships, add: "If you turn on
        // Transparent Mode (off by default), the group's members see a copy of your personal spending." (pt too)
        { t: 'p', text: 'Everything added to the group, such as entries, budgets, allocations, cards and statements, can be seen by all members. Members also see each member’s name and role, and who made each change. Your personal data is not shared with the group. When you create a group, you can choose to copy your personal data into it once. When another member changes something, your phone makes the notice itself after it syncs; no server sends it.' },
        { t: 'h3', text: 'Purchases' },
        { t: 'p', text: 'Nituva Plus and Family are sold through Apple’s App Store or Google Play. Apple or Google handles the payment, and we never receive your card or bank details. The app receives from the store only which plan you have and until when. On iPhone and iPad, Apple Family Sharing can share the Family plan with your family.' },
        { t: 'h3', text: 'Notifications' },
        { t: 'p', text: 'On iPhone and iPad, to send you notices, such as news about app updates, the app registers your device with Firebase Cloud Messaging (Google), which gives it a notification token. The Android app does not use this service. On both, reminders about your bills and statements, and family group notices, are made on your device.' },
        { t: 'h3', text: 'Remote settings' },
        { t: 'p', text: 'The app uses Firebase Remote Config (Google) to turn some features on or off, for example ads, and to set the limits of the free plan. To do this, Google receives basic information about the app and the device, such as the app version.' },
        { t: 'h3', text: 'Ads' },
        { t: 'p', text: 'The free plan shows ads from Google AdMob. Nituva Plus and Family have no ads. Where the law requires it, the app first asks for your consent with Google’s consent form. On iPhone and iPad, iOS then asks if the app may track you. If you do not allow tracking, the ads are not personalized. On Android, the ads are never personalized, and the app turns on Google’s restricted data processing, which limits how Google uses the data for ads. AdMob can collect device identifiers, your IP address and how you interact with ads, as described in [Google’s privacy policy](https://policies.google.com/privacy). Google explains how it uses this data in [How Google uses information from sites or apps that use our services](https://policies.google.com/technologies/partner-sites). Ads never receive your financial data.' },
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
          'To keep your devices in step, only if you turn on sync',
          'To share a family group’s data with its members, only if you create or join a group',
          'To give you the plan you bought',
          'To send notifications you agreed to receive',
          'To show ads in the free plan, following the choices you made about consent and tracking',
          'To answer you when you write to us',
          'To obey the law',
        ] },
        { t: 'p', text: 'We do not use your financial data for ads, profiles or any purpose outside the app. It stays on your device and, if you use sync or family groups, in your own or the group owner’s cloud storage, where Nituva cannot read it.' },
      ],
    },
    {
      title: '5. Sharing',
      blocks: [
        // NEEDS LAWYER REVIEW (2026-12-11): narrowed to financial data on Arthur's call; AdMob still gets device data (section 3).
        { t: 'p', text: 'We never sell or rent your financial data. Only these services receive the information described in section 3:' },
        { t: 'ul', items: [
          'Google: Firebase Authentication, Firebase Cloud Messaging, Firebase Remote Config, Google AdMob, Google Sign-In, Google Play (purchases and app updates on Android), and Google Drive if you turn on sync with it',
          'Apple: Sign in with Apple, the App Store (purchases and app updates), and iCloud if you turn on sync or use a family group',
          'Frankfurter and AwesomeAPI: exchange rates',
        ] },
        { t: 'p', text: 'In a family group, the members see the data added to that group, as section 3 explains.' },
        { t: 'p', text: 'Each of these services processes data under its own privacy policy. We use only services that protect your data in the same way as this policy, or better. Some of them, including iCloud and Google Drive, process and store data outside your country, including in the United States. We can also share information if the law, a court order or a public authority requires it.' },
      ],
    },
    {
      title: '6. Security',
      blocks: [
        { t: 'p', text: 'Your data is kept in the app’s private storage, which other apps cannot read. On iPhone and iPad, iOS protects it with your device passcode. You can also lock the app with Face ID or Touch ID, or on Android with fingerprint or face unlock. The app connects to the services above, including iCloud and Google Drive, over encrypted connections (HTTPS). The sync copy is protected by your Apple Account or Google account, so use a strong password and two-step sign-in there. No system is completely secure, so we also recommend a strong passcode or screen lock on your device.' },
      ],
    },
    {
      title: '7. Keeping and deleting your data',
      blocks: [
        { t: 'p', text: 'Data on your device stays there until you delete it, delete your account or delete the app. A sync copy stays in your iCloud or Google Drive until you delete it or delete your Nituva account.' },
        { t: 'p', text: 'You can delete your account in the app’s Settings, or by following the steps at /delete-account. This deletes your sign-in account first, and then the sync copy of that account in your iCloud and Google Drive. If the app cannot delete the copy, for example because you are offline, it tells you, lets you try again and shows how to delete it yourself. It also tries again the next time you open the app.' },
        { t: 'p', text: 'Then the app deletes your data on that device. On Android, it deletes all of that account’s data. On iPhone and iPad, it deletes your entries, budgets, profile photo and settings; other data, such as cards, statements, allocations and wallets, stays on the device until you delete the app.' },
        // BLOCKER (app): the owner part is decided but not built (OwnedGroupSpaces.deleteOwnedGroupSpaces is a TODO).
        { t: 'p', text: 'If you own a family group, deleting your account also deletes the groups you own, after a warning. If you are a member, the group keeps what you added, shown as a former member.' },
        { t: 'p', text: 'Turning sync off or disconnecting a cloud does not delete the copy there. To delete it yourself: on iPhone or iPad, open Settings, then your name, then iCloud, then Manage Storage, then Nituva, then Delete Data. For Google Drive, open drive.google.com on a computer, then Settings, then Manage apps, then Nituva, then Options, then Delete hidden app data.' },
        { t: 'p', text: 'Deleting your account does not cancel a subscription. Cancel it in the App Store or Google Play. Google and Apple keep sign-in, purchase, notification and ad records under their own policies.' },
      ],
    },
    {
      title: '8. Your choices',
      blocks: [
        { t: 'ul', items: [
          'Sync: in the app’s sync settings, connect or disconnect iCloud and Google Drive at any time',
          'Family groups: leave a group at any time; the owner can remove members',
          'Subscriptions: manage or cancel them in the App Store or Google Play',
          'Ad consent: open Settings in the app and choose Privacy choices (shown where the law requires it)',
          'Tracking on iPhone and iPad: iOS Settings, then Privacy & Security, then Tracking',
          'Notifications: iOS Settings, then Notifications, then Nituva; on Android, Settings, then Apps, then Nituva, then Notifications',
          'Your account: sign out or delete your account at any time',
        ] },
      ],
    },
    {
      // NEEDS LAWYER REVIEW (2026-12-11 law-check note): legal bases per purpose, refusal of consent, objection,
      // international transfer (art. 33 / ANPD Res. 19/2024), and whether disconnecting sync (which keeps the
      // cloud copy) is an acceptable withdrawal of consent (art. 8 §5 / art. 18 IX). Same for the pt copy.
      title: '9. Your rights in Brazil (LGPD)',
      blocks: [
        { t: 'p', text: 'If you are in Brazil, the Lei Geral de Proteção de Dados (Law 13.709/2018) gives you the right to: confirm whether we process your data; access it; correct it; have it anonymized, blocked or deleted; move it to another provider; know who we share it with; know that you can refuse consent and what happens if you do; withdraw your consent; and object to processing that is not based on consent.' },
        { t: 'p', text: 'Why we process data (legal bases): your account, your plan and exchange rates are needed to provide the app you asked for (performance of a contract); sync, family groups, notifications and personalized ads rely on your consent; non-personalized ads rely on our legitimate interest in funding the free plan; and we keep some records when the law requires it. If you refuse ad tracking, you still see ads in the free plan, but they are not personalized. If you refuse notifications, the app works the same, without those notices. Sync stays off unless you turn it on, and you can withdraw that consent at any time by disconnecting each cloud in the app’s sync settings. Withdrawing consent does not delete the copy already in your cloud; section 7 explains how to delete it.' },
        { t: 'p', text: 'Some services in section 5 store data outside Brazil, including in the United States. This transfer is needed to provide sign-in, purchases and the other services you use, and, with your consent, sync and family groups. These companies commit to protect the data.' },
        { t: 'p', text: 'Most of your data is only on your device or in your own cloud storage, where you control it directly. For the rest, write to us at the email in section 14, which is also our channel for data protection requests. You can also complain to the ANPD (Autoridade Nacional de Proteção de Dados).' },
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
  updated: '13 de dezembro de 2026',
  draft: DRAFT,
  sections: [
    {
      title: '1. Introdução',
      blocks: [
        { t: 'p', text: 'O Nituva (antes Finova) é um app de finanças pessoais para iPhone, iPad e Android. Esta política explica quais informações o app usa, onde elas ficam, quem as recebe e o que você pode fazer.' },
        { t: 'p', text: 'Em resumo: seus dados financeiros ficam no seu aparelho. O Nituva não tem servidor para eles, e nunca os vendemos. Se você ligar a sincronização, o app também guarda uma cópia no seu próprio iCloud ou Google Drive, que o Nituva não consegue acessar. Para entrar na conta, enviar notificações, vender assinaturas, mostrar anúncios e buscar cotações de moedas, o app usa alguns serviços de fora, listados abaixo.' },
      ],
    },
    {
      title: '2. Informações que ficam no seu aparelho',
      blocks: [
        { t: 'p', text: 'Estas informações ficam guardadas no armazenamento privado do app, no seu aparelho. Elas só saem do aparelho se você ligar a sincronização ou colocá-las num grupo da família (seção 3):' },
        { t: 'ul', items: [
          'Lançamentos: entradas e gastos, com valores, descrições, datas, categorias e observações',
          'Orçamentos: limites do mês, alocações, etiquetas e suas próprias categorias',
          'Cartões e faturas: nome do cartão, os quatro últimos dígitos que você digita, dias de fechamento e vencimento, limites e faturas',
          'Parcelas, lançamentos que se repetem e carteiras, inclusive lançamentos em outras moedas',
          'Arquivos importados: quando você importa uma fatura, o app lê o arquivo no seu aparelho. O arquivo nunca é enviado para lugar nenhum, e a sincronização não copia o arquivo',
          'Sua foto de perfil, a moeda e os ajustes do app. A sincronização não copia sua foto de perfil',
          'Face ID, Touch ID ou desbloqueio por digital e rosto do Android: só a opção ligada ou desligada. Quem confere seu rosto ou dedo é o sistema do telefone; o app nunca recebe esses dados',
        ] },
        { t: 'p', text: 'No iPhone e no iPad, se você usa o Backup do iCloud ou faz backup no computador, o iOS pode incluir os dados do app nesse backup, conforme as regras da Apple. No Android, os dados do app não entram no backup do Google.' },
      ],
    },
    {
      title: '3. Informações que saem do seu aparelho',
      blocks: [
        { t: 'h3', text: 'Sua conta' },
        { t: 'p', text: 'Para criar sua conta e entrar nela, o app usa o Firebase Authentication (Google). Ele recebe seu e-mail, seu nome e um identificador de usuário. Se você escolher Entrar com Google ou Entrar com a Apple, esse serviço também participa do login. Entrar com a Apple, só no iPhone e no iPad, pode esconder seu e-mail real.' },
        { t: 'h3', text: 'Sincronização (opcional)' },
        { t: 'p', text: 'A sincronização faz parte do Nituva Plus e fica desligada até você ligar. Com ela ligada, o app guarda uma cópia dos seus lançamentos, orçamentos, alocações, categorias, cartões, faturas, carteiras e alguns ajustes do app no seu próprio armazenamento na nuvem, para seus outros aparelhos mostrarem os mesmos dados. No iPhone e no iPad você pode usar o iCloud (Apple), o Google Drive, ou os dois. No Android você pode usar o Google Drive. Como o Google Drive funciona nos dois, um iPhone e um Android com o mesmo login do Nituva podem usar a mesma cópia.' },
        { t: 'p', text: 'No iCloud, a cópia fica no banco de dados privado do CloudKit da sua Conta Apple, e o app guarda seus dados lá em campos criptografados. No Google Drive, a cópia fica numa pasta oculta que só o app Nituva consegue abrir (acesso drive.appdata do Google); o app não vê seus outros arquivos. A Apple ou o Google guarda a cópia conforme os próprios termos. O Nituva não tem servidor para esses dados e não tem acesso à cópia.' },
        { t: 'p', text: 'A cópia é ligada ao seu login do Nituva, então dois logins do Nituva que usam a mesma Conta Apple ou a mesma conta Google têm cópias separadas. Sua Conta Apple ou sua conta Google serve só para guardar a cópia. A cópia também guarda a data até quando seu plano Plus vale, para seus outros aparelhos poderem usá-lo.' },
        { t: 'h3', text: 'Grupos da família (opcional)' },
        { t: 'p', text: 'Com o plano Família, você pode criar um grupo da família no iPhone e no iPad e convidar pessoas com um link de compartilhamento do iCloud. Os dados do grupo ficam no iCloud, num espaço do banco de dados CloudKit de quem é dono do grupo, compartilhado só com os membros do grupo, e ocupam o armazenamento do iCloud do dono.' },
        // BLOCKER (2026-12-13): Transparent Mode (publishesPersonalLedger) is built on the groups branch but OFF
        // (GroupDetailsViewModel.transparentModeAvailable = false, "Coming soon"). Before it ships, add: "If you turn on
        // Transparent Mode (off by default), the group's members see a copy of your personal spending." (pt too)
        { t: 'p', text: 'Tudo o que entra no grupo, como lançamentos, orçamentos, alocações, cartões e faturas, pode ser visto por todos os membros. Os membros também veem o nome e o papel de cada membro e quem fez cada mudança. Seus dados pessoais não são compartilhados com o grupo. Ao criar um grupo, você pode escolher copiar seus dados pessoais para ele uma vez. Quando outro membro muda algo, seu telefone cria o aviso sozinho depois de sincronizar; nenhum servidor envia esse aviso.' },
        { t: 'h3', text: 'Compras' },
        { t: 'p', text: 'O Nituva Plus e o Família são vendidos pela App Store da Apple ou pelo Google Play. A Apple ou o Google cuida do pagamento, e nunca recebemos os dados do seu cartão ou do seu banco. O app recebe da loja só qual plano você tem e até quando. No iPhone e no iPad, o Compartilhamento Familiar da Apple pode compartilhar o plano Família com sua família.' },
        { t: 'h3', text: 'Notificações' },
        { t: 'p', text: 'No iPhone e no iPad, para enviar avisos, como novidades sobre atualizações do app, o app registra seu aparelho no Firebase Cloud Messaging (Google), que gera um código de notificação. O app de Android não usa esse serviço. Nos dois, os lembretes de contas e faturas e os avisos do grupo da família são criados no seu aparelho.' },
        { t: 'h3', text: 'Ajustes remotos' },
        { t: 'p', text: 'O app usa o Firebase Remote Config (Google) para ligar ou desligar alguns recursos, por exemplo os anúncios, e para definir os limites do plano grátis. Para isso, o Google recebe informações básicas do app e do aparelho, como a versão do app.' },
        { t: 'h3', text: 'Anúncios' },
        { t: 'p', text: 'O plano grátis mostra anúncios do Google AdMob. O Nituva Plus e o Família não têm anúncios. Onde a lei exige, o app primeiro pede seu consentimento no formulário do Google. No iPhone e no iPad, o iOS depois pergunta se o app pode rastrear você. Se você não permitir, os anúncios não são personalizados. No Android, os anúncios nunca são personalizados, e o app liga o processamento restrito de dados do Google, que limita como o Google usa os dados para anúncios. O AdMob pode coletar identificadores do aparelho, seu endereço IP e como você interage com os anúncios, conforme a [política de privacidade do Google](https://policies.google.com/privacy). O Google explica como usa esses dados em [Como o Google usa informações de sites ou apps que usam nossos serviços](https://policies.google.com/technologies/partner-sites). Os anúncios nunca recebem seus dados financeiros.' },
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
          'Para manter seus aparelhos com os mesmos dados, só se você ligar a sincronização',
          'Para mostrar os dados de um grupo da família aos membros, só se você criar ou entrar num grupo',
          'Para liberar o plano que você comprou',
          'Para enviar as notificações que você aceitou receber',
          'Para mostrar anúncios no plano grátis, seguindo suas escolhas de consentimento e rastreamento',
          'Para responder quando você fala com a gente',
          'Para cumprir a lei',
        ] },
        { t: 'p', text: 'Não usamos seus dados financeiros para anúncios, perfis ou qualquer outro fim fora do app. Eles ficam no seu aparelho e, se você usa a sincronização ou grupos da família, no seu armazenamento na nuvem ou no do dono do grupo, onde o Nituva não consegue ler.' },
      ],
    },
    {
      title: '5. Compartilhamento',
      blocks: [
        // NEEDS LAWYER REVIEW (2026-12-11): narrowed to financial data on Arthur's call; AdMob still gets device data (section 3).
        { t: 'p', text: 'Nunca vendemos nem alugamos seus dados financeiros. Só estes serviços recebem as informações descritas na seção 3:' },
        { t: 'ul', items: [
          'Google: Firebase Authentication, Firebase Cloud Messaging, Firebase Remote Config, Google AdMob, Login com Google, Google Play (compras e atualizações do app no Android) e Google Drive, se você ligar a sincronização com ele',
          'Apple: Entrar com a Apple, App Store (compras e atualizações do app) e iCloud, se você ligar a sincronização ou usar um grupo da família',
          'Frankfurter e AwesomeAPI: cotações de moedas',
        ] },
        { t: 'p', text: 'Num grupo da família, os membros veem os dados colocados nesse grupo, como explica a seção 3.' },
        { t: 'p', text: 'Cada serviço trata os dados conforme a própria política de privacidade. Só usamos serviços que protegem seus dados da mesma forma que esta política, ou melhor. Alguns, inclusive o iCloud e o Google Drive, tratam e guardam dados fora do Brasil, inclusive nos Estados Unidos. Também podemos compartilhar informações se a lei, uma ordem judicial ou uma autoridade pública exigir.' },
      ],
    },
    {
      title: '6. Segurança',
      blocks: [
        { t: 'p', text: 'Seus dados ficam no armazenamento privado do app, que outros apps não conseguem ler. No iPhone e no iPad, o iOS protege esse armazenamento com o código do seu aparelho. Você também pode travar o app com Face ID ou Touch ID, ou, no Android, com o desbloqueio por digital ou rosto. O app se conecta aos serviços acima, inclusive o iCloud e o Google Drive, por conexões criptografadas (HTTPS). A cópia da sincronização é protegida pela sua Conta Apple ou pela sua conta Google, então use uma senha forte e a verificação em duas etapas nelas. Nenhum sistema é totalmente seguro, então também recomendamos um código ou bloqueio de tela forte no aparelho.' },
      ],
    },
    {
      title: '7. Por quanto tempo guardamos e como apagar',
      blocks: [
        { t: 'p', text: 'Os dados no seu aparelho ficam lá até você apagá-los, excluir sua conta ou apagar o app. A cópia da sincronização fica no seu iCloud ou Google Drive até você apagá-la ou excluir sua conta do Nituva.' },
        { t: 'p', text: 'Você pode excluir sua conta nos Ajustes do app, ou seguindo os passos em /delete-account. Isso apaga primeiro sua conta de login e depois a cópia da sincronização dessa conta no seu iCloud e no seu Google Drive. Se o app não conseguir apagar a cópia, por exemplo porque você está sem internet, ele avisa, deixa você tentar de novo e mostra como apagar a cópia você mesmo. Ele também tenta de novo na próxima vez que você abrir o app.' },
        { t: 'p', text: 'Depois, o app apaga seus dados naquele aparelho. No Android, ele apaga todos os dados dessa conta. No iPhone e no iPad, ele apaga seus lançamentos, orçamentos, foto de perfil e ajustes; outros dados, como cartões, faturas, alocações e carteiras, ficam no aparelho até você apagar o app.' },
        // BLOCKER (app): the owner part is decided but not built (OwnedGroupSpaces.deleteOwnedGroupSpaces is a TODO).
        { t: 'p', text: 'Se você é dono de um grupo da família, excluir sua conta também apaga os grupos que são seus, depois de um aviso. Se você é membro, o grupo mantém o que você colocou nele, mostrado como ex-membro.' },
        { t: 'p', text: 'Desligar a sincronização ou desconectar uma nuvem não apaga a cópia que está lá. Para apagar você mesmo: no iPhone ou no iPad, abra Ajustes, depois seu nome, depois iCloud, depois Gerenciar Armazenamento, depois Nituva, depois Apagar Dados. No Google Drive, abra drive.google.com no computador, depois Configurações, depois Gerenciar apps, depois Nituva, depois Opções, depois Excluir dados ocultos do app.' },
        { t: 'p', text: 'Excluir sua conta não cancela uma assinatura. Cancele na App Store ou no Google Play. Google e Apple guardam registros de login, compras, notificações e anúncios conforme as próprias políticas.' },
      ],
    },
    {
      title: '8. Suas escolhas',
      blocks: [
        { t: 'ul', items: [
          'Sincronização: nos ajustes de sincronização do app, conecte ou desconecte o iCloud e o Google Drive quando quiser',
          'Grupos da família: saia de um grupo quando quiser; o dono pode remover membros',
          'Assinaturas: gerencie ou cancele na App Store ou no Google Play',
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
        { t: 'p', text: 'A Lei Geral de Proteção de Dados (Lei 13.709/2018) garante a você o direito de: confirmar se tratamos seus dados; acessá-los; corrigi-los; pedir anonimização, bloqueio ou exclusão; levá-los para outro fornecedor; saber com quem os compartilhamos; saber que pode negar o consentimento e o que acontece se negar; retirar seu consentimento; e se opor a um tratamento que não dependa do seu consentimento.' },
        { t: 'p', text: 'Por que tratamos os dados (bases legais): sua conta, seu plano e as cotações de moedas são necessários para entregar o app que você pediu (execução de contrato); a sincronização, os grupos da família, as notificações e os anúncios personalizados dependem do seu consentimento; os anúncios não personalizados se baseiam no nosso legítimo interesse em manter o plano grátis; e guardamos alguns registros quando a lei exige. Se você negar o rastreamento, continua vendo anúncios no plano grátis, mas não personalizados. Se você negar as notificações, o app funciona igual, sem esses avisos. A sincronização fica desligada até você ligar, e você pode retirar esse consentimento quando quiser, desconectando cada nuvem nos ajustes de sincronização do app. Retirar o consentimento não apaga a cópia que já está na sua nuvem; a seção 7 explica como apagar.' },
        { t: 'p', text: 'Alguns serviços da seção 5 guardam dados fora do Brasil, inclusive nos Estados Unidos. Essa transferência é necessária para entregar o login, as compras e os outros serviços que você usa e, com o seu consentimento, a sincronização e os grupos da família. Essas empresas se comprometem a proteger os dados.' },
        { t: 'p', text: 'A maior parte dos seus dados fica só no seu aparelho ou no seu próprio armazenamento na nuvem, onde você mesmo controla. Para o restante, escreva para o e-mail da seção 14, que também é nosso canal para pedidos sobre proteção de dados. Você também pode reclamar na ANPD (Autoridade Nacional de Proteção de Dados).' },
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
