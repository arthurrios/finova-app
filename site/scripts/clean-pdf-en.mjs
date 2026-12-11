// Builds the English PDF cleaner (public/clean-pdf/en.html, served at /clean-pdf/en) from the
// Portuguese page (public/clean-pdf/index.html). Runs before `next build`, so the two pages never
// drift apart. Every pair must match: if the Portuguese page changes, this script fails and says
// which text it could not find. The cleaning code itself is not touched: only text people read.
// The Portuguese bank words the cleaner looks for (PIX, SALDO, "agência"...) stay as they are.
import { readFileSync, writeFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const dir = join(dirname(fileURLToPath(import.meta.url)), '..', 'public', 'clean-pdf');
let html = readFileSync(join(dir, 'index.html'), 'utf8');

/** [Portuguese, English, how many times it must appear (default 1)] */
const PAIRS = [
  ['<html lang="pt-BR">', '<html lang="en">'],
  ['<title>Limpar um PDF de banco · Nituva</title>', '<title>Clean a bank PDF · Nituva</title>'],
  ['<a class="lang" href="/clean-pdf/en" hreflang="en" lang="en">English</a>', '<a class="lang" href="/clean-pdf" hreflang="pt-BR" lang="pt-BR">Português</a>'],

  // Hero
  ['<p class="kicker">Adicione seu banco ao Nituva</p>', '<p class="kicker">Add your bank to Nituva</p>'],
  ['<h1>Limpar um PDF de banco</h1>', '<h1>Clean a bank PDF</h1>'],
  ['Esta página troca seus dados pessoais, os nomes e os valores do seu extrato ou fatura por dados falsos. Depois você salva um PDF limpo e manda para nós. Com ele, podemos adicionar o seu banco à importação de PDF do Nituva.',
    'This page swaps your personal data, the names and the amounts in your bank statement or card bill for fake data. Then you save a clean PDF and send it to us. With it, we can add your bank to Nituva’s PDF import. Today, Nituva reads PDFs from Brazilian banks.'],
  ['Tudo acontece neste aparelho. O seu PDF não é enviado para lugar nenhum.', 'Everything happens on this device. Your PDF is not sent anywhere.'],

  // Step 1
  ['<h2 id="s1">1. Escolha o PDF</h2>', '<h2 id="s1">1. Pick the PDF</h2>'],
  ['<label for="pw">Este PDF tem senha</label>', '<label for="pw">This PDF has a password</label>'],
  ['A senha fica só na memória desta página. Ela não é salva.', 'The password stays only in this page’s memory. It is not saved.'],
  ['<h2 id="s2">O que a página troca sozinha</h2>', '<h2 id="s2">What the page swaps on its own</h2>'],
  ['<li>Seu nome, endereço e cidade, e nomes de pessoas em PIX e TED.</li>', '<li>Your name, address and city, and the names of people in PIX and TED transfers.</li>'],
  ['<li>Nomes de lojas e empresas. A mesma loja ganha sempre o mesmo nome falso, também nas suas outras faturas.</li>', '<li>Names of shops and companies. The same shop always gets the same fake name, also in your other bills.</li>'],
  ['<li>CPF, cartão, agência, conta, CEP, telefone e e-mail.</li>', '<li>CPF, card, branch, account, postal code, phone and email.</li>'],
  ['<li>Todos os valores em R$.</li>', '<li>All amounts in R$.</li>'],
  ['<li>Imagens (logo, QR code, código de barras), que podem ter dados seus.</li>', '<li>Images (logo, QR code, barcode), which can hold your data.</li>'],
  ['Ficam: o layout do banco, as datas, "parcela 3/10" e palavras como PIX, COMPRA, TOTAL e SALDO, porque o Nituva precisa delas para ler o PDF.',
    'These stay: the bank’s layout, the dates, "parcela 3/10" and words like PIX, COMPRA, TOTAL and SALDO, because Nituva needs them to read the PDF.'],
  ['<summary>Opcional: esconder mais alguma palavra</summary>', '<summary>Optional: hide more words</summary>'],
  ['Uma por linha. Só se, ao conferir, alguma palavra sua ainda aparecer.', 'One per line. Only if, when you check, a word of yours still shows.'],

  // Step 2
  ['<h2 id="s2b">2. Valores</h2>', '<h2 id="s2b">2. Amounts</h2>'],
  ['Escolha como trocar os valores em R$.', 'Choose how to swap the R$ amounts.'],
  ['<strong>Valores aleatórios (recomendado)</strong>', '<strong>Random amounts (recommended)</strong>'],
  ['Cada lançamento ganha um valor novo, e totais e saldos são refeitos. Ninguém descobre os valores reais. A página confere os saldos e avisa se algo não bateu.',
    'Each entry gets a new amount, and totals and balances are recalculated. Nobody can find the real amounts. The page checks the balances and tells you if something does not add up.'],
  ['<strong>Multiplicar todos pelo mesmo número</strong>', '<strong>Multiply all by the same number</strong>'],
  ['Os totais sempre batem, mas quem quiser consegue descobrir os valores reais. Use só se a primeira opção avisar que algo não bateu.',
    'The totals always add up, but someone who tries can find the real amounts. Use it only if the first option says something did not add up.'],
  ['id="run" disabled>Limpar o PDF</button>', 'id="run" disabled>Clean the PDF</button>'],
  ['<span class="hint" id="runHint">Escolha um PDF primeiro.</span>', '<span class="hint" id="runHint">Pick a PDF first.</span>'],

  // Step 3
  ['<h2 id="s3">3. Confira e salve</h2>', '<h2 id="s3">3. Check and save</h2>'],
  ['<strong>Confira estas linhas antes de salvar.</strong> Elas costumam ter nomes de pessoas. Se ainda aparecer algum nome real, coloque-o em "Opcional: esconder mais alguma palavra" e clique em Limpar de novo.',
    '<strong>Check these lines before you save.</strong> They often hold people’s names. If a real name still shows, put it in "Optional: hide more words" and click Clean again.'],
  ['<label for="pageSel">Página</label>', '<label for="pageSel">Page</label>'],
  ['<figcaption>Original (só neste aparelho)</figcaption>', '<figcaption>Original (only on this device)</figcaption>'],
  ['<figcaption>Limpo (o que você vai mandar)</figcaption>', '<figcaption>Clean (what you will send)</figcaption>'],
  ['<summary>Ler todo o texto do PDF limpo</summary>', '<summary>Read all the text of the clean PDF</summary>'],
  ['id="save" disabled>Salvar PDF limpo</button>', 'id="save" disabled>Save clean PDF</button>'],

  // Step 4
  ['<h2 id="s4">4. Mande o PDF limpo para nós</h2>', '<h2 id="s4">4. Send the clean PDF to us</h2>'],
  ['Envie o PDF limpo para <a href="mailto:contact@nituva.com?subject=Novo%20banco%20para%20o%20Nituva">contact@nituva.com</a>. Diga o nome do banco e se é fatura do cartão ou extrato da conta.',
    'Email the clean PDF to <a href="mailto:contact@nituva.com?subject=New%20bank%20for%20Nituva">contact@nituva.com</a>. Tell us the bank’s name and if it is a card bill or a bank account statement.'],
  ['Mande só o PDF limpo, nunca o original. Usamos o arquivo só para ensinar o Nituva a ler o layout do seu banco.',
    'Send only the clean PDF, never the original. We use the file only to teach Nituva to read your bank’s layout.'],

  // Source and licence
  ['<h2 id="s5">Código-fonte e licença</h2>', '<h2 id="s5">Source code and licence</h2>'],
  ['Esta ferramenta usa o MuPDF (Artifex, licença AGPL-3.0). Por isso o código desta página também é AGPL-3.0, e você pode ler tudo abaixo.',
    'This tool uses MuPDF (Artifex, AGPL-3.0 licence). So the code of this page is AGPL-3.0 too, and you can read all of it below.'],
  ['Licença: <a href="https://www.gnu.org/licenses/agpl-3.0.html"', 'Licence: <a href="https://www.gnu.org/licenses/agpl-3.0.html"'],
  ['Também usa pdf.js (Apache-2.0) e pdf-lib (MIT). O código dessas bibliotecas é baixado do jsDelivr, em versões fixas e com verificação de integridade (o navegador recusa um arquivo alterado); o programa do MuPDF vem junto com esta página. Seu PDF e o texto dele nunca são enviados a nenhum servidor.',
    'It also uses pdf.js (Apache-2.0) and pdf-lib (MIT). The code of these libraries comes from jsDelivr, in fixed versions with an integrity check (the browser refuses a changed file); the MuPDF program comes with this page. Your PDF and its text are never sent to any server.'],
  ['<summary>Ver o código-fonte desta página</summary>', '<summary>See this page’s source code</summary>'],
  ['aria-label="Arquivo"', 'aria-label="File"'],

  // Messages from the script
  ['"Uma biblioteca desta página não passou na verificação de segurança e foi bloqueada. Nada foi processado. Tente de novo em outro navegador."',
    '"A library on this page failed its security check and was blocked. Nothing was processed. Try again in another browser."'],
  ['`Pronto: ${state.name}` : "Escolha um PDF primeiro."', '`Ready: ${state.name}` : "Pick a PDF first."'],
  ['"Limpando…"', '"Cleaning…"', 2],
  ['"Carregando o leitor de PDF (10 MB, só na primeira vez)…"', '"Loading the PDF reader (10 MB, only the first time)…"'],
  ['"Senha errada. Tente de novo. (Inter: os 6 primeiros dígitos do CPF.)"', '"Wrong password. Try again. (Inter: the first 6 digits of the CPF.)"'],
  ['"Digite a senha e clique em Limpar. Ela fica só na memória desta página."', '"Type the password and click Clean. It stays only in this page’s memory."'],
  ['"Precisa da senha."', '"The password is needed."'],
  ['"Não deu para ler este arquivo. Ele é mesmo um PDF?"', '"This file could not be read. Is it really a PDF?"'],
  ['"Este PDF é só imagem (escaneado). Não há texto para limpar, então ele não serve. Baixe o PDF direto do app ou site do banco."',
    '"This PDF is only images (scanned). There is no text to clean, so it cannot be used. Download the PDF straight from the bank’s app or website."'],
  ['`Ainda encontrei ${r.leaksFound.length} dado(s) pessoal(is) no PDF limpo. Não salve. Coloque essas palavras em "Opcional: esconder mais alguma palavra" e clique em Limpar de novo.`',
    '`I still found ${r.leaksFound.length} piece(s) of personal data in the clean PDF. Do not save it. Put these words in "Optional: hide more words" and click Clean again.`'],
  ['`Troquei ${s.hiddenValues} dado(s) pessoal(is) diferente(s) e ${s.replaced.money ?? 0} valor(es). Conferi o arquivo novo inteiro: nada do que troquei aparece nele. Nomes de pessoas e lojas foram trocados sozinhos. Leia o texto abaixo para conferir.`',
    '`I swapped ${s.hiddenValues} different piece(s) of personal data and ${s.replaced.money ?? 0} amount(s). I checked the whole new file: nothing I swapped shows in it. Names of people and shops were swapped on their own. Read the text below to check.`'],
  ['" Aviso: este aparelho não rodou o leitor completo, então usei a versão simples: o PDF limpo é uma página branca só com o texto."',
    '" Note: this device could not run the full reader, so I used the simple version: the clean PDF is a white page with only the text."'],
  ['` O PDF mantém o layout do banco. Removi ${s.imagesRemoved} imagem(ns) (logos, QR codes, códigos de barras)${s.paymentSlipPagesWiped ? ` e os desenhos de ${s.paymentSlipPagesWiped} página(s) de boleto/Pix` : ""}.`',
    '` The PDF keeps the bank’s layout. I removed ${s.imagesRemoved} image(s) (logos, QR codes, barcodes)${s.paymentSlipPagesWiped ? ` and the drawings on ${s.paymentSlipPagesWiped} boleto/Pix page(s)` : ""}.`'],
  ['` Atenção: os saldos linha a linha batiam no original (${ch.original.ok} de ${ch.original.checked}) e não batem no limpo (${ch.clean.ok} de ${ch.clean.checked}). Tente a opção "Multiplicar todos pelo mesmo número".`',
    '` Warning: the line-by-line balances added up in the original (${ch.original.ok} of ${ch.original.checked}) and do not in the clean one (${ch.clean.ok} of ${ch.clean.checked}). Try the option "Multiply all by the same number".`'],
  ['` Atenção: ${s.pagesWithoutText} página(s) são imagem e ficaram em branco.`', '` Warning: ${s.pagesWithoutText} page(s) are images and were left blank.`'],
  ['`— página ${i + 1} —\\n${t}`', '`— page ${i + 1} —\\n${t}`'],
  ['"Prévia indisponível (PDF com senha)"', '"Preview not available (PDF with a password)"'],
  ['"Não deu para abrir este arquivo aqui."', '"This file could not be opened here."'],
  ['"-limpo.pdf"', '"-clean.pdf"'],
  ['"Salvo."', '"Saved."'],
  ['"Você cancelou. Clique de novo para salvar."', '"You cancelled. Click again to save."'],
  ['"Este app não salva arquivos. Abra a página num navegador ou computador."', '"This app does not save files. Open the page in a browser or on a computer."'],
  ['"Não deu para salvar aqui. Tente de novo daqui a pouco."', '"Could not save here. Try again in a moment."'],
  ['"Salvo na pasta de downloads."', '"Saved in your downloads folder."'],
  ['"Salvar não funciona nesta visualização. Abra a mesma página no site do Nituva e limpe o PDF lá: "',
    '"Saving does not work in this view. Open the same page on the Nituva website and clean the PDF there: "'],

  // Labels of personal data that the leak check lists
  ['card: "cartão", account: "agência ou conta"', 'card: "card", account: "branch or account"'],
  ['phone: "telefone", email: "e-mail", "long-number": "número longo", term: "palavra da lista"', 'phone: "phone", email: "email", "long-number": "long number", term: "word from your list"'],
  ['`${leakLabel(original, rules)}, dentro do arquivo`', '`${leakLabel(original, rules)}, inside the file`'],
];

const missing = [];
for (const [pt, en, times = 1] of PAIRS) {
  const n = html.split(pt).length - 1;
  if (n !== times) { missing.push(`${n}x (want ${times}): ${pt.slice(0, 90)}`); continue; }
  html = html.split(pt).join(en);
}
if (missing.length) {
  console.error('clean-pdf-en: the Portuguese page changed; update scripts/clean-pdf-en.mjs:\n  ' + missing.join('\n  '));
  process.exit(1);
}
// New Portuguese text added to the page would pass the check above and ship untranslated. So scan
// the English page for Portuguese outside the cleaning code (words.mjs up to the page script keeps
// Portuguese bank words on purpose) and outside comments.
const lines = html.split('\n');
const coreStart = lines.findIndex((l) => l.startsWith('// words.mjs'));
const pageScript = lines.findIndex((l) => l.includes('const BLOCKED')) - 40;
const PT = /[ãõçáéíóúâêô]|\b(não|você|página|limpo|escolha|valor(es)?|dados?|salvar|senha|arquivo|abrir|lançamentos?|clique|banco)\b/i;
const ALLOWED = ['Português'];
const leftovers = lines.flatMap((l, i) => {
  if (coreStart >= 0 && i >= coreStart && i < pageScript) return [];
  const t = l.trim();
  if (t.startsWith('//') || t.startsWith('/*') || t.startsWith('*')) return [];
  const rest = ALLOWED.reduce((s, w) => s.split(w).join(''), l);
  return PT.test(rest) ? [`line ${i + 1}: ${t.slice(0, 90)}`] : [];
});
if (leftovers.length) {
  console.error('clean-pdf-en: Portuguese left on the English page; add these to PAIRS:\n  ' + leftovers.join('\n  '));
  process.exit(1);
}
writeFileSync(join(dir, 'en.html'), html);
console.log(`clean-pdf-en: wrote public/clean-pdf/en.html (${PAIRS.length} texts translated)`);
