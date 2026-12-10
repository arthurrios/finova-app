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
celular email exemplo com br www http https site app aplicativo atendimento sac ouvidoria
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
contas compras tarifa tarifas investimento investimentos saúde saude lazer alimentação alimentacao
transporte transportes educação educacao viagem viagens outros outras serviço servico serviços
servicos vestuário vestuario roupas pets presentes doações doacoes doação doacao impostos imposto
seguro seguros assinaturas moradia beleza cuidados pessoais eletrônicos eletronicos mercados
supermercados receita federal
`.split(/\s+/).filter(Boolean).map((w) => w.normalize("NFD").replace(/[\u0300-\u036f]/g, "").toLowerCase()));

const foldWord = (w) => w.normalize("NFD").replace(/[\u0300-\u036f]/g, "").toLowerCase();

// ---------------------------------------------------------------- keyed hash (HMAC-SHA-256)
// Synchronous, because the rules run synchronously. A plain 32-bit hash would not do: whoever
// gets the file knows one real/fake pair (the friend's own name on the "Titular" line) and could
// brute-force a 32-bit state, then map any common name or store back. HMAC with the page's
// 128-bit random key cannot be reversed that way.

const K = new Uint32Array([
  0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
  0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
  0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
  0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
  0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
  0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
  0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
  0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
]);

export function sha256(bytes) {
  const len = bytes.length;
  const padded = new Uint8Array(((len + 9 + 63) >> 6) << 6);
  padded.set(bytes);
  padded[len] = 0x80;
  const view = new DataView(padded.buffer);
  view.setUint32(padded.length - 8, Math.floor((len * 8) / 2 ** 32));
  view.setUint32(padded.length - 4, (len * 8) >>> 0);
  const h = new Uint32Array([0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a, 0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19]);
  const w = new Uint32Array(64);
  const rotr = (x, n) => (x >>> n) | (x << (32 - n));
  for (let off = 0; off < padded.length; off += 64) {
    for (let i = 0; i < 16; i++) w[i] = view.getUint32(off + i * 4);
    for (let i = 16; i < 64; i++) {
      const s0 = rotr(w[i - 15], 7) ^ rotr(w[i - 15], 18) ^ (w[i - 15] >>> 3);
      const s1 = rotr(w[i - 2], 17) ^ rotr(w[i - 2], 19) ^ (w[i - 2] >>> 10);
      w[i] = (w[i - 16] + s0 + w[i - 7] + s1) >>> 0;
    }
    let [a, b, c, d, e, f, g, hh] = h;
    for (let i = 0; i < 64; i++) {
      const t1 = (hh + (rotr(e, 6) ^ rotr(e, 11) ^ rotr(e, 25)) + ((e & f) ^ (~e & g)) + K[i] + w[i]) >>> 0;
      const t2 = ((rotr(a, 2) ^ rotr(a, 13) ^ rotr(a, 22)) + ((a & b) ^ (a & c) ^ (b & c))) >>> 0;
      hh = g; g = f; f = e; e = (d + t1) >>> 0; d = c; c = b; b = a; a = (t1 + t2) >>> 0;
    }
    h[0] += a; h[1] += b; h[2] += c; h[3] += d; h[4] += e; h[5] += f; h[6] += g; h[7] += hh;
  }
  const out = new Uint8Array(32);
  const ov = new DataView(out.buffer);
  for (let i = 0; i < 8; i++) ov.setUint32(i * 4, h[i]);
  return out;
}

export function hmacSha256(keyBytes, msgBytes) {
  let key = keyBytes.length > 64 ? sha256(keyBytes) : keyBytes;
  const k = new Uint8Array(64); k.set(key);
  const ipad = k.map((x) => x ^ 0x36), opad = k.map((x) => x ^ 0x5c);
  const inner = new Uint8Array(64 + msgBytes.length); inner.set(ipad); inner.set(msgBytes, 64);
  const ih = sha256(inner);
  const outer = new Uint8Array(96); outer.set(opad); outer.set(ih, 64);
  return sha256(outer);
}

const utf8 = (s) => new TextEncoder().encode(s);
const CONS = "bcdfgjklmnprstvz";
const VOWELS = "aeiou";

/** A pronounceable fake word with the same length and the same case style as `word`. */
export function fakeWord(word, key) {
  const length = [...word].length;
  const keyBytes = utf8(String(key));
  for (let salt = 0; ; salt++) {
    let bytes = new Uint8Array(0);
    for (let block = 0; bytes.length < length; block++) {
      const more = hmacSha256(keyBytes, utf8(`fake|${salt}|${block}|${foldWord(word)}`));
      const joined = new Uint8Array(bytes.length + more.length); joined.set(bytes); joined.set(more, bytes.length);
      bytes = joined;
    }
    let out = "";
    for (let i = 0; out.length < length; i++) out += (i % 2 === 0 ? CONS[bytes[i] % CONS.length] : VOWELS[bytes[i] % VOWELS.length]);
    if (out !== foldWord(word) && !VOCABULARY.has(out)) return applyCase(out, word);
  }
}

function applyCase(fake, original) {
  const letters = [...original];
  if (letters.every((c) => c === c.toUpperCase())) return fake.toUpperCase();
  if (letters[0] === letters[0].toUpperCase()) return fake[0].toUpperCase() + fake.slice(1);
  return fake;
}

/** Words to replace: runs of two or more letters, also when they touch digits ("MARIA123",
 *  "PAG*JOAO99"), but not inside an email ("@") or a "_" name. */
export const WORD_RE = /(?<![\p{L}_@])\p{L}{2,}(?![\p{L}_@])/gu;

export function isVocabulary(word) {
  return VOCABULARY.has(foldWord(word));
}
