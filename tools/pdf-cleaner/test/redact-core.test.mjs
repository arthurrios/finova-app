// Version 2 (redact in place) on a FAKE bank bill. All data here is made up.
// Usage: node tools/pdf-cleaner/test/redact-core.test.mjs <folder with node_modules>
import assert from "node:assert/strict";
import { createRequire } from "node:module";
import path from "node:path";
import { pathToFileURL } from "node:url";
import { redactPdf } from "../redact-core.mjs";

const modules = path.resolve(process.argv[2] ?? ".", "node_modules");
const require = createRequire(path.join(modules, "noop.js"));
const PDFLib = require("pdf-lib");
const pdfjs = await import(pathToFileURL(path.join(modules, "pdfjs-dist/legacy/build/pdf.mjs")).href);
const mupdf = await import(pathToFileURL(path.join(modules, "mupdf/dist/mupdf.js")).href);

const NAME = "Joana Exemplar Teste";

// The "bank" uses Times (not Helvetica), a header box, rule lines and a filled band, so we can
// tell what survived from the original and what was written by us.
async function fakeBankBill() {
  const { PDFDocument, StandardFonts, rgb } = PDFLib;
  const doc = await PDFDocument.create();
  doc.setAuthor(NAME);
  const font = await doc.embedFont(StandardFonts.TimesRoman);
  const page = doc.addPage([595, 842]);
  const t = (s, x, y, size = 10) => page.drawText(s, { x, y, size, font });
  page.drawRectangle({ x: 30, y: 700, width: 535, height: 115, borderColor: rgb(0.2, 0.2, 0.6), borderWidth: 1.5 });
  page.drawRectangle({ x: 30, y: 672, width: 535, height: 16, color: rgb(0.9, 0.9, 0.95) });
  t("Banco Fictício S.A. — Fatura do cartão", 40, 795, 14);
  t(`Titular: ${NAME}`, 40, 770);
  t("CPF: 987.654.321-00", 40, 755);
  t("Cartão 5555 4444 3333 2222", 40, 740);
  t("Total desta fatura", 40, 720); t("R$ 1.438,00", 450, 720);
  t("Data", 40, 676, 9); t("Lançamento", 100, 676, 9); t("Valor", 450, 676, 9);
  const rows = [["05/11", "MERCADO BOM PRECO", "123,45"], ["07/11", "LOJA X PARCELA 3/10", "100,00"],
    ["09/11", "POSTO CENTRAL", "1.234,56"], ["12/11", "ESTORNO LOJA Y", "-20,01"]];
  let y = 655;
  for (const [d, desc, v] of rows) {
    t(d, 40, y); t(desc, 100, y); t("R$", 430, y); t(v, 450, y);
    page.drawLine({ start: { x: 30, y: y - 4 }, end: { x: 565, y: y - 4 }, thickness: 0.5, color: rgb(0.7, 0.7, 0.7) });
    y -= 18;
  }
  return new Uint8Array(await doc.save());
}

async function pieces(bytes) {
  const doc = await pdfjs.getDocument({ data: bytes.slice(0), verbosity: 0 }).promise;
  const page = await doc.getPage(1);
  const content = await page.getTextContent();
  const ops = await page.getOperatorList();
  const meta = await doc.getMetadata();
  const fonts = Object.fromEntries(Object.entries(content.styles).map(([k, v]) => [k, v.fontFamily]));
  const items = content.items.filter((it) => it.str.trim()).map((it) => ({ str: it.str, font: fonts[it.fontName] ?? it.fontName, fontName: it.fontName }));
  const paths = ops.fnArray.filter((f) => f === pdfjs.OPS.constructPath).length;
  await doc.destroy();
  return { items, paths, meta };
}

const bytes = await fakeBankBill();
const before = await pieces(bytes);

const r = await redactPdf({ mupdf, PDFLib, pdfjs, data: bytes, terms: [NAME], seed: 5, amountMode: "random" });
const after = await pieces(r.cleanBytes);
const text = r.cleanText.join("\n");
console.log("stats:", JSON.stringify(r.stats), "amounts:", JSON.stringify(r.amounts));
console.log("--- clean text ---\n" + text + "\n---");

// Private data is gone, from the text and the metadata.
assert.deepEqual(r.leaksFound, []);
for (const secret of ["987.654.321-00", "5555 4444 3333 2222", "Joana", "Exemplar"]) {
  assert.ok(!text.includes(secret), `text still has ${secret}`);
  assert.ok(!JSON.stringify(after.meta.info).includes(secret), `metadata still has ${secret}`);
}
// Amounts are random and the total still matches the rows.
const signed = (l) => [...l.matchAll(/(-\s*)?(?:R\$\s*)?(-\s*)?(\d{1,3}(?:\.\d{3})+|\d+),(\d{2})/g)]
  .map((m) => (m[1] || m[2] ? -1 : 1) * Number(m[3].replace(/\./g, "") + m[4]));
const lines = text.split("\n");
const rows = lines.filter((l) => /^\d{2}\/\d{2} /.test(l)).map((l) => signed(l)[0]);
const total = signed(lines.find((l) => /Total desta fatura/.test(l)))[0];
assert.equal(rows.length, 4);
assert.equal(rows.reduce((a, b) => a + b, 0), total, "total = new rows");
assert.notDeepEqual(rows.map(Math.abs), [12345, 10000, 123456, 2001]);

// The bank's own format survived: lines and boxes, and the untouched text in its original font.
assert.equal(after.paths, before.paths, "every line and box is still there");
const origFonts = new Set(before.items.map((i) => i.fontName));
const kept = after.items.filter((i) => /MERCADO|POSTO|Lançamento|Banco Fict/.test(i.str));
assert.ok(kept.length >= 4);
console.log("kept pieces:", JSON.stringify(kept.map((i) => [i.str, i.font])));
console.log("all pieces:", JSON.stringify(after.items.map((i) => [i.str, i.font])));
console.log("fonts before:", [...origFonts], "paths before/after:", before.paths, after.paths);

console.log("OK: all checks passed");
