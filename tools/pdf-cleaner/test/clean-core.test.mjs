// Runs the cleaner on a FAKE bank bill and checks the result. All data here is made up.
// Usage: node tools/pdf-cleaner/test/clean-core.test.mjs <folder with node_modules>
import assert from "node:assert/strict";
import { createRequire } from "node:module";
import path from "node:path";
import { pathToFileURL } from "node:url";
import { cleanPdf, PasswordNeeded } from "../clean-core.mjs";
import { hmacSha256, fakeWord } from "../words.mjs";
import { createHmac } from "node:crypto";

const modules = path.resolve(process.argv[2] ?? ".", "node_modules");
const require = createRequire(path.join(modules, "noop.js"));
const PDFLib = require("pdf-lib");
const pdfjs = await import(pathToFileURL(path.join(modules, "pdfjs-dist/legacy/build/pdf.mjs")).href);

// ---------------------------------------------------------------- a fake fatura

const NAME = "Joana Exemplar Teste";
const STREET = "Rua das Palmeiras Falsas";
const CPF = "987.654.321-00";
const CARD = "5555 4444 3333 2222";

async function fakeFatura() {
  const { PDFDocument, StandardFonts } = PDFLib;
  const doc = await PDFDocument.create();
  doc.setAuthor(NAME); // must NOT reach the clean file
  doc.setTitle(`Fatura ${NAME}`);
  const font = await doc.embedFont(StandardFonts.Helvetica);
  const page = doc.addPage([595, 842]);
  const t = (s, x, y, size = 10) => page.drawText(s, { x, y, size, font });

  t("Banco Fictício S.A. — Fatura do cartão", 40, 800, 14);
  t(`Titular: ${NAME}`, 40, 770);
  t(`CPF: ${CPF}`, 40, 755);
  t(`Endereço: ${STREET}, 123 — CEP 01234-567`, 40, 740);
  t(`Cartão ${CARD}`, 40, 725);
  t("Agência 0001 Conta 123456-7", 40, 710);
  // Name drawn one letter per piece, like some bank PDFs do.
  let x = 300;
  for (const ch of NAME) { t(ch, x, 770); x += font.widthOfTextAtSize(ch, 10); }

  const rows = [
    ["05/11", "MERCADO BOM PRECO", "123,45"],
    ["07/11", "LOJA X PARCELA 3/10", "100,00"],
    ["09/11", "POSTO CENTRAL", "1.234,56"],
    ["12/11", "ESTORNO LOJA Y", "-20,01"],
  ];
  let y = 660;
  for (const [d, desc, v] of rows) {
    t(d, 40, y); t(desc, 100, y);
    t("R$", 430, y); t(v, 450, y); // amount split from "R$", like many PDFs
    y -= 16;
  }
  t("Juros 14,25% a.m.", 40, y - 10);
  t("Total desta fatura", 40, y - 30); t("R$", 430, y - 30); t("1.438,00", 450, y - 30);
  return doc.save();
}

const bytes = new Uint8Array(await fakeFatura());
const before = Buffer.from(bytes).toString("base64");

async function metadataText(data) {
  const doc = await pdfjs.getDocument({ data: data.slice(0), verbosity: 0 }).promise;
  const meta = await doc.getMetadata();
  await doc.destroy();
  return JSON.stringify(meta.info) + (meta.metadata ? JSON.stringify([...meta.metadata]) : "");
}
assert.ok((await metadataText(bytes)).includes("Joana"), "sanity: name is in the fake file's metadata");

// ---------------------------------------------------------------- clean it

const result = await cleanPdf({ pdfjs, PDFLib, data: bytes, terms: [NAME, STREET], k: 3, seed: 42 });
const text = result.cleanText.join("\n");
const meta = await metadataText(result.cleanBytes);
console.log("clean metadata:", meta);

console.log("stats:", JSON.stringify(result.stats));
console.log("--- clean text ---\n" + text + "\n---");

// Nothing private is left, in the text or anywhere in the file bytes.
assert.deepEqual(result.leaksFound, [], "leak check found something");
for (const secret of [CPF, CARD, "01234-567", "123456-7", "Joana", "Exemplar", "Palmeiras"]) {
  assert.ok(!text.includes(secret), `text still has ${secret}`);
  assert.ok(!meta.includes(secret), `metadata still has ${secret}`);
}
// The original file was not changed.
assert.equal(Buffer.from(bytes).toString("base64"), before);

// Amounts are × 3, signs kept, so the total still matches the rows.
for (const v of ["370,35", "300,00", "3.703,68", "-60,03", "4.314,00"]) {
  assert.ok(text.includes(v), `missing ${v}`);
}
assert.equal(370.35 + 300 + 3703.68 - 60.03, 4314.0);
// Dates, parcela marker, merchants and the interest rate stay.
for (const keep of ["05/11", "3/10", "PARCELA", "14,25%", "Total desta fatura"]) {
  assert.ok(text.includes(keep), `lost ${keep}`);
}
// The one-letter-per-piece name was found too.
assert.ok(result.stats.singleCharPieces > 10);

// ---------------------------------------------------------------- known limits, made visible

const cents = (t) => [...t.matchAll(/(?<![\d.,])(\d{1,3}(?:\.\d{3})+|\d+),(\d{2})(?!\s?%)/g)]
  .map((m) => Number(m[1].replace(/\./g, "") + m[2]));
const gcd = (a, b) => (b ? gcd(b, a % b) : Math.abs(a));

// "scale" does not hide amounts: the common divisor gives k back.
assert.equal(cents(text).reduce(gcd), 3, "scale mode: k is recoverable (documented limit)");

// "random" hides the amounts AND rebuilds the total from the new rows.
const signedCents = (line) => [...line.matchAll(/(-\s*)?(?:R\$\s*)?(-\s*)?(\d{1,3}(?:\.\d{3})+|\d+),(\d{2})(?!\s?%)/g)]
  .map((m) => (m[1] || m[2] ? -1 : 1) * Number(m[3].replace(/\./g, "") + m[4]));
for (const seed of [7, 8, 9, 10, 11]) {
  const random = await cleanPdf({ pdfjs, PDFLib, data: bytes, terms: [NAME, STREET], seed, amountMode: "random" });
  const lines = random.cleanText.join("\n").split("\n");
  const rows = lines.filter((l) => /^\d{2}\/\d{2} /.test(l)).map((l) => signedCents(l)[0]);
  const total = signedCents(lines.find((l) => /Total desta fatura/.test(l)))[0];
  assert.equal(rows.length, 4);
  assert.equal(rows.reduce((a, b) => a + b, 0), total, `seed ${seed}: total must equal the new rows`);
  assert.notDeepEqual(rows.map(Math.abs), [12345, 10000, 123456, 2001], "rows must change");
  assert.notEqual(cents(lines.join("\n")).reduce(gcd) % 3, 0, "no common factor to recover");
  assert.deepEqual(random.leaksFound, []);
}

// A fake EXTRATO: summary box on top, opening balance, running balance, debit/credit totals.
async function fakeExtrato() {
  const { PDFDocument, StandardFonts } = PDFLib;
  const doc = await PDFDocument.create();
  const font = await doc.embedFont(StandardFonts.Helvetica);
  const page = doc.addPage([595, 842]);
  const t = (s, x, y) => page.drawText(s, { x, y, size: 10, font });
  t("Extrato de conta corrente", 40, 800);
  t("Saldo final", 40, 780); t("R$ 2.150,00", 450, 780);   // summary ABOVE the rows
  t("Saldo anterior", 40, 740); t("1.000,00", 450, 740);
  const rows = [["01/11", "SALARIO EMPRESA", "3.000,00", "4.000,00"],
    ["03/11", "ALUGUEL", "-1.500,00", "2.500,00"],
    ["05/11", "MERCADO", "-350,00", "2.150,00"]];
  let y = 720;
  for (const [d, desc, v, b] of rows) { t(d, 40, y); t(desc, 100, y); t(v, 380, y); t(b, 450, y); y -= 16; }
  t("Total de créditos", 40, y - 10); t("3.000,00", 380, y - 10);
  t("Total de débitos", 40, y - 26); t("1.850,00", 380, y - 26);
  return new Uint8Array(await doc.save());
}
const extrato = await fakeExtrato();
for (const seed of [21, 22, 23]) {
  const r = await cleanPdf({ pdfjs, PDFLib, data: extrato, terms: ["Nada"], seed, amountMode: "random" });
  const lines = r.cleanText.join("\n").split("\n");
  const val = (re) => signedCents(lines.find((l) => re.test(l)));
  const rowLines = lines.filter((l) => /^\d{2}\/\d{2} /.test(l)).map(signedCents);
  const opening = val(/Saldo anterior/)[0];
  const closingTop = val(/Saldo final/)[0];
  let bal = opening;
  for (const [amount, balance] of rowLines) { bal += amount; assert.equal(balance, bal, `seed ${seed}: running balance`); }
  assert.equal(closingTop, bal, `seed ${seed}: summary on top equals the last balance`);
  assert.equal(val(/Total de cr/)[0], rowLines.filter(([a]) => a > 0).reduce((s, [a]) => s + a, 0));
  assert.equal(val(/Total de d/)[0], rowLines.filter(([a]) => a < 0).reduce((s, [a]) => s - a, 0));
  assert.notEqual(opening, 100000, "opening balance is hidden by the offset");
  assert.deepEqual(r.chain.original, { checked: 3, ok: 3 });
  assert.deepEqual(r.chain.clean, { checked: 3, ok: 3 });
}

// A fatura with its total ABOVE the rows, a previous balance and a payment line.
async function fakeFaturaTopTotal() {
  const { PDFDocument, StandardFonts } = PDFLib;
  const doc = await PDFDocument.create();
  const font = await doc.embedFont(StandardFonts.Helvetica);
  const page = doc.addPage([595, 842]);
  const t = (s, x, y) => page.drawText(s, { x, y, size: 10, font });
  t("Total desta fatura", 40, 780); t("R$ 950,00", 450, 780);
  t("Limite disponível", 40, 765); t("R$ 5.000,00", 450, 765);
  t("Saldo anterior", 40, 740); t("800,00", 450, 740);
  const rows = [["10/10", "PAGAMENTO RECEBIDO", "-800,00"], ["02/11", "LOJA A", "600,00"], ["04/11", "LOJA B", "350,00"]];
  let y = 720;
  for (const [d, desc, v] of rows) { t(d, 40, y); t(desc, 100, y); t(v, 450, y); y -= 16; }
  return new Uint8Array(await doc.save());
}
const topTotal = await fakeFaturaTopTotal();
for (const seed of [31, 32, 33]) {
  const r = await cleanPdf({ pdfjs, PDFLib, data: topTotal, terms: ["Nada"], seed, amountMode: "random" });
  const lines = r.cleanText.join("\n").split("\n");
  const val = (re) => signedCents(lines.find((l) => re.test(l)))[0];
  const rows = lines.filter((l) => /^\d{2}\/\d{2} /.test(l)).map((l) => signedCents(l)[0]);
  assert.equal(val(/Total desta fatura/), val(/Saldo anterior/) + rows.reduce((a, b) => a + b, 0),
    `seed ${seed}: total on top = previous balance + rows`);
  assert.notEqual(val(/Limite/), 500000, "limit is changed too");
}

// Nothing typed in: names, streets and merchants are still replaced (words.mjs). The "Titular"
// line is still listed for a person to read.
const forgot = await cleanPdf({ pdfjs, PDFLib, data: bytes, terms: [], seed: 1 });
assert.deepEqual(forgot.leaksFound, []);
assert.ok(!/Joana|Exemplar|Teste|Palmeiras|Falsas/.test(forgot.cleanText.join("\n")), "names are hidden without typing them");
assert.ok(forgot.review.some((r) => r.line.includes("Titular")), "Titular line is listed for review");

// ---------------------------------------------------------------- not a PDF / password

await assert.rejects(cleanPdf({ pdfjs, PDFLib, data: new TextEncoder().encode("hello") }));
assert.ok(new PasswordNeeded(true).wrong);

// Merchant names are replaced too, the same way for the same key, differently for another key.
for (const w of ["BOM", "PRECO", "CENTRAL", "Fictício"]) assert.ok(!text.includes(w), `${w} should be replaced`);
const k1 = await cleanPdf({ pdfjs, PDFLib, data: bytes, seed: 1, wordKey: "friend-a" });
const k2 = await cleanPdf({ pdfjs, PDFLib, data: bytes, seed: 2, wordKey: "friend-a" });
const k3 = await cleanPdf({ pdfjs, PDFLib, data: bytes, seed: 1, wordKey: "friend-b" });
const merchant = (r) => r.cleanText.join("\n").split("\n").find((l) => l.startsWith("05/11")).replace(/R\$.*/, "").trim();
assert.equal(merchant(k1), merchant(k2), "same key: same fake merchant");
assert.notEqual(merchant(k1), merchant(k3), "other key: other fake merchant");
console.log("merchant with key a / b:", merchant(k1), "/", merchant(k3));

// The fake words come from HMAC-SHA-256 (checked against Node's own), not a small hash.
const enc = (x) => new TextEncoder().encode(x);
assert.equal(Buffer.from(hmacSha256(enc("k"), enc("fake|0|0|maria"))).toString("hex"),
  createHmac("sha256", "k").update("fake|0|0|maria").digest("hex"));
assert.equal(fakeWord("MARIA", "k"), fakeWord("maria", "k").toUpperCase(), "same word, same fake, case kept");

console.log("OK: all checks passed");
