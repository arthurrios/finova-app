import { SYNC_LIVE } from '@/lib/flags';
import type { FeaturePage, L, Step } from './features';

/**
 * The other seven feature pages (2026-12-10), in the cards-installments template.
 * Facts checked on the code: budgets, follows-income, business days, reminders, history and projection are in
 * release/v1.7.0; wallets, PDF import, custom categories and sync (Nituva Plus) in 2.0.
 * Numbers are the Demo build's fake data, as in the screenshots.
 */
export const MORE_PAGES: Record<string, Record<L, FeaturePage>> = {
  budgets: {
    pt: {
      kicker: 'Orçamento e alocações',
      title: 'Cada real do mês já tem um lugar',
      problem: 'Um orçamento só com o total não diz se dá para jantar fora na sexta. Você precisa saber quanto ainda cabe em cada parte do mês.',
      heroShot: 'allocations',
      heroAlt: 'Orçamento de dezembro no Nituva: R$ 18.000 no total, R$ 13.965,23 usados, R$ 5.432,00 não alocados e 29 alocações com etiquetas',
      story: {
        title: 'Um caso real',
        body: [
          'Dezembro tem R$ 18.000,00 para gastar. Casa, mercado e contas levam a maior parte. O que sobra para presentes e lazer?',
          'Sem um plano, a resposta só aparece no fim do mês, quando o dinheiro já acabou.',
        ],
      },
      stepsTitle: 'Como o Nituva resolve',
      steps: [
        { visual: 'drawn', drawn: 'alloc', title: 'Divida o mês em partes', body: 'Crie alocações para o que importa, como casa, mercado e lazer. O Nituva mostra na hora quanto ainda não tem lugar. Experimente: arraste o controle.' },
        { visual: 'drawn', drawn: 'income', title: 'Deixe o orçamento seguir a renda', body: 'Ligue uma opção e o orçamento de cada mês passa a ser a renda daquele mês, ou uma parte dela. Um mês pode ficar com um valor fixo.' },
      ],
      extras: {
        title: 'Também aqui',
        items: [
          'Etiquetas como Essenciais e Lazer, com o total de cada uma',
          'Alocações que se repetem todo mês, até quando você quiser',
          'Planeje vários meses de uma vez',
          'O painel mostra quanto sobra no dia 31 se você usar tudo',
        ],
      },
      closing: 'ahead',
    },
    en: {
      kicker: 'Budgets and allocations',
      title: 'Every dollar of the month already has a place',
      problem: 'A budget with only a total does not tell you if you can eat out on Friday. You need to know how much still fits in each part of the month.',
      heroShot: 'allocations',
      heroAlt: 'The December budget in Nituva: $8,100 in total, $6,427.64 used, $378.00 unallocated and 29 allocations with tags',
      story: {
        title: 'A real case',
        body: [
          'December has $8,100 to spend. The home, groceries and bills take most of it. What is left for gifts and fun?',
          'Without a plan, you only find out at the end of the month, when the money is already gone.',
        ],
      },
      stepsTitle: 'How Nituva solves it',
      steps: [
        { visual: 'drawn', drawn: 'alloc', title: 'Split the month into parts', body: 'Create allocations for what matters, like the home, groceries and fun. Nituva shows at once how much has no place yet. Try it: drag the control.' },
        { visual: 'drawn', drawn: 'income', title: 'Let the budget follow your income', body: 'Turn on one option and each month’s budget becomes that month’s income, or a part of it. A month can keep a fixed amount.' },
      ],
      extras: {
        title: 'Also here',
        items: [
          'Tags like Essentials and Lifestyle, with a total for each',
          'Allocations that repeat every month, until the date you pick',
          'Plan several months at once',
          'The dashboard shows what is left on the 31st if you use it all',
        ],
      },
      closing: 'ahead',
    },
  },

  'recurring-bills': {
    pt: {
      kicker: 'Contas que se repetem e lembretes',
      title: 'Lance a conta uma vez. O Nituva lembra todo mês',
      metaDescription: 'Lance a conta uma vez. O Nituva lembra todo mês. Internet, seguro, academia e salário voltam sozinhos, com aviso antes de vencer.',
      problem: 'Internet, seguro, academia, salário. Eles voltam todo mês, e lançar cada um de novo é o jeito mais fácil de esquecer um.',
      heroShot: 'dashboard',
      heroAlt: 'Lançamentos de dezembro no Nituva: seguro do carro e internet + celular se repetem todo mês, e o financiamento do carro está na parcela 21 de 48',
      story: {
        title: 'Um caso real',
        body: [
          'A internet vence todo dia 15. Em maio de 2027, o dia 15 cai num sábado, e o banco só debita na segunda.',
          'Se o app lança no sábado, o saldo do fim de semana fica errado. Se você não recebe o aviso, paga juros.',
        ],
      },
      stepsTitle: 'Como o Nituva resolve',
      steps: [
        { visual: 'drawn', drawn: 'businessday', title: 'Fim de semana? Vai para o dia útil', body: 'Para cada conta, escolha a data exata, o próximo dia útil ou o dia útil anterior. O Nituva move a conta quando o dia cai num fim de semana.' },
        { visual: 'shot', shot: 'notifications', anim: 'reminder', callouts: ['Lembretes', 'Faturas de cartão'], title: 'Receba o aviso antes de vencer', body: 'Ligue os lembretes das contas e das faturas. O Nituva também avisa quando o saldo do mês vai ficar negativo.', alt: 'Ajustes de notificações do Nituva: lembretes de transações, aviso de saldo negativo e faturas de cartão ligados' },
        { visual: 'drawn', drawn: 'scope', title: 'O valor mudou? Mude só daqui para frente', body: 'Edite só este mês, ou este e os próximos. Os meses que já passaram ficam como estão.' },
      ],
      extras: {
        title: 'Também aqui',
        items: [
          'Salário e outras entradas que se repetem',
          'Compras parceladas, como o financiamento do carro, com a parcela de cada mês',
          'Os avisos são feitos no telefone, não num servidor',
          'Exclua só uma vez, as próximas ou todas',
        ],
      },
      closing: 'installments',
    },
    en: {
      kicker: 'Repeating bills and reminders',
      title: 'Add the bill once. Nituva reminds you every month',
      metaDescription: 'Add the bill once. Nituva reminds you every month. Internet, insurance and the gym come back on their own, with a reminder before they are due.',
      problem: 'Internet, insurance, the gym, your salary. They come back every month, and adding each one again is the easiest way to forget one.',
      heroShot: 'dashboard',
      heroAlt: 'December transactions in Nituva: auto insurance and phone + internet repeat every month, and the auto loan is on installment 21 of 60',
      story: {
        title: 'A real case',
        body: [
          'The internet bill is due on the 15th. In May 2027, the 15th is a Saturday, and the bank only takes the money on Monday.',
          'If the app puts it on Saturday, the weekend balance is wrong. If you get no reminder, you pay a late fee.',
        ],
      },
      stepsTitle: 'How Nituva solves it',
      steps: [
        { visual: 'drawn', drawn: 'businessday', title: 'A weekend? It moves to a business day', body: 'For each bill, pick the exact date, the next business day or the business day before. Nituva moves the bill when the day is on a weekend.' },
        { visual: 'shot', shot: 'notifications', anim: 'reminder', callouts: ['Reminders', 'Card statements'], title: 'Get a reminder before it is due', body: 'Turn on reminders for bills and card statements. Nituva also tells you when the month’s balance will go below zero.', alt: 'Nituva notification settings: transaction reminders, negative balance warning and card statements turned on' },
        { visual: 'drawn', drawn: 'scope', title: 'The amount changed? Change it from now on', body: 'Edit only this month, or this one and the next ones. Past months stay as they are.' },
      ],
      extras: {
        title: 'Also here',
        items: [
          'Your salary and other income that repeats',
          'Installment purchases, like a car loan, with the payment of each month',
          'Reminders are made on the phone, not on a server',
          'Delete only one, the next ones, or all of them',
        ],
      },
      closing: 'installments',
    },
  },

  'month-ahead': {
    pt: {
      kicker: 'O mês que vem, hoje',
      title: 'Saiba hoje quanto vai sobrar em fevereiro',
      problem: 'O saldo do banco mostra o passado. Ele não conta a fatura que fecha semana que vem, nem o seguro de janeiro.',
      heroShot: 'ahead',
      heroAlt: 'Orçamentos de fevereiro de 2027 no Nituva: saldo previsto de R$ 68.183,96 e R$ 1.264,19 restantes do plano',
      story: {
        title: 'Um caso real',
        body: [
          'Você quer viajar em fevereiro. Até lá, vêm o 13º, o IPVA, três faturas e as contas de todo mês.',
          'Dá para ir? Sem somar tudo numa planilha, você só descobre quando fevereiro chega.',
        ],
      },
      stepsTitle: 'Como o Nituva resolve',
      steps: [
        { visual: 'shot', shot: 'budgets-tab', crop: true, anim: 'bars-grow', callouts: ['69% do plano', 'Meses projetados'], title: 'Compare cada mês com o plano', body: 'As barras mostram o que você gastou nos meses que passaram. As listradas mostram os próximos meses, com as contas e parcelas que já estão lançadas.', alt: 'Aba Orçamentos: gasto de julho a dezembro comparado ao plano, e os meses de janeiro a junho projetados' },
        { visual: 'drawn', drawn: 'forecast', title: 'Veja o saldo do dia 31 de cada mês', body: 'Vá para qualquer mês à frente e veja o saldo do último dia, já com as contas e as faturas que ainda vão vencer.' },
      ],
      extras: {
        title: 'Também aqui',
        items: [
          'Veja 6 ou 12 meses',
          'Quanto você economizou em relação ao plano, só com meses fechados',
          'Toque numa categoria para ver como ela foi em outros meses',
          'Moeda estrangeira na cotação de hoje e de cada mês (no Nituva Plus, na versão 2.0)',
        ],
      },
      closing: 'installments',
    },
    en: {
      kicker: 'Next month, today',
      title: 'Know today what is left in February',
      problem: 'Your bank balance shows the past. It does not count the statement that closes next week, or the insurance in January.',
      heroShot: 'ahead',
      heroAlt: 'Budgets for February 2027 in Nituva: an expected balance of $9,000.59 and $373.63 left in the plan',
      story: {
        title: 'A real case',
        body: [
          'You want to travel in February. Before that come the holiday bonus, two card statements and the bills of every month.',
          'Can you go? Unless you add it all up in a spreadsheet, you only find out when February comes.',
        ],
      },
      stepsTitle: 'How Nituva solves it',
      steps: [
        { visual: 'shot', shot: 'budgets-tab', crop: true, anim: 'bars-grow', callouts: ['75% of plan', 'Projected months'], title: 'Compare every month with the plan', body: 'The bars show what you spent in past months. The striped bars show the next months, with the bills and installments you already added.', alt: 'The Budgets tab: spending from July to December against the plan, and January to June projected' },
        { visual: 'drawn', drawn: 'forecast', title: 'See the balance on the 31st of every month', body: 'Go to any month ahead and see the balance on its last day, with the bills and statements still to come.' },
      ],
      extras: {
        title: 'Also here',
        items: [
          'See 6 or 12 months',
          'How much you saved against the plan, closed months only',
          'Tap a category to see how it went in other months',
          'Foreign currency at today’s rate and at each month’s rate (with Nituva Plus, in version 2.0)',
        ],
      },
      closing: 'installments',
    },
  },

  wallets: {
    pt: {
      kicker: 'Carteiras em outra moeda',
      title: 'Seu dinheiro em dólar, sem misturar com o real',
      metaDescription: 'Seu dinheiro em dólar, sem misturar com o real. Cada carteira tem sua moeda e seu orçamento, e nada é convertido sem você ver.',
      problem: 'Quem recebe em dólar ou guarda dinheiro fora sabe: converter tudo para reais esconde quanto você tem de verdade em cada moeda.',
      heroShot: 'wallets',
      heroAlt: 'Carteiras no Nituva: Principal com R$ 41.105,24 e Wise com US$ 1.702,76, total aproximado de R$ 50.921,82 hoje, com uma barra para cada mês até dezembro',
      story: {
        title: 'Um caso real',
        body: [
          'Você recebe parte do salário em dólar, numa conta Wise. Todo mês, manda uma parte para o Brasil.',
          'Quanto chegou depois da taxa? A cotação do seu banco foi boa? E quanto ainda tem em dólar?',
        ],
      },
      stepsTitle: 'Como o Nituva resolve',
      steps: [
        { visual: 'shot', shot: 'wallet-transfer', anim: 'transfer-type', alt: 'Tela Nova transferência: R$ 5.000,00 da carteira Principal viram US$ 852,30 na Wise, com a cotação de mercado, a tarifa de 0,5% e a cotação usada.', title: 'Transfira com a sua cotação', body: 'Lance a transferência com o valor que saiu, o que chegou e a taxa. O Nituva guarda a sua cotação e mostra a do mercado do lado.' },
        { visual: 'drawn', drawn: 'currencies', title: 'Um orçamento para cada moeda', body: 'Gastos em dólar saem do orçamento em dólar. Nada é convertido sem você pedir. O total em reais é só uma estimativa.' },
      ],
      extras: {
        title: 'Também aqui',
        items: [
          'O total aproximado em reais, na cotação de hoje',
          'Trave a cotação de um lançamento',
          'Cada carteira tem o próprio saldo e histórico',
          'A cotação vem de serviços públicos e não leva dados seus',
        ],
      },
      closing: 'installments',
    },
    en: {
      kicker: 'Wallets in other currencies',
      title: 'Your money in euros, kept apart from your dollars',
      metaDescription: 'Your money in euros, kept apart from your dollars. Each wallet has its own currency and budget, and nothing is converted without you seeing it.',
      problem: 'If you earn or save in another currency, you know: converting everything into one currency hides how much you really have in each.',
      heroShot: 'wallets',
      heroAlt: 'Wallets in Nituva: Main with $5,810.90 and Wise with €1,702.76, an approximate total of $7,651.58 today, with a bar for each month up to December',
      story: {
        title: 'A real case',
        body: [
          'You keep part of your money in euros, in a Wise account. Every month, you move some of it.',
          'How much arrived after the fee? Was your provider’s rate good? And how much is still in euros?',
        ],
      },
      stepsTitle: 'How Nituva solves it',
      steps: [
        { visual: 'shot', shot: 'wallet-transfer', anim: 'transfer-type', alt: 'New transfer screen: $1,000.00 from Main becomes €912.40 in Wise, with the market rate, the 0.5% fee and the rate used.', title: 'Transfer at your own rate', body: 'Add the transfer with the amount sent, the amount received and the fee. Nituva keeps your rate and shows the market rate next to it.' },
        { visual: 'drawn', drawn: 'currencies', title: 'One budget for each currency', body: 'Spending in euros comes out of the euro budget. Nothing is converted unless you ask. The total in dollars is only an estimate.' },
      ],
      extras: {
        title: 'Also here',
        items: [
          'The approximate total in your currency, at today’s rate',
          'Lock the rate of a transaction',
          'Each wallet has its own balance and history',
          'Rates come from public services and carry none of your data',
        ],
      },
      closing: 'installments',
    },
  },

  'pdf-import': {
    pt: {
      kicker: 'Fatura e extrato em PDF',
      title: 'A fatura ou o extrato do banco entra no Nituva em um minuto',
      problem: 'Lançar uma fatura de cartão ou um extrato à mão leva meia hora, e um número trocado estraga o mês inteiro.',
      heroShot: 'pdf-review',
      heroAnim: 'pdf-check',
      heroAlt: 'Tela Revisar importação: as 12 compras da fatura marcadas para entrar, e o aviso de que as linhas batem com o total de R$ 1.799,49.',
      story: {
        title: 'Um caso real',
        body: [
          'A fatura de dezembro do Banco Horizonte Black tem 12 compras. O total é R$ 1.799,49.',
          'Digitar cada linha cansa. E se o total não bater, onde está o erro?',
        ],
      },
      stepsTitle: 'Como o Nituva resolve',
      steps: [
        { visual: 'drawn', drawn: 'pdf-file', title: 'Escolha o PDF que o banco te deu', body: 'Baixe a fatura ou o extrato em PDF no app do banco e abra no Nituva. Se o PDF tem senha, digite a senha. O arquivo é lido no telefone e não vai para lugar nenhum.' },
        { visual: 'drawn', drawn: 'pdf-rows', title: 'Ajuste antes de importar', body: 'Toque numa linha para deixar de fora, segure para renomear. Uma compra em 4/12 cria as 12 parcelas, também as que já passaram, cada uma na fatura do mês dela.' },
        { visual: 'drawn', drawn: 'pdf-extrato', title: 'O extrato traz a conta inteira', body: 'O extrato não tem só o cartão. Salário, Pix, transferências e contas pagas entram juntos, cada um no tipo certo. O Nituva confere tudo com o saldo final.' },
      ],
      extras: {
        title: 'Também aqui',
        items: [
          'Histórico das importações, com cada fatura e extrato que entrou',
          'O Nituva soma as linhas e confere com o total da fatura ou o saldo do extrato',
          'O Nituva reconhece o banco sozinho, e você pode trocar',
          'O app não envia nada: nem o PDF, nem os lançamentos',
        ],
      },
      banks: {
        title: 'Bancos com suporte hoje',
        body: 'Para estes bancos, o Nituva lê a fatura e o extrato em PDF e confere o total.',
        names: ['Nubank', 'Banco do Brasil', 'Caixa', 'C6 Bank'],
        note: 'Outro banco? O Nituva tenta ler o PDF mesmo assim, mas pode errar. Você confere e corrige tudo na revisão antes de importar.',
        invite: 'Quer o seu banco na lista? Limpe um PDF do seu banco na nossa página e mande para nós. A página troca seus dados por dados falsos no seu aparelho, antes de você enviar.',
        cta: 'Limpar e enviar um PDF',
      },
      closing: 'dashboard',
    },
    en: {
      kicker: 'PDF statements',
      title: 'Your bank statement in Nituva in a minute',
      problem: 'Typing a card or bank statement by hand takes half an hour, and one wrong number spoils the whole month.',
      heroShot: 'pdf-review',
      heroAnim: 'pdf-check',
      heroAlt: 'Review import screen: all 12 purchases from the statement checked to be added, and a note that the rows match the $1,184.41 total.',
      story: {
        title: 'A real case',
        body: [
          'The December statement from Northwind Gold has 12 purchases. The total is $1,184.41.',
          'Typing every row is tiring. And if the total does not match, where is the mistake?',
        ],
      },
      stepsTitle: 'How Nituva solves it',
      steps: [
        { visual: 'drawn', drawn: 'pdf-file', title: 'Pick the PDF your bank gave you', body: 'Download the card or bank statement as a PDF from your bank’s app and open it in Nituva. If the PDF has a password, type it. The file is read on the phone and goes nowhere.' },
        { visual: 'drawn', drawn: 'pdf-rows', title: 'Adjust it before you import', body: 'Tap a row to leave it out, hold it to rename it. A purchase marked 4/12 creates all 12 installments, the past ones too, each on its own month’s statement.' },
        { visual: 'drawn', drawn: 'pdf-extrato', title: 'A bank statement brings the whole account', body: 'A bank account statement is more than the card. Salary, transfers and paid bills come in together, each as the right type. Nituva checks it all against the closing balance.' },
      ],
      extras: {
        title: 'Also here',
        items: [
          'An import history, with every statement that came in',
          'Nituva adds up the rows and checks them against the card total or the closing balance',
          'Nituva recognizes the bank on its own, and you can change it',
          'The app sends nothing: not the PDF, not the entries',
        ],
      },
      banks: {
        title: 'Banks supported today',
        body: 'For these Brazilian banks, Nituva reads the card and bank account statement PDF and checks the total.',
        names: ['Nubank', 'Banco do Brasil', 'Caixa', 'C6 Bank'],
        note: 'Another bank? Nituva still tries to read the PDF, but it can make mistakes. You check and fix everything on the review screen before you import.',
        invite: 'Want your bank on the list? Clean a PDF from your bank on our page and send it to us. The page swaps your data for fake data on your device, before you send anything.',
        cta: 'Clean and send a PDF',
      },
      closing: 'dashboard',
    },
  },

  categories: {
    pt: {
      kicker: 'Categorias suas',
      title: 'As categorias da sua vida, não as de um app',
      problem: 'Ração, café da padaria, plantas. Se nenhuma categoria serve, tudo vai para “Outros”, e “Outros” não diz nada.',
      heroShot: 'category-picker',
      heroAlt: 'Seletor de categorias do Nituva: as suas categorias Pet, Café e Plantas acima das categorias padrão',
      story: {
        title: 'Um caso real',
        body: [
          'Você tem dois gatos. Ração, areia e veterinário custam mais de R$ 400,00 por mês.',
          'Sem uma categoria “Pet”, esse dinheiro some entre Mercado e Saúde, e você nunca vê o total.',
        ],
      },
      stepsTitle: 'Como o Nituva resolve',
      steps: [
        { visual: 'shot', shot: 'category-new', anim: 'color-pick', alt: 'Tela Nova categoria: nome Pet, ícone de pata e a cor laranja escolhida.', title: 'Crie a categoria com nome, ícone e cor', body: 'Escolha entre 180 ícones, em grupos e com busca. A categoria nova aparece no topo da lista, acima das padrão.' },
        { visual: 'drawn', drawn: 'catuse', title: 'Use em tudo, como as padrão', body: 'Use a categoria nova nos lançamentos e nas alocações do orçamento. Agora o gasto com o gato tem um total só dele.' },
      ],
      extras: {
        title: 'Também aqui',
        items: [
          'Oculte as categorias que você não usa',
          'Uma categoria com lançamentos não é excluída por engano',
          'Ícones e cores iguais no iPhone e no Android',
          'Busca por nome na lista de categorias',
        ],
      },
      closing: 'installments',
    },
    en: {
      kicker: 'Your own categories',
      title: 'The categories of your life, not of an app',
      problem: 'Pet food, the coffee shop, plants. If no category fits, it all goes into “Other”, and “Other” tells you nothing.',
      heroShot: 'category-picker',
      heroAlt: 'The Nituva category picker: your own categories Pets, Coffee and Plants above the default ones',
      story: {
        title: 'A real case',
        body: [
          'You have two cats. Food, litter and the vet cost more than $80 a month.',
          'Without a “Pets” category, that money hides between Groceries and Healthcare, and you never see the total.',
        ],
      },
      stepsTitle: 'How Nituva solves it',
      steps: [
        { visual: 'shot', shot: 'category-new', anim: 'color-pick', alt: 'New category screen: the name Pets, a paw icon and the orange color picked.', title: 'Create a category with a name, icon and color', body: 'Pick from 180 icons, in groups and with search. The new category goes to the top of the list, above the default ones.' },
        { visual: 'drawn', drawn: 'catuse', title: 'Use it everywhere, like the default ones', body: 'Use the new category in transactions and in budget allocations. Now the cats have a total of their own.' },
      ],
      extras: {
        title: 'Also here',
        items: [
          'Hide the categories you do not use',
          'A category with transactions cannot be deleted by mistake',
          'The same icons and colors on iPhone and Android',
          'Search by name in the category list',
        ],
      },
      closing: 'installments',
    },
  },

  sync: {
    pt: {
      kicker: 'Sincronização',
      title: 'Seu iPhone e seu Android com os mesmos dados, na sua nuvem',
      problem: 'Quase todo app sincroniza guardando seus dados num servidor da empresa. O Nituva não tem servidor, e não quer ter.',
      heroShot: SYNC_LIVE ? 'sync-first' : undefined,
      heroAnim: SYNC_LIVE ? 'sync-loop' : undefined,
      heroAlt: SYNC_LIVE ? 'Tela Trazendo seus dados do iCloud: 1.200 de 2.347 itens, com a barra de progresso e o aviso para manter o Nituva aberto.' : undefined,
      story: {
        title: (SYNC_LIVE ? 'Um caso real' : 'Como vai ser'),
        body: [
          'Você usa o Nituva no iPhone, e alguém da casa usa no Android. Ou você troca de telefone.',
          (SYNC_LIVE ? 'A cópia dos seus dados fica na sua própria conta: no iCloud, no Google Drive, ou nos dois. O Nituva não vê essa cópia.' : 'A cópia dos seus dados vai ficar na sua própria conta, no iCloud ou no Google Drive. O Nituva não vê essa cópia.'),
        ],
      },
      stepsTitle: (SYNC_LIVE ? 'Como o Nituva resolve' : 'O plano'),
      steps: [
        { visual: 'drawn', drawn: 'sync', title: 'iPhone e Android, sem servidor no meio', body: 'Com o Google Drive, um iPhone e um Android usam a mesma cópia. Ela fica numa pasta do app na sua conta.' },
        ...(SYNC_LIVE ? [
          { visual: 'drawn', drawn: 'sync-clouds', title: 'Uma nuvem ou as duas', body: 'No iPhone, ligue o iCloud, o Google Drive, ou os dois. Se uma nuvem falhar, o Nituva continua com a outra e tenta de novo mais tarde. Sem sincronização, tudo fica só no telefone.' },
          { visual: 'drawn', drawn: 'sync-lock', title: 'Continua com o app fechado', body: 'A primeira sincronização pode ter milhares de itens. A tela de bloqueio mostra o progresso. No iOS 26, ela continua mesmo depois que você fecha o app.' },
        ] as Step[] : [
          { visual: 'drawn', drawn: 'cloud-choice', title: 'Você escolhe onde guardar', body: 'iCloud, Google Drive, ou nenhum dos dois. Sem sincronização, tudo continua só no telefone, como hoje.' },
        ] as Step[]),
      ],
      extras: {
        title: (SYNC_LIVE ? 'Também aqui' : 'O que já está decidido'),
        items: SYNC_LIVE ? [
          'Faz parte do Nituva Plus',
          'Um aparelho que já tem dados pergunta antes de juntar com a nuvem, e guarda um backup',
          'Avisos claros quando a nuvem pede uma pausa, o login expira ou o espaço acaba',
          'Nenhum servidor do Nituva guarda os seus dados',
          'A cópia fica numa pasta só do app, longe dos seus arquivos',
        ] : [
          'Vai fazer parte do Nituva Plus',
          'Nenhum servidor do Nituva guarda os seus dados',
          'A cópia fica numa pasta só do app, longe dos seus arquivos',
        ],
      },
      closing: 'installments',
    },
    en: {
      kicker: 'Sync',
      title: 'Your iPhone and your Android with the same data, in your own cloud',
      problem: 'Almost every app syncs by keeping your data on the company’s server. Nituva has no server, and does not want one.',
      heroShot: SYNC_LIVE ? 'sync-first' : undefined,
      heroAnim: SYNC_LIVE ? 'sync-loop' : undefined,
      heroAlt: SYNC_LIVE ? 'Bringing your data from iCloud screen: 1,200 of 2,347 items, with a progress bar and a note to keep Nituva open.' : undefined,
      story: {
        title: (SYNC_LIVE ? 'A real case' : 'How it will work'),
        body: [
          'You use Nituva on an iPhone, and someone at home uses it on Android. Or you get a new phone.',
          (SYNC_LIVE ? 'The copy of your data stays in your own account: in iCloud, in Google Drive, or in both. Nituva cannot see that copy.' : 'The copy of your data will stay in your own account, in iCloud or Google Drive. Nituva cannot see that copy.'),
        ],
      },
      stepsTitle: (SYNC_LIVE ? 'How Nituva solves it' : 'The plan'),
      steps: [
        { visual: 'drawn', drawn: 'sync', title: 'iPhone and Android, no server in between', body: 'With Google Drive, an iPhone and an Android phone use the same copy. It stays in an app folder in your account.' },
        ...(SYNC_LIVE ? [
          { visual: 'drawn', drawn: 'sync-clouds', title: 'One cloud or both', body: 'On iPhone, turn on iCloud, Google Drive, or both. If one cloud fails, Nituva keeps going with the other and tries again later. Without sync, everything stays only on the phone.' },
          { visual: 'drawn', drawn: 'sync-lock', title: 'It keeps going with the app closed', body: 'The first sync can have thousands of items. The lock screen shows the progress. On iOS 26, it keeps going even after you close the app.' },
        ] as Step[] : [
          { visual: 'drawn', drawn: 'cloud-choice', title: 'You choose where to keep it', body: 'iCloud, Google Drive, or neither. Without sync, everything stays only on the phone, as it does today.' },
        ] as Step[]),
      ],
      extras: {
        title: (SYNC_LIVE ? 'Also here' : 'What is already decided'),
        items: SYNC_LIVE ? [
          'Part of Nituva Plus',
          'A device that already has data asks before it joins the cloud, and keeps a backup',
          'Clear notices when a cloud asks for a pause, a sign-in expires or storage is full',
          'No Nituva server keeps your data',
          'The copy stays in a folder for the app only, away from your files',
        ] : [
          'It will be part of Nituva Plus',
          'No Nituva server keeps your data',
          'The copy stays in a folder for the app only, away from your files',
        ],
      },
      closing: 'installments',
    },
  },

  // HIDDEN PREVIEW (Arthur, 2026-12-12). Family groups are not in the app yet: iPhone/iPad (iCloud) first,
  // Android later; iPhone groups work on iCloud or Google Drive. Facts from docs/family-groups-plan.md and Arthur's picks of 2026-12-10/11.
  groups: {
    pt: {
      kicker: 'Grupos da família',
      title: 'Um orçamento da casa, cada um no seu celular',
      problem: 'Numa casa, o dinheiro é de todos, mas cada um anota num lugar. No fim do mês ninguém sabe quanto já foi gasto.',
      heroShot: 'group-members',
      heroAlt: 'Tela Detalhes do grupo: o grupo Casa, com Jack como dono, Ana como Membro padrão, Pedro com Acesso total e Bia em Só ver',
      story: {
        title: 'Como vai ser',
        body: [
          'Você cria um grupo e convida quem mora com você. Cada pessoa usa o Nituva no próprio celular.',
          'Os lançamentos e orçamentos do grupo ficam na sua nuvem, não num servidor do Nituva. Os seus lançamentos pessoais continuam só seus.',
        ],
      },
      stepsTitle: 'O plano',
      steps: [
        { visual: 'shot', shot: 'group-budget', alt: 'Tela inicial no grupo Casa: orçamento de dezembro com R$ 3.992,72 usados e as alocações do grupo, como Compras', title: 'Um orçamento para a casa', body: 'Mercado, contas e lazer num só lugar. Cada pessoa lança o que gastou, e todos veem quanto ainda cabe no mês.' },
        { visual: 'shot', shot: 'group-activity', alt: 'Tela Notificações: Ana adicionou Mercado, Pedro pagou a fatura do Cartão da casa e Bia entrou em Casa', title: 'Todo mundo fica sabendo', body: 'Quando alguém lança, muda ou apaga algo no grupo, as outras pessoas recebem um aviso.' },
        { visual: 'shot', shot: 'group-history', alt: 'Detalhes de um lançamento do grupo: adicionado por Ana, Pedro mudou o valor de R$ 180,00 para R$ 214,50 e Ana mudou o nome', title: 'Veja quem mudou o quê', body: 'Cada lançamento do grupo mostra quem adicionou e cada mudança depois, com o valor de antes e o de agora.' },
      ],
      extras: {
        title: 'O que já está decidido',
        items: [
          'Faz parte do plano Família: você e mais 5 pessoas',
          'Só quem cria o grupo paga. Quem entra não paga nada',
          'Você escolhe o acesso de cada pessoa: Só ver, Membro padrão ou Acesso total',
          'Seus lançamentos pessoais só entram no grupo se você quiser',
          'Primeiro no iPhone e no iPad, pelo iCloud ou pelo Google Drive. Android depois',
        ],
      },
      closing: 'allocations',
    },
    en: {
      kicker: 'Family groups',
      title: 'One budget for the home, each on their own phone',
      problem: 'At home the money belongs to everyone, but each person writes it down somewhere else. At the end of the month nobody knows how much is gone.',
      heroShot: 'group-members',
      heroAlt: 'Group Details screen: the Home group, with Jack as owner, Sam as Member default, Alex with Full access and Mia as View only',
      story: {
        title: 'How it will work',
        body: [
          'You make a group and invite the people you live with. Each person uses Nituva on their own phone.',
          'The group’s entries and budgets stay in your cloud, not on a Nituva server. Your personal entries stay yours.',
        ],
      },
      stepsTitle: 'The plan',
      steps: [
        { visual: 'shot', shot: 'group-budget', alt: 'Home screen in the Home group: the December budget with $3,992.72 used and the group allocations, such as Groceries', title: 'One budget for the home', body: 'Groceries, bills and fun in one place. Each person adds what they spent, and everyone sees how much still fits in the month.' },
        { visual: 'shot', shot: 'group-activity', alt: 'Notifications screen: Sam added Groceries, Alex paid the Home card statement and Mia joined Home', title: 'Everyone stays in the loop', body: 'When someone adds, changes or deletes something in the group, the others get a notice.' },
        { visual: 'shot', shot: 'group-history', alt: 'Details of a group entry: added by Sam, Alex changed the amount from $180.00 to $214.50 and Sam changed the name', title: 'See who changed what', body: 'Each group entry shows who added it and every change after, with the old value and the new one.' },
      ],
      extras: {
        title: 'What is already decided',
        items: [
          'Part of the Family plan: you and 5 more people',
          'Only the person who makes the group pays. People who join pay nothing',
          'You choose each person’s access: View only, Member default or Full access',
          'Your personal entries go into the group only if you want',
          'First on iPhone and iPad, through iCloud or Google Drive. Android later',
        ],
      },
      closing: 'allocations',
    },
  },
};
