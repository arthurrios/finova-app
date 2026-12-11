import { CONTACT_EMAIL } from './privacy';

/**
 * "/delete-account": Google Play links to this URL as the account-deletion page. Keep the URL and the steps.
 * The English text is the text that was live in public/delete-account.html; keep it word for word.
 * Portuguese step labels are the app's own (Localizable.xcstrings: Minha Conta, Configurações, Apagar conta).
 * LAWYER: the Portuguese text is a new translation of it; review together with the policy.
 */
export const DELETE_ACCOUNT = {
  en: {
    metaTitle: 'Delete your Nituva account · Nituva',
    kicker: 'Your account',
    h1: 'How to delete your Nituva account',
    lead: 'Nituva is an app by Arthur Rios. You can delete your account and your data in two ways.',
    appTitle: 'In the app',
    appSteps: [
      ['Open Nituva and sign in.'],
      ['Tap ', 'My Account', ', then ', 'Settings', '.'],
      ['Tap ', 'Delete account', ' and confirm.'],
    ],
    mailTitle: 'By email',
    mailBefore: 'If you cannot open the app, email ',
    mailAfter: ' from your account’s email address, with the subject “Delete Nituva account”. We delete it within 30 days.',
    mailSubject: 'Delete Nituva account',
    deletedTitle: 'What is deleted',
    deleted: [
      'Your account (name, email and user ID) is deleted permanently and at once.',
      'When you delete from the app, all data stored on the device is deleted too: transactions, budgets, cards, allocations, tags and profile photo.',
    ],
    keptTitle: 'What is kept',
    kept: 'Nothing. We keep no copies after deletion.',
    seeAlso: 'See also our',
    policy: 'Privacy Policy',
  },
  pt: {
    metaTitle: 'Excluir sua conta Nituva · Nituva',
    kicker: 'Sua conta',
    h1: 'Como excluir sua conta Nituva',
    lead: 'O Nituva é um app de Arthur Rios. Você pode excluir sua conta e seus dados de duas formas.',
    appTitle: 'No app',
    appSteps: [
      ['Abra o Nituva e entre na sua conta.'],
      ['Toque em ', 'Minha Conta', ' e depois em ', 'Configurações', '.'],
      ['Toque em ', 'Apagar conta', ' e confirme.'],
    ],
    mailTitle: 'Por email',
    mailBefore: 'Se você não consegue abrir o app, mande um email para ',
    mailAfter: ' a partir do email da sua conta, com o assunto “Excluir conta Nituva”. Nós excluímos a conta em até 30 dias.',
    mailSubject: 'Excluir conta Nituva',
    deletedTitle: 'O que é excluído',
    deleted: [
      'Sua conta (nome, email e ID de usuário) é excluída para sempre, na hora.',
      'Quando você exclui pelo app, todos os dados guardados no aparelho também são excluídos: lançamentos, orçamentos, cartões, alocações, tags e foto de perfil.',
    ],
    keptTitle: 'O que fica guardado',
    kept: 'Nada. Não guardamos cópias depois da exclusão.',
    seeAlso: 'Veja também a nossa',
    policy: 'Política de privacidade',
  },
} as const;

export const DELETE_EMAIL = CONTACT_EMAIL;
