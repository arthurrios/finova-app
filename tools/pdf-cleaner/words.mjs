// words.mjs — automatic name hiding for the Finova PDF cleaner.
//
// The friend types nothing. Every word is replaced by a fake word UNLESS it is on this list of
// statement vocabulary (labels, payment rails, months, bank names, small function words). So
// people's names, streets, cities and merchant names are all replaced, including names nobody
// thought to type. The list errs on the side of replacing: an unknown label becomes a fake word,
// which costs a little realism; an unknown name staying would cost privacy.
//
// The same real word always becomes the same fake word for one key. The page keeps its key in
// the browser, so one friend's faturas stay consistent with each other (the same store keeps the
// same fake name across months, which the installment matching needs). Without the key, nobody
// can map a fake word back: it is a keyed hash, not a fixed table.

export const VOCABULARY = new Set(`
a o as os e é de da do das dos em no na nos nas ao aos à às um uma uns umas para pra por pelo pela
pelos pelas com sem sob sobre até ate entre desde após apos ou se que seu sua seus suas meu minha
este esta estes estas esse essa desta deste nesta neste dessa desse nessa nesse isto isso aqui
mais menos não nao sim já ja também tambem só so cada todo toda todos todas outro outra outros
outras qualquer quando onde como qual quais quanto total subtotal totais
data datas dia dias mês mes meses ano anos hora horas período periodo referência referencia
emissão emissao emitido emitida gerado gerada impresso impressa página pagina pág pag folha
de valor valores saldo saldos anterior atual final inicial disponível disponivel bloqueado
bloqueada limite limites crédito credito créditos creditos débito debito débitos debitos
entrada entradas saída saida saídas saidas lançamento lancamento lançamentos lancamentos
movimentação movimentacao movimentações movimentacoes histórico historico descrição descricao
documento documentos doc número numero nº no n nr n° identificação identificacao categoria
fatura faturas extrato extratos conta contas corrente correntes poupança poupanca pagamento
pagamentos pagar pago paga pague recebido recebida recebidos receber enviado enviada enviados
transferência transferencia transferências transferencias transf trans pix ted tef dda boleto
boletos compra compras parcela parcelas parc parcelado parcelada parceladas parcelamento
parcelamentos à vista vista saque saques depósito deposito depósitos depositos tarifa tarifas
anuidade anuidades juros multa multas encargo encargos iof cet rotativo financiamento estorno
estornos estornado estornada cancelamento cancelado cancelada devolução devolucao ajuste ajustes
crédito pagamento mínimo minimo máximo maximo vencimento vencimentos venc vence vencida vencido
fechamento fecha fechada melhor próxima proxima próximas proximas próximo proximo próximos
proximos futuros futuras futuro futura agendamento agendamentos agendado agendada resumo
detalhes detalhe informações informacoes informação informacao importante atenção atencao aviso
avisos observação observacao observações observacoes demonstrativo cartão cartao cartões
cartoes virtual virtuais físico fisico adicional adicionais titular titulares dependente nome
cliente portador pagador pagadora sacado sacador beneficiário beneficiario beneficiária
beneficiaria favorecido favorecida remetente destinatário destinatario cedente endereço endereco
cep cpf cnpj rg agência agencia ag cc ag. dv dígito digito chave aleatória aleatoria telefone
celular email exemplo com br www http https site app aplicativo central atendimento sac ouvidoria
internacional internacionais nacional nacionais exterior dólar dolar dólares dolares usd brl
eur euro euros real reais cotação cotacao câmbio cambio conversão conversao moeda taxa taxas
rendimento rendimentos aplicação aplicacao aplicações aplicacoes resgate resgates investimento
investimentos cdb cdi lci lca tesouro selic fundo fundos ações acoes bolsa dividendos proventos
salário salario salarios salários folha remuneração remuneracao benefício beneficio inss fgts
débito automático automatico automática automatica recorrente assinatura assinaturas cobrança
cobranca cobranças cobrancas código codigo barras linha digitável digitavel autenticação
autenticacao mecânica mecanica ficha compensação compensacao qr code copia cola instituição
instituicao local pagável pagavel preferencialmente qualquer banco bancos bancário bancario
financeira financeiro s.a sa ltda me eireli epp cia companhia
janeiro fevereiro março marco abril maio junho julho agosto setembro outubro novembro dezembro
jan fev mar abr mai jun jul ago set out nov dez segunda terça terca quarta quinta sexta sábado
sabado domingo hoje ontem
btg pactual nubank nu pagamentos brasil bb itaú itau unibanco bradesco santander caixa econômica
economica federal inter c6 original safra sicoob sicredi banrisul mercado pago picpay neon next
pan bmg visa mastercard master elo amex american express hipercard
oculto
loja lojas posto postos supermercado supermercados farmácia farmacia drogaria restaurante
restaurantes padaria lanchonete bar academia estacionamento pedágio pedagio combustível
combustivel
finova test fixture cleaner pdf
rua av avenida travessa alameda praça praca rodovia estrada bairro cidade estado uf apto apartamento
bloco casa sala andar lote quadra
`.split(/\s+/).filter(Boolean).map((w) => w.normalize("NFD").replace(/[̀-ͯ]/g, "").toLowerCase()));

const foldWord = (w) => w.normalize("NFD").replace(/[̀-ͯ]/g, "").toLowerCase();

function fnv1a(text) {
  let h = 0x811c9dc5;
  for (let i = 0; i < text.length; i++) {
    h ^= text.charCodeAt(i);
    h = Math.imul(h, 0x01000193) >>> 0;
  }
  return h >>> 0;
}

const CONS = "bcdfgjklmnprstvz";
const VOWELS = "aeiou";

/** A pronounceable fake word with the same length and the same case style as `word`. */
export function fakeWord(word, key) {
  const length = [...word].length;
  for (let salt = 0; ; salt++) {
    let s = fnv1a(`${key}|${salt}|${foldWord(word)}`) || 1;
    const next = () => { s ^= s << 13; s >>>= 0; s ^= s >>> 17; s ^= s << 5; s >>>= 0; return s; };
    let out = "";
    while (out.length < length) {
      out += CONS[next() % CONS.length];
      if (out.length < length) out += VOWELS[next() % VOWELS.length];
    }
    if (out !== foldWord(word) && !VOCABULARY.has(out)) return applyCase(out, word);
  }
}

function applyCase(fake, original) {
  const letters = [...original];
  if (letters.every((c) => c === c.toUpperCase())) return fake.toUpperCase();
  if (letters[0] === letters[0].toUpperCase()) return fake[0].toUpperCase() + fake.slice(1);
  return fake;
}

/** Words to replace: two or more letters, not touching a digit, "@" or "_". */
export const WORD_RE = /(?<![\p{L}\p{N}_@])\p{L}{2,}(?![\p{L}\p{N}_@])/gu;

export function isVocabulary(word) {
  return VOCABULARY.has(foldWord(word));
}
