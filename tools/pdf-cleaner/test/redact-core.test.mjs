// Version 2 (redact in place) on a FAKE bank bill. All data here is made up.
// Usage: node tools/pdf-cleaner/test/redact-core.test.mjs <folder with node_modules>
import assert from "node:assert/strict";
import { createRequire } from "node:module";
import path from "node:path";
import { pathToFileURL } from "node:url";
import { redactPdf, inFile } from "../redact-core.mjs";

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
const kept = after.items.filter((i) => /MERCADO|POSTO|Lançamento|Total desta/.test(i.str));
assert.ok(kept.length >= 4);
assert.ok(kept.every((i) => i.font === "serif"), "kept words keep the bank font");
console.log("kept pieces:", JSON.stringify(kept.map((i) => [i.str, i.font])));
console.log("all pieces:", JSON.stringify(after.items.map((i) => [i.str, i.font])));
console.log("fonts before:", [...origFonts], "paths before/after:", before.paths, after.paths);

// ---------------------------------------------------------------- images, thumbnails, metadata, boleto

const PNG_1x1 = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==";
async function riskyBill() {
  const { PDFDocument, StandardFonts, PDFName, PDFString, rgb } = PDFLib;
  const doc = await PDFDocument.create();
  const font = await doc.embedFont(StandardFonts.TimesRoman);
  const png = await doc.embedPng(Buffer.from(PNG_1x1, "base64"));
  const p1 = doc.addPage([595, 842]);
  p1.drawImage(png, { x: 480, y: 780, width: 60, height: 30 });            // "logo"
  p1.drawText(`Titular: ${NAME}`, { x: 40, y: 770, size: 10, font });
  p1.drawText("CPF: 987.654.321-00", { x: 40, y: 755, size: 10, font });
  p1.drawLine({ start: { x: 30, y: 740 }, end: { x: 565, y: 740 }, thickness: 1 });
  // A thumbnail of the original page and page-level XMP, both carrying private data.
  p1.node.set(PDFName.of("Thumb"), png.ref);
  const xmp = doc.context.stream(`<x:xmpmeta><dc:creator>${NAME} 987.654.321-00</dc:creator></x:xmpmeta>`, { Type: "Metadata", Subtype: "XML" });
  p1.node.set(PDFName.of("Metadata"), doc.context.register(xmp));
  doc.catalog.set(PDFName.of("Metadata"), doc.context.register(doc.context.stream(`<x:xmpmeta>${NAME}</x:xmpmeta>`)));
  p1.node.set(PDFName.of("PieceInfo"), doc.context.obj({ Note: PDFString.of(NAME) }));
  // Page 2: a boleto with vector barcode bars and a QR image.
  const p2 = doc.addPage([595, 842]);
  p2.drawText("Ficha de compensação", { x: 40, y: 800, size: 10, font });
  p2.drawText("Linha digitável 34191.79001 01043.510047 91020.150008 8 99990000143800", { x: 40, y: 780, size: 9, font });
  p2.drawText("Valor do documento R$ 1.438,00", { x: 40, y: 765, size: 9, font });
  for (let i = 0; i < 40; i++) p2.drawRectangle({ x: 40 + i * 5, y: 700, width: (i % 3) + 1, height: 40, color: rgb(0, 0, 0) });
  p2.drawImage(png, { x: 400, y: 680, width: 80, height: 80 });               // "QR"
  return new Uint8Array(await doc.save());
}

async function perPage(bytes) {
  const doc = await pdfjs.getDocument({ data: bytes.slice(0), verbosity: 0 }).promise;
  const out = [];
  for (let n = 1; n <= doc.numPages; n++) {
    const ops = await (await doc.getPage(n)).getOperatorList();
    out.push({
      images: ops.fnArray.filter((f) => f === pdfjs.OPS.paintImageXObject || f === pdfjs.OPS.paintInlineImageXObject).length,
      paths: ops.fnArray.filter((f) => f === pdfjs.OPS.constructPath).length,
    });
  }
  await doc.destroy();
  return out;
}

const risky = await riskyBill();
const rb = await perPage(risky);
assert.ok(rb[0].images >= 1 && rb[1].images >= 1 && rb[1].paths >= 40, "sanity: the risky bill has images and bars");
const rr = await redactPdf({ mupdf, PDFLib, pdfjs, data: risky, terms: [NAME], seed: 3 });
const ra = await perPage(rr.cleanBytes);
console.log("risky before:", JSON.stringify(rb), "after:", JSON.stringify(ra), "stats:", JSON.stringify(rr.stats));
assert.deepEqual(rr.leaksFound, [], "whole-file leak check");
assert.equal(ra[0].images, 0, "page 1: the image is removed");
assert.equal(ra[0].paths, rb[0].paths, "page 1: lines are kept");
assert.equal(ra[1].images, 0, "boleto page: QR image removed");
assert.equal(ra[1].paths, 0, "boleto page: barcode bars removed");
assert.equal(rr.stats.paymentSlipPagesWiped, 1);
const reloaded = await PDFLib.PDFDocument.load(rr.cleanBytes, { updateMetadata: false });
const node = reloaded.getPages()[0].node;
for (const key of ["Thumb", "Metadata", "PieceInfo"]) assert.equal(node.get(PDFLib.PDFName.of(key)), undefined, `page /${key} removed`);
assert.equal(reloaded.catalog.get(PDFLib.PDFName.of("Metadata")), undefined, "document XMP removed");
// Raw check, independent of the cleaner's own leak check: no decoded stream holds the name.
for (const [, obj] of reloaded.context.enumerateIndirectObjects()) {
  if (obj instanceof PDFLib.PDFRawStream) {
    let txt = ""; try { txt = new TextDecoder("latin1").decode(PDFLib.decodePDFRawStream(obj).decode()); } catch {}
    assert.ok(!txt.includes("Joana") && !txt.includes("987.654.321-00"), "a stream still holds private data");
  }
}

// ---------------------------------------------------------------- colors are kept

async function darkBandBill() {
  const { PDFDocument, StandardFonts, rgb } = PDFLib;
  const doc = await PDFDocument.create();
  const font = await doc.embedFont(StandardFonts.TimesRoman);
  const page = doc.addPage([595, 842]);
  page.drawRectangle({ x: 30, y: 760, width: 535, height: 40, color: rgb(0.05, 0.1, 0.3) });  // dark band
  page.drawText("Total desta fatura", { x: 40, y: 775, size: 12, font, color: rgb(1, 1, 1) });
  page.drawText("R$ 1.438,00", { x: 450, y: 775, size: 12, font, color: rgb(1, 1, 1) });        // white
  page.drawText("CPF: 987.654.321-00", { x: 40, y: 740, size: 10, font, color: rgb(0.8, 0, 0) }); // red
  page.drawText("05/11 MERCADO", { x: 40, y: 700, size: 10, font });
  page.drawText("1.438,00", { x: 450, y: 700, size: 10, font });                                  // black
  return new Uint8Array(await doc.save());
}
const dark = await redactPdf({ mupdf, PDFLib, pdfjs, data: await darkBandBill(), terms: ["Nada"], seed: 4 });
const colors = [];
const outDoc = mupdf.Document.openDocument(dark.cleanBytes, "application/pdf");
outDoc.loadPage(0).toStructuredText("preserve-whitespace").walk({
  onChar(c, origin, font, size, quad, color) { if (/\d/.test(c)) colors.push({ y: Math.round(origin[1]), font: font.getName(), color: Array.from(color).map((x) => +x.toFixed(2)) }); },
});
const newDigits = colors.filter((c) => /Helvetica/i.test(c.font));
const at = (y) => newDigits.filter((c) => Math.abs(c.y - y) < 3).map((c) => c.color.join(","));
console.log("colors of new digits:", JSON.stringify([...new Set(newDigits.map((c) => `${c.y}:${c.color}`))]));
assert.ok(at(842 - 775).length && at(842 - 775).every((c) => c === "1,1,1"), "white total stays white");
assert.ok(at(842 - 740).length && at(842 - 740).every((c) => c === "0.8,0,0"), "red CPF stays red");
assert.ok(at(842 - 700).length && at(842 - 700).every((c) => c === "0,0,0"), "black amount stays black");
assert.deepEqual(dark.leaksFound, []);

// ---------------------------------------------------------------- names without typing

async function namesBill() {
  const { PDFDocument, StandardFonts } = PDFLib;
  const doc = await PDFDocument.create();
  const font = await doc.embedFont(StandardFonts.TimesRoman);
  const page = doc.addPage([595, 842]);
  const t = (s, y) => page.drawText(s, { x: 40, y, size: 10, font });
  t("Extrato de conta corrente", 800);
  t("Cliente: Marcelo Albuquerque Pinheiro", 780);
  t("Endereço: Avenida Paulista, Bela Vista, São Paulo", 765);
  t("03/11 PIX ENVIADO MARIA SOUZA -150,00", 740);
  t("04/11 PIX RECEBIDO Roberto Carvalho 300,00", 725);
  t("05/11 COMPRA NETFLIX ASSINATURA -55,90", 710);
  t("06/11 SUPERMERCADO ZAFFARI -230,45", 695);
  t("07/11 PAG*JOAO99 MARIA123 -12,00", 680);
  return new Uint8Array(await doc.save());
}
// Overlapping rules keep the whole value: label, digits and separators.
async function accountBill() {
  const { PDFDocument, StandardFonts } = PDFLib;
  const doc = await PDFDocument.create();
  const font = await doc.embedFont(StandardFonts.TimesRoman);
  const page = doc.addPage([595, 842]);
  page.drawText("Agência 0001 Conta 123456-7", { x: 40, y: 800, size: 10, font });
  page.drawText("Extrato de conta corrente 01/12/2026 21:44", { x: 40, y: 820, size: 10, font });
  page.drawText("Conta corrente: 98765-4", { x: 40, y: 760, size: 10, font });
  page.drawText("Ag/Conta 0001/12345-6", { x: 40, y: 720, size: 10, font });
  page.drawText("Conta 1234/56789-0", { x: 40, y: 700, size: 10, font });
  page.drawText("21/09/2026 07h34 Tarifas Pix enviado Receita Federal -R$ 12,00", { x: 40, y: 740, size: 10, font });
  page.drawText("Endereço: Rua X, 123 — CEP 01234-567", { x: 40, y: 780, size: 10, font });
  return new Uint8Array(await doc.save());
}
const ab = await redactPdf({ mupdf, PDFLib, pdfjs, data: await accountBill(), seed: 2 });
const at2 = ab.cleanText.join("\n");
console.log("account bill:", JSON.stringify(at2));
assert.match(at2, /Agência \d{4} Conta \d{6}-\d/, "account keeps its label and shape");
assert.match(at2, /CEP \d{5}-\d{3}/, "CEP keeps its shape");
assert.ok(at2.includes("Extrato de conta corrente 01/12/2026 21:44"), "a date after 'conta corrente' is not an account number");
assert.ok(!at2.includes("98765-4") && /Conta corrente: \d{5}-\d/.test(at2), "a real account number is still replaced");
assert.ok(at2.includes("Tarifas Pix enviado Receita Federal"), "BTG category and public payee words stay");
assert.match(at2, /Ag\/Conta \d{4}\/\d{5}-\d/, "agência/conta with a slash keeps its shape");
for (const secret of ["0001/12345-6", "12345-6", "1234/56789-0", "56789-0"]) assert.ok(!at2.includes(secret), `${secret} must be replaced`);
assert.ok(!at2.includes("123456") && !at2.includes("01234-567"));
assert.deepEqual(ab.leaksFound, []);

const nb = await redactPdf({ mupdf, PDFLib, pdfjs, data: await namesBill(), seed: 9 });
const nt = nb.cleanText.join("\n");
console.log("--- names bill, nothing typed ---\n" + nt + "\n---", "words replaced:", nb.stats.wordsReplaced);
for (const w of ["Marcelo", "Albuquerque", "Pinheiro", "Paulista", "Bela", "São Paulo", "MARIA", "SOUZA", "Roberto", "Carvalho", "NETFLIX", "ZAFFARI", "JOAO"]) {
  assert.ok(!nt.includes(w), `${w} should be replaced`);
}
for (const w of ["Cliente", "PIX ENVIADO", "PIX RECEBIDO", "COMPRA", "SUPERMERCADO", "Extrato de conta corrente"]) {
  assert.ok(nt.includes(w), `${w} should stay`);
}
assert.deepEqual(nb.leaksFound, []);

// Nubank style: a Pix row names the other bank's agência and conta, and a long description wraps,
// so "Agência:" can end one line and its number start the next. Also many decimal coordinates,
// so a 5-digit number can show up inside a coordinate ("40.31337") in the page's drawing code.
async function wrappedBill() {
  const { PDFDocument, StandardFonts } = PDFLib;
  const doc = await PDFDocument.create();
  const font = await doc.embedFont(StandardFonts.Helvetica);
  const page = doc.addPage([595, 842]);
  const t = (s, x, y) => page.drawText(s, { x, y, size: 9, font });
  t("Transferência enviada pelo Pix FULANO DE TAL - ITAÚ UNIBANCO (0341) Agência: 7351 Conta: 12345-6", 40, 760);
  t("150,00", 520, 760);
  t("Transferência recebida pelo Pix BELTRANO SILVA - ITAÚ UNIBANCO (0341) Agência:", 40, 740);
  t("300,00", 520, 740);
  t("7351 Conta: 24680-1", 40, 729);
  t("Documento 31337", 40.31337, 700);
  t("Protocolo 24680", 155.68, 680.31337);
  return new Uint8Array(await doc.save());
}
const wb = await redactPdf({ mupdf, PDFLib, pdfjs, data: await wrappedBill(), seed: 4 });
const wt = wb.cleanText.join("\n");
console.log("--- wrapped bill ---\n" + wt + "\n---", wb.leaksFound);
assert.ok(!wt.includes("7351"), "an agência number on the next line is replaced too");
assert.ok(wt.includes("Transferência recebida pelo Pix"), "erasing a value does not erase the row above it");
assert.ok(!wt.includes("12345-6") && !wt.includes("24680") && !wt.includes("31337"));
assert.ok(wt.includes("150,00") || /\d+,\d{2}/.test(wt), "amounts stay amounts");
assert.deepEqual(wb.leaksFound, [], "no leak, and no false alarm from drawing coordinates");

// The whole-file number check: whole numbers only, but a number after a plain dot still counts.
const fileOf = (t) => ({ all: t.toLowerCase().replace(/\s+/g, ""), spaced: t.toLowerCase() });
assert.ok(inFile(fileOf("(Ag.31337) Tj"), "31337"), "a number after a label dot is found");
assert.ok(inFile(fileOf("conta 31337-1"), "31337"), "a number before a dash is found");
assert.ok(!inFile(fileOf("1 0 0 1 40.31337 700 Tm"), "31337"), "decimals of a coordinate are not a leak");
assert.ok(!inFile(fileOf("1 0 0 1 120.24 680.4 Tm"), "24680"), "two coordinates joined are not a leak");
assert.ok(!inFile(fileOf("x 131337 y"), "31337"), "part of a longer number is not a leak");

// Same bill as above, with two coordinates that read "120.24680.4" once spaces are folded away
// (the old check reported "24680, dentro do arquivo" for this).
async function coordinateBill() {
  const { PDFDocument, StandardFonts } = PDFLib;
  const doc = await PDFDocument.create();
  const font = await doc.embedFont(StandardFonts.Helvetica);
  const page = doc.addPage([595, 1000]);
  page.drawText("Protocolo 24680", { x: 40, y: 800, size: 9, font });
  page.drawText("Saldo", { x: 120.24, y: 680.4, size: 9, font });
  return new Uint8Array(await doc.save());
}
const cb = await redactPdf({ mupdf, PDFLib, pdfjs, data: await coordinateBill(), seed: 3 });
assert.ok(!cb.cleanText.join("\n").includes("24680"));
assert.deepEqual(cb.leaksFound, [], "joined coordinates are not a leak");

// The erase box is a band of the line. Big header text and a tiny footnote must still lose every
// original glyph, and close rows of mixed sizes must keep each other.
async function sizesBill() {
  const { PDFDocument, StandardFonts } = PDFLib;
  const doc = await PDFDocument.create();
  const font = await doc.embedFont(StandardFonts.Helvetica);
  const page = doc.addPage([400, 200]);
  const t = (s, x, y, size) => page.drawText(s, { x, y, size, font });
  t("Conta 4471829-3 Titular CARLOTA MENDONCA", 10, 160, 14);
  t("Saldo anterior", 10, 146, 6);
  t("Pix enviado ROSALVO QUEIROZ 98765432", 10, 136, 9);
  t("Agência 7731", 10, 128, 6);
  t("Nota: protocolo 31415926 cliente GERTRUDES", 10, 20, 5);
  t("x\u00B2 Indice 27182818", 10, 60, 18);
  return new Uint8Array(await doc.save());
}
const sb = await redactPdf({ mupdf, PDFLib, pdfjs, data: await sizesBill(), seed: 6 });
const st = sb.cleanText.join("\n");
console.log("--- sizes bill ---\n" + st + "\n---", sb.leaksFound);
for (const secret of ["4471829", "CARLOTA", "MENDONCA", "ROSALVO", "QUEIROZ", "98765432", "7731", "31415926", "GERTRUDES", "27182818"]) {
  assert.ok(!st.includes(secret), `${secret} must be gone at every text size`);
}
for (const keep of ["Saldo anterior", "Pix enviado", "Titular", "cliente"]) assert.ok(st.includes(keep), `${keep} must stay`);
assert.deepEqual(sb.leaksFound, []);
if (process.env.PNG_OUT) {
  const d = mupdf.Document.openDocument(sb.cleanBytes, "application/pdf");
  (await import("node:fs")).writeFileSync(process.env.PNG_OUT,
    d.loadPage(0).toPixmap(mupdf.Matrix.scale(3, 3), mupdf.ColorSpace.DeviceRGB, false, true).asPNG());
}

// Nubank extrato layout: a summary box, then day headings that carry the total ABOVE their rows;
// rows start with no date and have no sign. Pix rows wrap and cut IDs in half. All data made up.
async function nubankBill(broken = false) {
  const { PDFDocument, StandardFonts } = PDFLib;
  const doc = await PDFDocument.create();
  const font = await doc.embedFont(StandardFonts.Helvetica);
  const page = doc.addPage([595, 842]);
  let y = 800;
  const t = (s, amount) => { page.drawText(s, { x: 40, y, size: 9, font }); if (amount) page.drawText(amount, { x: 500, y, size: 9, font }); y -= 20; };
  t("Saldo inicial", "1.000,00");
  t("Rendimento", "+0,05");
  t("Total de entradas", "+800,00");
  t("Total de saídas", "-450,00");
  t("Saldo final do período");
  t("R$ 1.350,05");
  t("14 MAR 2026 Total de entradas", "+ 800,00");
  t("Transferência recebida pelo Pix FULANO DE TAL - •••.123.456-", broken ? "612,34" : "500,00");
  t("•• - ITAÚ UNIBANCO S.A. (0341) Agência: 321 Conta: 12345-6");
  t("Transferência recebida pelo Pix ACME LTDA. - 98.765.432", "300,00");
  t("/0001-10 - BANCO BTG PACTUAL S.A. (0208) Agência: 77");
  t("Total de saídas", "- 450,00");
  t("Transferência enviada pelo Pix PAG LTDA - 12.345.678/0001-", "200,00");
  t("90 - ITAÚ UNIBANCO S.A. (0341) Agência: 8642 Conta:");
  t("9876-5");
  t("Compra no débito PADARIA ESTRELA", "250,00");
  return new Uint8Array(await doc.save());
}
const nu = await redactPdf({ mupdf, PDFLib, pdfjs, data: await nubankBill(), seed: 11 });
const nuText = nu.cleanText.join("\n");
console.log("--- nubank bill ---\n" + nuText + "\n---", nu.leaksFound);
for (const secret of ["123.456", "98.765.432", "12.345.678", "Agência: 321", "Agência: 77", "12345-6", "9876-5", "8642"]) {
  assert.ok(!nuText.includes(secret), `${secret} must be replaced`);
}
assert.ok(nuText.includes("0,05"), "the yield in the summary is kept, so the summary still adds up");
const cents = (str) => Math.round(Number(str.replace(/\./g, "").replace(",", ".")) * 100);
const amountAfter = (label) => cents(nuText.match(new RegExp(label + "[^\\n]*?([\\d.]+,\\d{2})"))[1]);
const nuLines = nuText.split("\n");
const money = (line) => cents(line.match(/([\d.]+,\d{2})/)[1]);
const recv = nuLines.filter((l) => /Transferência recebida/.test(l)).map(money);
const sent = nuLines.filter((l) => /Transferência enviada|Compra no débito/.test(l)).map(money);
const dayIn = money(nuLines.find((l) => /14 MAR 2026 Total de entradas/.test(l)));
const dayOut = money(nuLines.find((l) => /^Total de saídas/.test(l) && /- /.test(l)) ?? nuLines.filter((l) => /Total de saídas/.test(l)).at(-1));
assert.equal(dayIn, recv.reduce((a, b) => a + b), "day total of entradas = its rows");
assert.equal(dayOut, sent.reduce((a, b) => a + b), "day total of saídas = its rows");
const initial = amountAfter("Saldo inicial"), sumIn = money(nuLines.find((l) => /^Total de entradas/.test(l)));
const sumOut = money(nuLines.find((l) => /^Total de saídas/.test(l)));
const final = money(nuLines[nuLines.findIndex((l) => /Saldo final do período/.test(l)) + 1]);
assert.equal(sumIn, dayIn, "summary entradas = all entradas rows");
assert.equal(sumOut, dayOut, "summary saídas = all saídas rows");
assert.equal(final, initial + 5 + sumIn - sumOut, "saldo final = inicial + rendimento + entradas - saídas");
assert.ok(!nuText.includes("1.350,05") && !nuText.includes("800,00"), "the real totals are gone");
assert.deepEqual(nu.leaksFound, []);

// A copy cleaned by the old version: rows changed, totals not. A second pass makes it add up.
const nu2 = await redactPdf({ mupdf, PDFLib, pdfjs, data: await nubankBill(true), seed: 12 });
const n2 = nu2.cleanText.join("\n").split("\n");
const m2 = (re) => cents(n2.find((l) => re.test(l)).match(/([\d.]+,\d{2})(?!.*\d,\d{2})/)[1]);
const in2 = n2.filter((l) => /Transferência recebida/.test(l)).map((l) => cents(l.match(/([\d.]+,\d{2})/)[1]));
assert.equal(m2(/14 MAR 2026 Total de entradas/), in2.reduce((a, b) => a + b), "an old copy's day total is rebuilt from its rows");
assert.equal(m2(/^Total de entradas/), in2.reduce((a, b) => a + b));

// Nubank fatura layout: a summary box, a card-holder heading with its sum ABOVE the dated rows,
// and payments with a typographic minus ("−R$"). All data made up.
async function nubankFatura() {
  const { PDFDocument, StandardFonts } = PDFLib;
  const doc = await PDFDocument.create();
  const font = await doc.embedFont(StandardFonts.Helvetica);
  const symbol = await doc.embedFont(StandardFonts.Symbol); // Helvetica (WinAnsi) has no "−"
  const page = doc.addPage([595, 842]);
  let y = 800;
  const t = (s, amount) => {
    page.drawText(s, { x: 40, y, size: 9, font });
    if (amount?.startsWith("−")) {
      page.drawText("−", { x: 474, y, size: 9, font: symbol });
      amount = amount.slice(1);
    }
    if (amount) page.drawText(amount, { x: 480, y, size: 9, font });
    y -= 20;
  };
  t("Fatura anterior", "R$ 900,00");
  t("Pagamento recebido", "−R$ 900,00");
  t("Total de compras de todos os cartões, 05 SET a 04 OUT", "R$ 350,00");
  t("Total a pagar", "R$ 350,00");
  t("Pagamento mínimo", "R$ 52,50");
  t("JOANA M SILVA", "R$ 350,00");
  t("05 SET •••• 4321 Loja Celular - Parcela 3/10", "R$ 100,00");
  t("12 SET •••• 4321 Padaria Estrela", "R$ 250,00");
  t("Pagamentos", "−R$ 900,00");
  t("07 SET Pagamento em 07 SET", "−R$ 600,00");
  t("20 SET Pagamento em 20 SET", "−R$ 300,00");
  return new Uint8Array(await doc.save());
}
const nf = await redactPdf({ mupdf, PDFLib, pdfjs, data: await nubankFatura(), seed: 21 });
const nfl = nf.cleanText.join("\n").split("\n");
console.log("--- nubank fatura ---\n" + nfl.join("\n") + "\n---", nf.leaksFound);
const last = (re) => { const l = nfl.find((x) => re.test(x)); const m = [...l.matchAll(/([\d.]+,\d{2})/g)]; return cents(m.at(-1)[1]); };
const buys = nfl.filter((l) => /^\d{2} (AGO|SET) •/.test(l)).map((l) => cents(l.match(/([\d.]+,\d{2})\s*$/)[1]));
const paid = nfl.filter((l) => /Pagamento em/.test(l)).map((l) => cents(l.match(/([\d.]+,\d{2})\s*$/)[1]));
const sum = (xs) => xs.reduce((a, b) => a + b, 0);
assert.equal(last(/Total de compras/), sum(buys), "total de compras = purchase rows");
const heading = nfl[nfl.findIndex((l) => /^\d{2} (AGO|SET) •/.test(l)) - 1];
assert.equal(cents(heading.match(/([\d.]+,\d{2})\s*$/)[1]), sum(buys), "card-holder heading = its rows");
assert.equal(last(/^Pagamentos/), sum(paid), "payments heading = payment rows");
assert.equal(last(/Pagamento recebido/), sum(paid), "pagamento recebido = payment rows");
assert.equal(last(/Total a pagar/), last(/Fatura anterior/) - sum(paid) + sum(buys), "a pagar = anterior - pago + compras");
assert.ok(!nfl.join("\n").includes("JOANA"));
assert.ok(!nfl.some((l) => /Pagamento em/.test(l) && /(600|300),00/.test(l)), "payment amounts are scrambled too");
assert.ok(!/Fatura anterior R\$ 900,00/.test(nfl.join("\n")), "the previous fatura amount is scrambled");

console.log("OK: all checks passed");
