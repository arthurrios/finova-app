// redact-core.mjs — Finova PDF cleaner, version 2: change the bank's own PDF in place.
//
// Version 1 (clean-core.mjs) writes a brand-new PDF with plain text, which loses the bank's
// fonts, lines, logos and structure. Here the original file is kept. Only the private values are
// removed, with real redaction (MuPDF deletes the glyphs from the page content; a white box would
// leave the old text underneath), and the new value is written in the same place.
//
// What stays from the bank's file: every other glyph with its original font and text encoding,
// lines, boxes, logos, page sizes and the page structure. What changes: the redacted values
// (drawn again in Helvetica), metadata, annotations, forms, bookmarks and attachments (removed),
// and encryption (removed). The output is a full new save, never an incremental update.
//
// mupdf, pdf-lib and pdf.js are passed in, so this runs in a browser and in Node.

import { PasswordNeeded, makeRng, makeRules, planRandomAmounts, pageTexts, fold, checkBalanceChain, wordSet, leakLabel, inText } from "./clean-core.mjs";

const PAYMENT_SLIP = /linha digit[aá]vel|c[oó]digo de barras|ficha de compensa[cç][aã]o|autentica[cç][aã]o mec[aâ]nica|pix copia e cola|qr ?code/i;

/** Every decoded stream and string in the file, folded, for the whole-file leak check. */
async function fileStrings(PDFLib, bytes) {
  const { PDFDocument, PDFRawStream, PDFString, PDFHexString, decodePDFRawStream } = PDFLib;
  const doc = await PDFDocument.load(bytes, { updateMetadata: false });
  // Font programs are binary: by chance they hold digit runs, which are not data.
  const fontFiles = new Set();
  for (const [, obj] of doc.context.enumerateIndirectObjects()) {
    const dict = obj.dict ?? obj;
    if (!dict?.get) continue;
    for (const key of ["FontFile", "FontFile2", "FontFile3"]) {
      const ref = dict.get(PDFLib.PDFName.of(key));
      if (ref) fontFiles.add(ref.toString());
    }
  }
  const parts = [];
  for (const [ref, obj] of doc.context.enumerateIndirectObjects()) {
    if (fontFiles.has(ref.toString())) continue;
    if (obj instanceof PDFRawStream) {
      try { parts.push(new TextDecoder("latin1").decode(decodePDFRawStream(obj).decode())); }
      catch { /* a filter pdf-lib cannot decode (images): already removed above */ }
    }
  }
  const walk = (o, depth = 0) => {
    if (!o || depth > 6) return;
    if (o instanceof PDFString || o instanceof PDFHexString) { parts.push(o.decodeText()); return; }
    if (o.entries) for (const [, v] of o.entries()) walk(v, depth + 1);
    if (o.asArray) for (const v of o.asArray()) walk(v, depth + 1);
  };
  const streamCount = parts.length;
  for (const [, obj] of doc.context.enumerateIndirectObjects()) walk(obj.dict ?? obj);
  walk(doc.context.trailerInfo.Info && doc.context.lookup(doc.context.trailerInfo.Info));
  const joined = parts.join("\n");
  return { all: fold(joined), spaced: joined.normalize("NFD").replace(/[\u0300-\u036f]/g, "").toLowerCase(), strings: parts.slice(streamCount).join("\n") };
}

/** Is `original` in the file's decoded text? A number counts only as a whole number: page drawing
 *  code is full of coordinates ("40.31337"), and folding away the spaces would also join
 *  "1 68 557" into one run. So numbers are matched with their spaces and digit edges kept. */
export function inFile(file, original) {
  if (!/\d/.test(original)) return file.all.includes(fold(original));
  const parts = original.normalize("NFD").replace(/[\u0300-\u036f]/g, "").toLowerCase().trim().split(/\s+/);
  const body = parts.map((x) => x.replace(/[.*+?^${}()|[\]\\]/g, "\\$&")).join("\\s*");
  // Not after a digit or "digit." (a coordinate's decimals), but after a plain dot it counts ("Ag.31337").
  return new RegExp(`(?<!\\d)(?<!\\d\\.)${body}(?!\\.?\\d)`).test(file.spaced);
}

/** Groups MuPDF characters into visual rows (a bank table row is often several MuPDF lines). */
export function visualRows(chars) {
  const rows = [];
  for (const ch of chars) {
    const tol = Math.max(1.5, ch.size * 0.35);
    let row = rows.find((r) => Math.abs(r.y - ch.origin[1]) <= tol);
    if (!row) { row = { y: ch.origin[1], chars: [] }; rows.push(row); }
    row.chars.push(ch);
  }
  rows.sort((a, b) => a.y - b.y);
  for (const row of rows) {
    row.chars.sort((a, b) => a.origin[0] - b.origin[0]);
    const out = [];
    let prev = null;
    for (const ch of row.chars) {
      if (prev) {
        const gap = ch.quad[0] - prev.quad[2];
        if (gap > ch.size * 0.25 && prev.c !== " " && ch.c !== " ") out.push({ ch: " ", src: null });
      }
      out.push({ ch: ch.c, src: ch });
      prev = ch;
    }
    row.cells = out;
    row.text = out.map((c) => c.ch).join("");
  }
  return rows;
}

/**
 * Runs the rules over one row and returns the edits: which original characters to remove, and
 * the text to write in their place. A later rule that overlaps an earlier edit merges with it.
 */
const root = (g) => { while (g && g.into) g = g.into; return g; };

// A row that ENDS with an account label, maybe followed only by the amount column
// ("... ITAÚ (0341) Agência:        300,00"): its number wrapped onto the next row.
const LABEL_AT_END = /\b(ag[êe]ncia|conta(?:\s+corrente)?|c\/c)\s*[:nº°.]*\s*(?:[-+]?\s*(?:R\$)?\s*[\d.]+,\d{2}\s*[DC]?\s*)?$/i;
const WRAPPED_NUMBER = /^\s*(?!\d{1,2}\/\d{1,2}\/\d{2,4})(?![\d.\-/]*,\d)\d(?:[\d.\-/]*\d)?(?![\d,])/g;

function editsForRow(row, rules, counts, leaks, ctx) {
  let chars = row.cells.map((c) => ({ ...c, group: null }));
  const groups = [];
  const label = ctx.labelAbove;
  const all = label ? [{
    kind: "account", re: WRAPPED_NUMBER, replace: (m) => rules.fakeDigits(m),
    leak: (m) => `${label} ${m.trim()}`,
  }, ...rules] : rules;
  for (const rule of all) {
    const text = chars.map((c) => c.ch).join("");
    rule.re.lastIndex = 0;
    const out = [];
    let last = 0;
    for (const m of text.matchAll(rule.re)) {
      const span = chars.slice(m.index, m.index + m[0].length);
      // Text an earlier rule already wrote (a fake account number) is not matched again: it
      // would add the FAKE value to the leak list.
      if (span.every((c) => c.group)) continue;
      const replacement = rule.kind === "money" ? rule.replace(m, ctx) : rule.replace(...m);
      if (replacement === m[0]) continue;
      const group = { src: [], dead: false, into: null };
      for (const c of span) {
        const g = root(c.group);
        if (g && g !== group) {
          if (!g.dead) { group.src.push(...g.src); g.dead = true; g.into = group; }
        } else if (!g && c.src) group.src.push(c.src);
      }
      groups.push(group);
      out.push(...chars.slice(last, m.index));
      for (const ch of replacement) out.push({ ch, src: null, group });
      last = m.index + m[0].length;
      counts[rule.kind] = (counts[rule.kind] || 0) + 1;
      if (rule.leak === true) { leaks.add(m[0]); rules.leakKinds?.set(m[0], rule.kind); }
      else if (typeof rule.leak === "function") { const l = rule.leak(m[0]); leaks.add(l); rules.leakKinds?.set(l, rule.kind); }
      else if (typeof rule.leak === "string") leaks.add(rule.leak);
    }
    out.push(...chars.slice(last));
    chars = out;
  }
  // A group merged into a later one hands over ALL its characters: the ones the later rule did
  // not touch too ("Conta 123456-7" → account rule, then "123456" → long-number rule: the text
  // drawn is still "Conta 848222-2", not just "848222").
  return groups.filter((g) => !g.dead && g.src.length).map((g) => ({
    src: g.src,
    text: chars.filter((c) => root(c.group) === g).map((c) => c.ch).join(""),
  }));
}

const union = (quads) => quads.reduce((r, q) => [
  Math.min(r[0], q[0], q[4]), Math.min(r[1], q[1], q[3]),
  Math.max(r[2], q[2], q[6]), Math.max(r[3], q[5], q[7]),
], [Infinity, Infinity, -Infinity, -Infinity]);

/**
 * @returns {{ cleanBytes, stats, chain, amounts, leaksFound, review, cleanText }}
 */
export async function redactPdf({ mupdf, PDFLib, pdfjs, data, password, terms = [], amountMode = "random", k, seed, wordKey }) {
  const rng = makeRng(seed);
  const factor = k ?? 2 + Math.floor(rng() * 4);
  wordKey ??= String(rng());

  const doc = mupdf.Document.openDocument(data.slice(0), "application/pdf");
  if (doc.needsPassword()) {
    if (!password) throw new PasswordNeeded(false);
    if (!doc.authenticatePassword(password)) throw new PasswordNeeded(true);
  }
  const pdf = doc.asPDF();
  if (!pdf) throw new Error("not a PDF");

  // 1. Read every character with its box, and build visual rows.
  const pages = [];
  for (let i = 0; i < doc.countPages(); i++) {
    const page = pdf.loadPage(i);
    const chars = [];
    const images = [];
    page.toStructuredText("preserve-whitespace,preserve-images").walk({
      onChar(c, origin, font, size, quad, color) { chars.push({ c, origin, size, quad, color, font: font.getName() }); },
      onImageBlock(bbox) { images.push(bbox); },
    });
    const rows = visualRows(chars);
    // A payment slip (boleto) or Pix page carries the amount, the payee and the payer in its
    // barcode or QR code, drawn as an image OR as vector bars. Text rules cannot see inside them.
    const paymentSlip = PAYMENT_SLIP.test(rows.map((r) => r.text).join("\n"));
    pages.push({ page, rows, images, paymentSlip, bounds: page.getBounds() });
  }

  // 2. Plan the new amounts and run the rules (the same rules as version 1).
  const originalText = pages.map((p) => p.rows.map((r) => r.text));
  const plan = amountMode === "random" ? planRandomAmounts(originalText, rng) : null;
  const ctx = (p, pageIndex, line) => ({
    page: pageIndex, line, amountIndex: 0,
    labelAbove: line > 0 ? p.rows[line - 1].text.match(LABEL_AT_END)?.[1] : undefined,
  });
  // Dry run: every real value the rules will replace, so no fake can be equal to one of them.
  const reserved = new Set();
  const dry = makeRules({ terms, k: factor, plan, rng: makeRng((seed ?? 1) + 7919), fakes: new Map(), wordKey });
  pages.forEach((p, pageIndex) => p.rows.forEach((row, line) => editsForRow(row, dry, {}, reserved, ctx(p, pageIndex, line))));
  const rules = makeRules({ terms, k: factor, plan, rng, fakes: new Map(), wordKey, reserved });
  const counts = {};
  const leaks = new Set();
  const edits = pages.map((p, pageIndex) => p.rows.flatMap((row, line) =>
    editsForRow(row, rules, counts, leaks, ctx(p, pageIndex, line))));

  // 3a. Images. A logo is harmless, but a barcode, a QR code, a signature or a scanned page is
  //     not, and nothing here can tell them apart. So every image is removed. On a payment-slip
  //     page, all vector drawing goes too (boletos often draw their barcode as thin bars).
  const P = mupdf.PDFPage;
  const removed = { images: 0, paymentSlipPages: 0 };
  pages.forEach((p) => {
    const rects = p.paymentSlip ? [p.bounds] : p.images;
    if (!rects.length) return;
    for (const rect of rects) p.page.createAnnotation("Redact").setRect(rect);
    p.page.applyRedactions(false, P.REDACT_IMAGE_REMOVE,
      p.paymentSlip ? P.REDACT_LINE_ART_REMOVE_IF_TOUCHED : P.REDACT_LINE_ART_NONE, P.REDACT_TEXT_NONE);
    removed.images += p.images.length;
    if (p.paymentSlip) removed.paymentSlipPages++;
  });

  // 3b. Text: the glyphs under each box are deleted from the page content.
  pages.forEach((p, i) => {
    if (!edits[i].length) return;
    for (const e of edits[i]) {
      e.rect = union(e.src.map((c) => c.quad));
      // The box to erase is only the middle band of the text line (x-height), not the full glyph
      // box: on rows set close together, the full box reaches into the row above and erased its
      // text too. MuPDF removes a glyph when the box holds its centre, which this band still does.
      const top = Math.min(...e.src.map((c) => c.origin[1] - 0.6 * c.size));
      const bottom = Math.max(...e.src.map((c) => c.origin[1] - 0.1 * c.size));
      const annot = p.page.createAnnotation("Redact");
      annot.setRect([e.rect[0], top, e.rect[2], bottom]);
    }
    p.page.applyRedactions(false, P.REDACT_IMAGE_NONE, P.REDACT_LINE_ART_NONE, P.REDACT_TEXT_REMOVE);
  });
  const redacted = pdf.saveToBuffer("encrypt=none,garbage=4,compress").asUint8Array().slice(0);
  doc.destroy?.();

  // 4. Write the new values in place, and remove everything that can carry private data besides
  //    the page text. pdf-lib always writes a full new file (no incremental update).
  const { PDFDocument, StandardFonts, PDFName, rgb, grayscale, cmyk, pushGraphicsState, popGraphicsState,
    beginText, endText, setFontAndSize, setTextMatrix, showText, setFillingColor, PDFOperator,
    PDFOperatorNames, asPDFNumber } = PDFLib;
  // The new value takes the color of the text it replaces (white text on a dark band stays white).
  // MuPDF gives the color as components of the text's color space: 1 = gray, 3 = RGB, 4 = CMYK.
  const toColor = (c) => {
    const v = Array.from(c ?? []).map((x) => Math.min(1, Math.max(0, Number(x) || 0)));
    if (v.length === 1) return grayscale(v[0]);
    if (v.length === 3) return rgb(v[0], v[1], v[2]);
    if (v.length === 4) return cmyk(v[0], v[1], v[2], v[3]);
    return rgb(0, 0, 0);
  };
  const out = await PDFDocument.load(redacted, { updateMetadata: false });
  const font = await out.embedFont(StandardFonts.Helvetica);
  const safe = (s) => [...s].map((ch) => { try { font.encodeText(ch); return ch; } catch { return "?"; } }).join("");
  out.getPages().forEach((page, i) => {
    const [bx0, by0] = pages[i].bounds;
    const height = page.getHeight();
    for (const e of edits[i]) {
      const first = e.src.reduce((a, b) => (b.origin[0] < a.origin[0] ? b : a));
      const text = safe(e.text);
      // Same font size as the bank's text, squeezed sideways (Tz) so it fits the width of what it
      // replaces: Helvetica is wider than most bank fonts, and a fake word must not run into the
      // next word or amount.
      const room = e.rect[2] - e.rect[0];
      const natural = font.widthOfTextAtSize(text, first.size);
      const squeeze = natural > room && room > 0 ? Math.max(25, (100 * room) / natural) : 100;
      const fontKey = page.node.newFontDictionary(font.name, font.ref);
      page.pushOperators(
        pushGraphicsState(),
        setFillingColor(toColor(first.color)),
        beginText(),
        setFontAndSize(fontKey, first.size),
        PDFOperator.of(PDFOperatorNames.SetTextHorizontalScaling, [asPDFNumber(squeeze)]),
        setTextMatrix(1, 0, 0, 1, first.origin[0] - bx0, height - (first.origin[1] - by0)),
        showText(font.encodeText(text)),
        endText(),
        popGraphicsState(),
      );
    }
    // Page-level extras: a /Thumb is a picture of the ORIGINAL page, private values included.
    for (const key of ["Annots", "Thumb", "Metadata", "PieceInfo", "B", "AA"]) page.node.delete(PDFName.of(key));
  });
  for (const key of ["Metadata", "AcroForm", "Outlines", "Names", "OpenAction", "PieceInfo", "StructTreeRoot"]) {
    out.catalog.delete(PDFName.of(key));
  }
  const info = out.getInfoDict();
  for (const key of info.keys()) info.delete(key);
  out.setTitle("Finova test fixture");
  out.setProducer("Finova PDF cleaner");
  out.setCreator("Finova PDF cleaner");
  // pdf-lib keeps objects that nothing points to any more (the old XMP, thumbnails, …) in the
  // file. A last MuPDF save with garbage collection drops them.
  const withOrphans = await out.save({ useObjectStreams: false });
  const finalDoc = mupdf.Document.openDocument(withOrphans, "application/pdf");
  const cleanBytes = finalDoc.asPDF().saveToBuffer("garbage=4,compress").asUint8Array().slice(0);
  finalDoc.destroy?.();

  // 4b. Leak check over the whole FILE, not just the page text: every decoded stream (XMP,
  //     content, fonts) and every string object, read back from the saved bytes.
  const file = await fileStrings(PDFLib, cleanBytes);
  const fileWords = file.strings;

  // 5. Leak check on the new file, as in version 1.
  const texts = await pageTexts(pdfjs, cleanBytes);
  const folded = fold(texts.join("\n"));
  const digitsOnly = texts.join("\n").replace(/\D/g, "");
  const leaksFound = [];
  for (const original of leaks) {
    const digits = original.replace(/\D/g, "");
    if (fold(original) && inText(folded, original)) leaksFound.push(leakLabel(original, rules));
    else if (digits.length >= 8 && digitsOnly.includes(digits)) leaksFound.push(leakLabel(original, rules));
    else if (original.trim().length >= 4 && inFile(file, original)) leaksFound.push(`${leakLabel(original, rules)}, dentro do arquivo`);
  }
  // Words: page text and the file's string objects (metadata, names), whole words only. Font
  // programs are left out on purpose: a font named "Times" must not count as the word "times".
  const outWords = wordSet(texts.join("\n") + "\n" + fileWords);
  for (const w of rules.wordLeaks) if (outWords.has(fold(w))) leaksFound.push(`${w} (nome ou palavra)`);

  const review = [];
  texts.forEach((t, page) => t.split("\n").forEach((line) => {
    if (/\b(titular|nome|cliente|portador|pagador|favorecid[oa]|benefici[aá]ri[oa]|destinat[aá]ri[oa]|remetente|sr\.?|sra\.?)\b/i.test(line)
        || /\b(pix|ted|doc|transf\w*)\b/i.test(line)) review.push({ page: page + 1, line });
  }));

  const allChars = pages.flatMap((p) => p.rows.flatMap((r) => r.cells.filter((c) => c.src)));
  const stats = {
    pages: pages.length,
    pagesWithoutText: pages.filter((p) => !p.rows.length).length,
    characters: allChars.length,
    fonts: [...new Set(allChars.map((c) => c.src.font))].length,
    edits: edits.flat().length,
    imagesRemoved: removed.images,
    paymentSlipPagesWiped: removed.paymentSlipPages,
    replaced: counts,
    hiddenValues: leaks.size,
    wordsReplaced: rules.wordLeaks.size,
  };
  return {
    cleanBytes, factor, amountMode, stats, leaksFound, review, cleanText: texts,
    amounts: plan ? { ...plan.adjusted } : null,
    chain: {
      original: checkBalanceChain(originalText.flat()),
      clean: checkBalanceChain(texts.flatMap((t) => t.split("\n"))),
    },
  };
}
