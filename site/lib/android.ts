/**
 * The Android closed-test page (/[lang]/android). Google Play lets a new personal developer account
 * release to everyone only after a closed test with at least 12 testers opted in for 14 days in a row
 * (support.google.com/googleplay/android-developer/answer/14151465, checked 2026-12-11).
 * LAWYER: the FAQ data answer is a privacy claim; it needs the lawyer's review before SITE_PUBLIC.
 * Testers join the Google Group, then opt in on Play. Links from the Android notes (2026-12-01).
 */
export const TESTERS_GROUP_URL = 'https://groups.google.com/g/finova-app-testers';
export const PLAY_OPT_IN_URL = 'https://play.google.com/apps/testing/com.arthurrios.finova';
/** The store page. A tester's install from the opt-in page's pop-up failed (2026-12-12); this page installed fine. */
export const PLAY_STORE_URL = 'https://play.google.com/store/apps/details?id=com.arthurrios.finova';

type Step = { title: string; body: string; cta?: { label: string; href: string } };
type Page = {
  metaTitle: string; kicker: string; h1: string; lead: string; why: string;
  stepsTitle: string; steps: Step[];
  faqTitle: string; faqIntro: string; contact: string; faq: { q: string; a: string }[];
};

export const ANDROID_PAGE: Record<'pt' | 'en', Page> = {
  pt: {
    metaTitle: 'Nituva para Android: entre no teste · Nituva',
    kicker: 'Android',
    h1: 'Teste o Nituva no Android antes de todo mundo',
    lead: 'O Nituva para Android está em teste fechado no Google Play. Entre no teste, use o app e ajude a liberar o Nituva para todos.',
    why: 'Para liberar um app novo para todos, o Google pede pelo menos 12 pessoas no teste por 14 dias seguidos. Cada pessoa conta.',
    stepsTitle: 'Como entrar no teste',
    steps: [
      { title: 'Entre no grupo de testes', body: 'Abra o grupo no Google Groups e toque em Participar do grupo. Use a mesma conta Google do seu celular Android.', cta: { label: 'Abrir o grupo', href: TESTERS_GROUP_URL } },
      { title: 'Aceite o convite no Google Play', body: 'Abra o convite e toque em Tornar-se testador. Abra o link no Chrome. Pelo WhatsApp, a página pode ficar em branco.', cta: { label: 'Abrir o convite', href: PLAY_OPT_IN_URL } },
      { title: 'Instale pelo Google Play', body: 'Depois de aceitar, abra a página do app no Google Play e toque em Instalar. O app pode aparecer com o nome antigo, Finova.', cta: { label: 'Abrir no Google Play', href: PLAY_STORE_URL } },
      { title: 'Fique por 14 dias', body: 'Fique no teste por pelo menos 14 dias seguidos, com o app instalado, e abra de vez em quando. Se sair antes, você pode não contar como testador.' },
    ],
    faqTitle: 'Perguntas',
    faqIntro: 'Se algo não funcionar, quase sempre é a conta Google. Ela precisa ser a mesma no grupo e no Google Play do celular.',
    contact: 'Ainda com dúvida? Escreva para',
    faq: [
      { q: 'Preciso pagar?', a: 'Não. O teste é grátis.' },
      { q: 'O botão de baixar não aparece. O que faço?', a: 'Confira se você entrou no grupo e aceitou o convite com a mesma conta Google do celular. Espere alguns minutos e abra o convite de novo. Se o Google Play disser que não foi possível baixar, use o botão Abrir no Google Play do passo 3. Se ainda falhar, limpe os dados do app Google Play Store nos ajustes do Android e tente de novo.' },
      { q: 'O que acontece com os meus dados?', a: 'Como no iPhone, os lançamentos que você cria ficam salvos no seu celular. O app mostra anúncios, e o serviço de anúncios recebe alguns dados do aparelho. A página Seus dados explica o que sai do celular e por quê. O grupo de testes mostra o seu e-mail para o desenvolvedor do Nituva.' },
      { q: 'O que acontece depois do teste?', a: 'Quando o Google liberar, o Nituva fica disponível para todos no Google Play. Você continua com o app e recebe as atualizações normalmente.' },
      { q: 'Como saio do teste?', a: 'Abra o convite de novo e toque em Sair do programa. Você também pode sair do grupo no Google Groups.' },
    ],
  },
  en: {
    metaTitle: 'Nituva for Android: join the test · Nituva',
    kicker: 'Android',
    h1: 'Try Nituva on Android before everyone else',
    lead: 'Nituva for Android is in a closed test on Google Play. Join the test, use the app and help release Nituva to everyone.',
    why: 'To release a new app to everyone, Google asks for at least 12 people in the test for 14 days in a row. Every person counts.',
    stepsTitle: 'How to join the test',
    steps: [
      { title: 'Join the test group', body: 'Open the group on Google Groups and tap Join group. Use the same Google account as on your Android phone.', cta: { label: 'Open the group', href: TESTERS_GROUP_URL } },
      { title: 'Accept the invite on Google Play', body: 'Open the invite and tap Become a tester. Open the link in Chrome. From WhatsApp, the page can stay blank.', cta: { label: 'Open the invite', href: PLAY_OPT_IN_URL } },
      { title: 'Install from Google Play', body: 'After you accept, open the app page on Google Play and tap Install. The app can show its old name, Finova.', cta: { label: 'Open on Google Play', href: PLAY_STORE_URL } },
      { title: 'Stay for 14 days', body: 'Stay in the test for at least 14 days in a row, keep the app installed and open it from time to time. If you leave before that, you may not count as a tester.' },
    ],
    faqTitle: 'Questions',
    faqIntro: 'If something does not work, it is almost always the Google account. It must be the same in the group and in Google Play on the phone.',
    contact: 'Still have a question? Write to',
    faq: [
      { q: 'Do I have to pay?', a: 'No. The test is free.' },
      { q: 'The download button does not show. What do I do?', a: 'Check that you joined the group and accepted the invite with the same Google account as on the phone. Wait a few minutes and open the invite again. If Google Play says it could not download, use the Open on Google Play button in step 3. If it still fails, clear the data of the Google Play Store app in the Android settings and try again.' },
      { q: 'What happens to my data?', a: 'As on iPhone, the entries you make are saved on your phone. The app shows ads, and the ad service gets some data from the device. The Your data page tells what leaves the phone and why. The test group shows your email to the Nituva developer.' },
      { q: 'What happens after the test?', a: 'When Google approves, Nituva is available to everyone on Google Play. You keep the app and get updates as usual.' },
      { q: 'How do I leave the test?', a: 'Open the invite again and tap Leave the program. You can also leave the group on Google Groups.' },
    ],
  },
};
