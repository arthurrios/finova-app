// Runs the cleaner on a FAKE bank bill and checks the result. All data here is made up.
// Usage: node tools/pdf-cleaner/test/clean-core.test.mjs <folder with node_modules>
import assert from "node:assert/strict";
import { createRequire } from "node:module";
import path from "node:path";
import { pathToFileURL } from "node:url";
import { cleanPdf, PasswordNeeded } from "../clean-core.mjs";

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
for (const keep of ["05/11", "3/10", "MERCADO BOM PRECO", "14,25%"]) {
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

// "random" hides them, and the totals no longer add up (documented cost).
const random = await cleanPdf({ pdfjs, PDFLib, data: bytes, terms: [NAME, STREET], seed: 7, amountMode: "random" });
const rc = cents(random.cleanText.join("\n"));
assert.equal(rc.length, 5);
assert.notEqual(rc.slice(0, 3).reduce((a, b) => a + b, 0), rc[4], "random mode should not keep totals");
assert.deepEqual(random.leaksFound, []);

// A name nobody typed in stays, and the leak check cannot know it. The "Titular" line is listed
// for a person to read instead.
const forgot = await cleanPdf({ pdfjs, PDFLib, data: bytes, terms: [], seed: 1 });
assert.deepEqual(forgot.leaksFound, []);
assert.ok(forgot.cleanText.join("\n").includes("Joana Exemplar"), "untyped name stays (documented limit)");
assert.ok(forgot.review.some((r) => r.line.includes("Titular")), "Titular line is listed for review");

// ---------------------------------------------------------------- not a PDF / password

await assert.rejects(cleanPdf({ pdfjs, PDFLib, data: new TextEncoder().encode("hello") }));
assert.ok(new PasswordNeeded(true).wrong);

console.log("OK: all checks passed");
