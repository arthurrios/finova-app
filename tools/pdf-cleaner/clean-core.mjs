// clean-core.mjs — Finova PDF cleaner, the part that does the work.

import { fakeWord, isVocabulary, WORD_RE } from "./words.mjs";
//
// Reads a bank PDF with pdf.js, replaces private data, and writes a BRAND-NEW PDF with pdf-lib.
// The bank's PDF is never edited: its fonts often lack the glyphs new text would need, and an
// edited file can keep old objects. A new file carries nothing from the old one but the text we
// draw.
//
// Runs in a browser (the clean-up page) and in Node (tests). pdf.js and pdf-lib are passed in.

/** Error the page shows as a password prompt. `wrong` is true after a bad try. */
export class PasswordNeeded extends Error {
  constructor(wrong) {
    super(wrong ? "wrong password" : "password needed");
    this.wrong = wrong;
  }
}

// ---------------------------------------------------------------- random

export function makeRng(seed = (Math.random() * 2 ** 32) >>> 0) {
  let s = seed >>> 0 || 1;
  return () => {
    // xorshift32
    s ^= s << 13; s >>>= 0;
    s ^= s >>> 17;
    s ^= s << 5; s >>>= 0;
    return s / 2 ** 32;
  };
}

// ---------------------------------------------------------------- text helpers

const ACCENTS = {
  a: "aáàâãä", e: "eéèêë", i: "iíìîï", o: "oóòôõö", u: "uúùûü", c: "cç", n: "nñ",
};

const KIND_LABELS = {
  cpf: "CPF", cnpj: "CNPJ", card: "cartão", account: "agência ou conta", cep: "CEP",
  phone: "telefone", email: "e-mail", "long-number": "número longo", term: "palavra da lista",
};
/** "123.456.789-00 (CPF)": what was found, and which rule hid it, for the leak list. */
export function leakLabel(original, rules) {
  const kind = rules.leakKinds?.get(original);
  return kind ? `${original} (${KIND_LABELS[kind] ?? kind})` : original;
}

/** Is `original` in the folded text? A value that ends in a digit must not run on into more
 *  digits: "Agência: 1" is not found inside "Agência: 14". */
export function inText(folded, original) {
  const f = fold(original);
  if (!/\d$/.test(f)) return folded.includes(f);
  for (let at = folded.indexOf(f); at >= 0; at = folded.indexOf(f, at + 1)) {
    if (!/\d/.test(folded[at + f.length] ?? "")) return true;
  }
  return false;
}

/** Every word in a text, folded, for the word-by-word leak check. */
export function wordSet(text) {
  return new Set([...text.matchAll(WORD_RE)].map((m) => fold(m[0])));
}

/** Lower case, no accents, no spaces. Used by the leak check. */
export function fold(text) {
  return text.normalize("NFD").replace(/[\u0300-\u036f]/g, "").toLowerCase().replace(/\s+/g, "");
}

function escapeRe(s) {
  return s.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
}

/** A regex for a typed term: any case, any accent, any run of spaces. */
function termRegex(term) {
  const parts = term.trim().split(/\s+/).map((word) =>
    [...word.normalize("NFD").replace(/[\u0300-\u036f]/g, "").toLowerCase()]
      .map((ch) => (ACCENTS[ch] ? `[${ACCENTS[ch]}${ACCENTS[ch].toUpperCase()}]` : escapeRe(ch)))
      .join(""));
  return new RegExp(parts.join("\\s*"), "giu");
}

// ---------------------------------------------------------------- the rules

function formatCents(value) {
  const str = (value < 0n ? -value : value).toString().padStart(3, "0");
  const intPart = str.slice(0, -2).replace(/\B(?=(\d{3})+(?!\d))/g, ".");
  return `${value < 0n ? "-" : ""}${intPart},${str.slice(-2)}`;
}

/**
 * Self-check for running balances: on each row line with a row amount and a balance, does
 * previous balance + row = this balance? Run on the original and on the clean text.
 */
export function checkBalanceChain(lines) {
  let prev = null, checked = 0, ok = 0;
  for (const text of lines) {
    const kind = classifyLine(text);
    const amounts = [...text.matchAll(MONEY_RE)].map((m) => {
      const before = text.slice(0, m.index);
      const after = text.slice(m.index + m[0].length);
      const neg = /-\s*(r\$\s*)?$/i.test(before) || /^\s*(-|d\b)/i.test(after);
      const v = BigInt(m[1].replace(/\./g, "") + m[2]);
      return neg ? -v : v;
    });
    if (kind === "balance" && amounts.length) prev = amounts[amounts.length - 1];
    if (kind === "row" && amounts.length >= 2) {
      if (prev !== null) { checked++; if (prev + amounts[0] === amounts[amounts.length - 1]) ok++; }
      prev = amounts[amounts.length - 1];
    }
  }
  return { checked, ok };
}

// ---------------------------------------------------------------- random amounts that still add up

/** What one line is, from its words. Decided on the ORIGINAL line text. */
export function classifyLine(text) {
  const t = fold(text.replace(/\s+/g, " ")).replace(/\s/g, "");
  const raw = text.toLowerCase().normalize("NFD").replace(/[̀-ͯ]/g, "");
  if (/\b(sub)?total\b|valor da fatura|total a pagar|valor total/.test(raw)) {
    if (/debito|saida|debit/.test(raw)) return "total-debit";
    if (/credito|entrada|credit/.test(raw)) return "total-credit";
    return "total";
  }
  if (/\bsaldo\b/.test(raw)) return "balance";
  if (/limite|minimo|\bcet\b|taxa/.test(raw)) return "info";
  if (/^\s*(\d{2}\/\d{2}(\/\d{2,4})?|\d{2}\s+(jan|fev|mar|abr|mai|jun|jul|ago|set|out|nov|dez)\w*)\b/.test(raw)) return "row";
  void t;
  return "other";
}

export const MONEY_RE = /(?<![\d.,])(\d{1,3}(?:\.\d{3})+|\d+),(\d{2})(?![\d])(?!\s?%)/g;

/**
 * Random mode: plans every new amount BEFORE anything is written, because a fatura often prints
 * its total at the top, above the rows it sums.
 *
 * Row amounts get a random factor (0.5–2.0). Every amount that is a sum of rows is rebuilt from
 * the change in the rows, so the new file still adds up:
 *
 * - running balance (2nd amount on a row line) and "Saldo …" lines:
 *     new = old + offset + (row changes up to here)
 *   A "Saldo final/atual/disponível" line ABOVE all rows (a summary box) takes all row changes.
 * - "Total …": new = old + (row changes in its scope) + (offset if a "Saldo" line is in scope).
 *   Scope: the rows since the previous total; for a total above all rows, every row.
 * - "Total de débitos / créditos": the same, counting only rows of that sign, on magnitudes.
 * - "info" (limit, minimum payment) and "other" lines: their own random value, in no sum.
 *
 * `offset` (R$ 0–5.000) hides the opening balance. The sign of each amount is read from the text
 * around it ("-", "R$ -", a trailing "-" or "D"). It works in document order, so an extrato printed
 * newest-first gets wrong balances; the self-check reports that.
 *
 * Returns a map "page:line:n" → new signed value (negative = print a "-" in front).
 */
export function planRandomAmounts(pagesLines, rng) {
  const random = (v) => BigInt(Math.max(1, Math.round(Number(v) * (0.5 + rng() * 1.5))));
  const offset = BigInt(Math.round(rng() * 500000));
  const entries = [];
  let labelAbove = null;
  pagesLines.forEach((lines, page) => lines.forEach((text, line) => {
    let kind = classifyLine(text);
    const hasMoney = MONEY_RE.test(text); MONEY_RE.lastIndex = 0;
    // A big number alone on its line under a "Saldo …" heading ("Saldo final do período" / "R$ 2.500,00")
    // is that balance.
    // The heading can be 1–2 lines up: a summary box beside a column of other lines interleaves.
    if (kind === "other" && labelAbove && /^\s*(r\$)?\s*[-+]?\s*[\d.]+,\d{2}\s*$/i.test(text)) {
      kind = "balance"; text = `${labelAbove.text} ${text}`;
    }
    if (text.trim()) {
      if (kind === "balance" && !hasMoney) labelAbove = { text: text.trim(), left: 2 };
      else if (labelAbove && --labelAbove.left <= 0) labelAbove = null;
    }
    let n = 0;
    for (const m of text.matchAll(MONEY_RE)) {
      const before = text.slice(0, m.index);
      const after = text.slice(m.index + m[0].length);
      // "-" or the typographic minus "−" (Nubank faturas), before or after the amount.
      const negative = /[-−]\s*(r\$\s*)?$/i.test(before) || /^\s*([-−]|d\b)/i.test(after);
      entries.push({ key: `${page}:${line}:${n}`, n, kind, text, negative,
        original: BigInt(m[1].replace(/\./g, "") + m[2]) });
      n++;
    }
  }));

  // Grouped layout (Nubank extrato): no line starts with a date. A day heading carries a total
  // ("14 MAR 2026 Total de entradas + 150,00") and the lines BELOW it, up to the next total, are its
  // rows, unsigned: their sign comes from the total (entradas +, saídas -).
  const grouped = !entries.some((e) => e.kind === "row");
  if (grouped) {
    let group = null;
    entries.forEach((e, i) => {
      if (e.kind === "total-credit" || e.kind === "total-debit") {
        const next = entries[i + 1];
        group = next && next.kind === "other" && next.n === 0 ? e.kind : null;
        if (group) e.header = true;
      } else if (e.kind === "total" || e.kind === "balance") {
        group = null;
      } else if (group && e.kind === "other" && e.n === 0) {
        e.kind = "row";
        e.negative = group === "total-debit";
      }
    });
  }

  // A section heading with one amount right ABOVE dated rows ("Maria F Souza  R$ 1.200,00",
  // "Pagamentos  -R$ 800,00" in a Nubank fatura) is the sum of the rows below it.
  if (!grouped) entries.forEach((e, i) => {
    if (e.kind === "other" && e.n === 0 && entries[i + 1]?.kind === "row") e.section = true;
  });
  // Payment rows of a fatura: scrambled like purchases, but summed apart ("Pagamento recebido").
  const PAYMENT_ROW = /\bpagamento\s+(em|recebido|efetuado|de fatura)\b/i;

  const values = new Map();
  const adjusted = { rows: 0, balances: 0, totals: 0, independent: 0, signFlips: 0 };
  // Pass 1: rows.
  const change = entries.map(() => ({ signed: 0n, neg: 0n, pos: 0n }));
  entries.forEach((e, i) => {
    if (e.kind !== "row" || e.n !== 0) return;
    const v = random(e.original);
    const d = v - e.original;
    change[i] = { signed: e.negative ? -d : d, neg: e.negative ? d : 0n, pos: e.negative ? 0n : d };
    values.set(e.key, e.negative ? v : v); // magnitude; the "-" stays in the text
    adjusted.rows++;
  });
  const firstRow = entries.findIndex((e) => e.kind === "row");
  const sum = (from, to, field) => change.slice(from, to).reduce((a, c) => a + c[field], 0n);
  const hasBalance = (from, to) => entries.slice(from, to).some((e) => e.kind === "balance");
  const put = (e, signed) => {
    // The text keeps its own sign. If the value crossed zero, print a "-" (or count the flip).
    if (!e.negative && signed < 0n) { values.set(e.key, signed); return; }
    if (e.negative && signed > 0n) adjusted.signFlips++;
    values.set(e.key, signed < 0n ? -signed : signed);
  };

  // Grouped layout: totals are rebuilt as plain sums of the new rows, so a file whose totals did
  // not match its rows (an earlier clean-up) comes out consistent too.
  const rowSum = (from, to, negative) => entries.slice(from, to)
    .filter((x) => x.kind === "row" && x.negative === negative && values.has(x.key))
    .reduce((a, x) => a + values.get(x.key), 0n);
  const summaryEnd = entries.findIndex((x) => x.header);
  const initial = entries.find((x, j) => x.kind === "balance" && j < summaryEnd && /inicial|anterior/i.test(x.text));
  const yieldSum = entries.filter((x, j) => j < summaryEnd && x.kind === "other" && /rendimento/i.test(x.text))
    .reduce((a, x) => a + (x.negative ? -x.original : x.original), 0n);

  // Fatura summary box (Nubank style): "Fatura anterior", "Pagamento recebido", "Total de compras",
  // "Total a pagar", above the rows. "Fatura anterior" gets a random value; the rest are rebuilt as
  // sums of the new rows, so it adds up even when the
  // file had already been changed: compras = purchase rows, pago = payment rows,
  // a pagar = anterior - pago + compras.
  const label = (re) => entries.find((x, j) => (firstRow < 0 || j < firstRow) && re.test(x.text.normalize("NFD").replace(/[\u0300-\u036f]/g, "")));
  const fatura = {
    previous: label(/fatura anterior/i), paid: label(/pagamento recebido/i),
    purchases: label(/total de compras/i), due: null,
  };
  // "Total a pagar" also heads the installment-offer table: take the one right after "Total de compras".
  if (fatura.purchases) {
    const at = entries.indexOf(fatura.purchases);
    fatura.due = entries.find((x, j) => j > at && (firstRow < 0 || j < firstRow) && /total a pagar/i.test(x.text));
  }
  const faturaBox = fatura.previous && fatura.paid && fatura.purchases && fatura.due && !grouped;
  const rowValue = (x) => (values.has(x.key) ? values.get(x.key) : x.original) * (x.negative ? -1n : 1n);
  const rowsAll = entries.filter((x) => x.kind === "row" && x.n === 0);
  const purchasesNew = rowsAll.filter((x) => !PAYMENT_ROW.test(x.text)).reduce((a, x) => a + rowValue(x), 0n);
  const paidNew = -rowsAll.filter((x) => PAYMENT_ROW.test(x.text)).reduce((a, x) => a + rowValue(x), 0n);
  if (faturaBox) {
    const previousNew = random(fatura.previous.original);
    values.set(fatura.previous.key, previousNew);
    put(fatura.paid, fatura.paid.negative ? -paidNew : paidNew);
    put(fatura.purchases, purchasesNew);
    const prev = fatura.previous.negative ? -previousNew : previousNew;
    put(fatura.due, prev - paidNew + purchasesNew);
    adjusted.totals += 3;
  }
  const done = new Set(faturaBox ? Object.values(fatura).map((x) => x.key) : []);

  // Pass 2: balances and totals.
  let lastTotal = { total: -1, "total-debit": -1, "total-credit": -1 };
  entries.forEach((e, i) => {
    if (done.has(e.key)) return;
    const signedOld = e.negative ? -e.original : e.original;
    if (e.section) {
      let to = entries.findIndex((x, j) => j > i && x.kind !== "row");
      if (to < 0) to = entries.length;
      put(e, entries.slice(i + 1, to).filter((x) => x.n === 0).reduce((a, x) => a + rowValue(x), 0n));
      adjusted.totals++;
      return;
    }
    const isRowBalance = e.kind === "row" && e.n > 0;
    if (grouped && summaryEnd >= 0 && i < summaryEnd && e.kind.startsWith("total-")) {
      values.set(e.key, rowSum(0, entries.length, e.kind === "total-debit"));
      adjusted.totals++;
    } else if (grouped && e.header) {
      let to = entries.findIndex((x, j) => j > i && x.kind !== "row");
      values.set(e.key, rowSum(i + 1, to < 0 ? entries.length : to, e.kind === "total-debit"));
      adjusted.totals++;
    } else if (grouped && initial && summaryEnd >= 0 && i < summaryEnd && e.kind === "balance"
        && /final|atual|disponivel/i.test(e.text.normalize("NFD").replace(/[\u0300-\u036f]/g, ""))) {
      const start = (initial.negative ? -initial.original : initial.original) + offset;
      put(e, start + yieldSum + rowSum(0, entries.length, false) - rowSum(0, entries.length, true));
      adjusted.balances++;
    } else if (isRowBalance || e.kind === "balance") {
      const summaryAbove = e.kind === "balance" && firstRow >= 0 && i < firstRow
        && /final|atual|disponivel/i.test(e.text.normalize("NFD").replace(/[̀-ͯ]/g, ""));
      put(e, signedOld + offset + (summaryAbove ? sum(0, entries.length, "signed") : sum(0, i + 1, "signed")));
      adjusted.balances++;
    } else if (e.kind.startsWith("total")) {
      const above = !e.header && firstRow >= 0 && i < firstRow;
      let from = above ? 0 : lastTotal[e.kind] + 1;
      let to = above ? entries.length : i;
      if (e.header) {
        // A group heading's total sums the rows below it, up to the next total or balance.
        from = i + 1;
        to = entries.findIndex((x, j) => j > i && x.kind !== "row");
        if (to < 0) to = entries.length;
      }
      if (e.kind === "total") {
        put(e, signedOld + sum(from, to, "signed") + (hasBalance(from, to) ? offset : 0n));
      } else {
        const v = e.original + sum(from, to, e.kind === "total-debit" ? "neg" : "pos");
        values.set(e.key, v < 0n ? -v : v);
      }
      if (!above) lastTotal[e.kind] = i;
      adjusted.totals++;
    } else if (e.kind !== "row" && i < firstRow && /rendimento/i.test(e.text)) {
      // Yield in the summary box is part of "saldo final" (but of no total): kept as it is, so the
      // summary still adds up.
      values.set(e.key, e.original);
    } else if (e.kind !== "row") {
      values.set(e.key, random(e.original));
      adjusted.independent++;
    }
  });
  return { values, adjusted, offset };
}

/**
 * Builds the replacement rules. Order matters: money first (it changes length), then the
 * identity numbers (same length, digits only).
 */
export function makeRules({ terms, k, plan, rng, fakes, wordKey = String(rng()), reserved = new Set() }) {
  const fakeDigits = (original) => {
    if (!fakes.has(original)) {
      // Never a value that is real somewhere in the file ("Agência: 30" faked to another real
      // "Agência: 30"): the leak check could not tell it from a leftover. Short numbers collide often.
      let fake;
      for (let tries = 0; tries < 50; tries++) {
        fake = original.replace(/\d/g, () => String(Math.floor(rng() * 10)));
        if (fake !== original && !reserved.has(fake)) break;
      }
      fakes.set(original, fake);
    }
    return fakes.get(original);
  };

  const rules = [];

  // Typed terms: name, street, city, merchants the friend wants hidden.
  terms.filter((t) => t.trim().length >= 2).forEach((term, i) => {
    rules.push({ kind: "term", re: termRegex(term), replace: () => `OCULTO${i + 1}`, leak: term });
  });

  // Money in Brazilian format: 1.234,56 or 1234,56. Signs, "R$" and "D/C" are left as they are.
  // Not a percentage (14,25%).
  //
  // Two modes, and the friend picks:
  // - "scale": every amount × k (a whole number). Totals and running balances stay exact, which is
  //   what the totals check needs. It does NOT hide the amounts: every new amount is a multiple of
  //   k, so anyone can find k (the common divisor) and divide it back out.
  // - "random": every ROW amount × its own random factor (0.5–2.0), so the real amounts cannot be
  //   found. Totals and balances are then recomputed from the new rows (see MoneyScrambler), so
  //   they still add up, as far as the line rules can tell what each amount is.
  rules.push({
    kind: "money",
    re: MONEY_RE,
    replace: (m, ctx) => {
      const original = BigInt(m[1].replace(/\./g, "") + m[2]);
      const key = `${ctx.page}:${ctx.line}:${ctx.amountIndex++}`;
      const value = plan ? (plan.values.get(key) ?? original) : original * BigInt(k);
      return formatCents(value);
    },
  });

  const idRule = (kind, re) => rules.push({ kind, re, replace: (m) => fakeDigits(m), leak: true });

  idRule("email", /[\w.+-]+@[\w-]+(\.[\w-]+)+/g); // digits only change; letters handled below
  idRule("cpf", /\b\d{3}\.\d{3}\.\d{3}-\d{2}\b/g);
  // Masked CPF still shows 6 digits. Also when the line wraps after them ("•••.123.456-" / "••").
  idRule("cpf", /[*•xX]{3}\.\d{3}\.\d{3}(?:-[*•xX]{0,2})?/g);
  idRule("cnpj", /\b\d{2}\.\d{3}\.\d{3}\/\d{4}-\d{2}\b/g);
  // A CNPJ cut by a line wrap ("12.345.678/0001-" / "90", or "98.765.432" / "/0001-10"). Not an amount.
  idRule("cnpj", /\b\d{2}\.\d{3}\.\d{3}(?:\/\d{4}-?)?(?![\d,]|\.\d|\/\d)/g);
  idRule("card", /\b(?:\d{4}[ .-]?){3}\d{4}\b/g);
  idRule("card", /(?:[*•xX]{4}[ .-]?){1,3}\d{4}\b/g);
  idRule("card", /\bfinal\s+\d{4}\b/gi);
  idRule("cep", /\b\d{5}-\d{3}\b/g);
  idRule("phone", /\(?\b\d{2}\)?\s?9?\d{4}-\d{4}\b/g);
  // An account or branch number: digits, dots, dashes and "/" ("0001/12345-6"), no spaces. It may
  // not START with a date, so "Extrato de conta corrente 01/12/2026 21:44" (the issue date and
  // time) is not taken for one.
  // Nor an amount ("Agência: 1.234,56", when the amount column sits right after a wrapped label).
  // Short numbers count too: agências have 1 to 4 digits ("Agência: 321").
  idRule("account", /\b(?:ag[êe]ncia|ag\.?|conta(?:\s+corrente)?|c\/c|cc)\s*[:nº°.]*\s*(?!\d{1,2}\/\d{1,2}\/\d{2,4})(?![\d.\-/]*,\d)\d(?:[\d.\-/]*\d)?(?![\d,])/gi);
  idRule("long-number", /\b\d{5,}\b/g);

  // Email: also hide the letters, not just the digits.
  rules[rules.findIndex((r) => r.kind === "email")].replace = () => "email@exemplo.com";
  rules.fakeDigits = fakeDigits;

  // Last: every word that is not statement vocabulary becomes a fake word (names, streets,
  // cities, merchants). See words.mjs. The originals go in their own leak set, checked word by
  // word (a substring check would find "ana" inside "banana").
  rules.wordLeaks = new Set();
  rules.leakKinds = new Map();
  rules.push({
    kind: "word",
    re: WORD_RE,
    replace: (m) => {
      if (isVocabulary(m)) return m;
      rules.wordLeaks.add(m);
      return fakeWord(m, wordKey);
    },
  });
  return rules;
}

// ---------------------------------------------------------------- lines

/**
 * Groups text pieces into lines and joins them into one string per line, keeping, for every
 * character, which piece it came from. Rules then run on whole lines, so a number split over
 * two pieces ("R$" + "1.234,56", or one piece per letter) is still found.
 */
function buildLines(items) {
  const sorted = items
    .map((it, index) => ({ ...it, index }))
    .filter((it) => it.str.length > 0)
    .sort((a, b) => b.y - a.y || a.x - b.x);

  const lines = [];
  for (const it of sorted) {
    const tol = Math.max(1.5, it.size * 0.35);
    let line = lines.find((l) => Math.abs(l.y - it.y) <= tol);
    if (!line) { line = { y: it.y, items: [] }; lines.push(line); }
    line.items.push(it);
  }
  for (const line of lines) {
    line.items.sort((a, b) => a.x - b.x);
    const chars = [];
    let prev = null;
    for (const it of line.items) {
      if (prev) {
        const gap = it.x - (prev.x + prev.width);
        if (gap > it.size * 0.15 && !/\s$/.test(prev.str) && !/^\s/.test(it.str)) {
          chars.push({ ch: " ", owner: -1 });
        }
      }
      for (const ch of it.str) chars.push({ ch, owner: it.index });
      prev = it;
    }
    line.chars = chars;
  }
  return lines;
}

/** Runs every rule over one line. A match's new text goes to the piece of its first character. */
function cleanLine(line, rules, counts, leaks, ctx) {
  let chars = line.chars;
  for (const rule of rules) {
    const text = chars.map((c) => c.ch).join("");
    rule.re.lastIndex = 0;
    const out = [];
    let last = 0;
    for (const m of text.matchAll(rule.re)) {
      const start = m.index;
      const end = start + m[0].length;
      const owner = chars.slice(start, end).find((c) => c.owner >= 0)?.owner ?? -1;
      const replacement = rule.kind === "money" ? rule.replace(m, ctx) : rule.replace(...m);
      if (replacement === m[0]) continue;
      out.push(...chars.slice(last, start));
      for (const ch of replacement) out.push({ ch, owner, changed: true });
      last = end;
      counts[rule.kind] = (counts[rule.kind] || 0) + 1;
      if (rule.leak === true) { leaks.add(m[0]); rules.leakKinds?.set(m[0], rule.kind); }
      else if (typeof rule.leak === "string") leaks.add(rule.leak);
    }
    out.push(...chars.slice(last));
    chars = out;
  }
  return chars;
}

// ---------------------------------------------------------------- reading

async function openPdf(pdfjs, data, password) {
  try {
    return await pdfjs.getDocument({
      data, password, isEvalSupported: false, disableFontFace: true, useSystemFonts: false,
      verbosity: 0,
    }).promise;
  } catch (e) {
    if (e?.name === "PasswordException") throw new PasswordNeeded(e.code === 2);
    throw e;
  }
}

async function readPages(doc) {
  const pages = [];
  for (let n = 1; n <= doc.numPages; n++) {
    const page = await doc.getPage(n);
    const [x0, y0, x1, y1] = page.view;
    const content = await page.getTextContent();
    const items = content.items
      .filter((it) => typeof it.str === "string")
      .map((it) => {
        const [a, b, c, d, e, f] = it.transform;
        return {
          str: it.str,
          x: e - x0,
          y: f - y0,
          size: Math.hypot(c, d) || it.height || 10,
          angle: Math.atan2(b, a) * (180 / Math.PI),
          width: it.width,
        };
      });
    pages.push({ width: x1 - x0, height: y1 - y0, rotate: page.rotate, items });
  }
  return pages;
}

export async function pageTexts(pdfjs, bytes) {
  const doc = await openPdf(pdfjs, bytes.slice(0));
  const pages = await readPages(doc);
  await doc.destroy();
  return pages.map((p) => buildLines(p.items).map((l) => l.chars.map((c) => c.ch).join("")).join("\n"));
}

// ---------------------------------------------------------------- the whole job

/**
 * @param {object} o
 * @param {object} o.pdfjs  pdf.js module
 * @param {object} o.PDFLib pdf-lib module
 * @param {Uint8Array} o.data  the bank PDF (never changed, never sent anywhere)
 * @param {string} [o.password] used once, in memory
 * @param {string[]} [o.terms] words to hide (name, street, ...)
 * @param {number} [o.k] amount multiplier, a whole number 2–5; random when absent
 * @param {number} [o.seed] for tests only
 */
export async function cleanPdf({ pdfjs, PDFLib, data, password, terms = [], k, seed, amountMode = "scale", wordKey }) {
  const rng = makeRng(seed);
  const factor = k ?? 2 + Math.floor(rng() * 4);
  wordKey ??= String(rng());
  const doc = await openPdf(pdfjs, data.slice(0), password);
  const pages = await readPages(doc);
  await doc.destroy();

  const counts = {};
  const leaks = new Set();
  const pageLines = pages.map((p) => buildLines(p.items));
  const originalText = pageLines.map((lines) => lines.map((l) => l.chars.map((c) => c.ch).join("")));
  const plan = amountMode === "random" ? planRandomAmounts(originalText, rng) : null;
  const rules = makeRules({ terms, k: factor, plan, rng, fakes: new Map(), wordKey });

  // Clean every line, then give each piece back its new text.
  const cleanedPages = pages.map((page, pageIndex) => {
    const newText = page.items.map(() => "");
    const changed = page.items.map(() => false);
    for (const [lineIndex, line] of pageLines[pageIndex].entries()) {
      const ctx = { page: pageIndex, line: lineIndex, amountIndex: 0 };
      for (const c of cleanLine(line, rules, counts, leaks, ctx)) {
        if (c.owner < 0) continue;
        newText[c.owner] += c.ch;
        if (c.changed) changed[c.owner] = true;
      }
    }
    return { ...page, items: page.items.map((it, i) => ({ ...it, str: newText[i], changed: changed[i] })) };
  });

  // Write the new PDF.
  const { PDFDocument, StandardFonts, degrees } = PDFLib;
  const out = await PDFDocument.create();
  out.setTitle("Finova test fixture");
  out.setAuthor("");
  out.setSubject("");
  out.setKeywords([]);
  out.setCreator("Finova PDF cleaner");
  out.setProducer("Finova PDF cleaner");
  out.setCreationDate(new Date(0));
  out.setModificationDate(new Date(0));
  const font = await out.embedFont(StandardFonts.Helvetica);

  const safe = (s) => [...s].map((ch) => {
    try { font.encodeText(ch); return ch; } catch { return "?"; }
  }).join("");

  for (const page of cleanedPages) {
    const p = out.addPage([page.width, page.height]);
    for (const it of page.items) {
      const text = safe(it.str.replace(/\s+$/, ""));
      if (!text.trim()) continue;
      let size = it.size;
      // Keep the text inside its old width (changed or not), so it does not run into the next
      // column. This fallback path shrinks the font size; the MuPDF path squeezes sideways.
      const w = font.widthOfTextAtSize(text, size);
      if (it.width > 0 && w > it.width * 1.05) size *= Math.max(0.35, (it.width * 1.02) / w);
      p.drawText(text, { x: it.x, y: it.y, size, font, rotate: degrees(it.angle) });
    }
  }
  const cleanBytes = await out.save({ useObjectStreams: true });

  // Leak check: read the NEW file back and look for anything we replaced.
  const texts = await pageTexts(pdfjs, cleanBytes);
  const folded = fold(texts.join("\n"));
  const digitsOnly = texts.join("\n").replace(/\D/g, "");
  const found = [];
  for (const original of leaks) {
    const digits = original.replace(/\D/g, "");
    if (fold(original) && inText(folded, original)) found.push(leakLabel(original, rules));
    else if (digits.length >= 8 && digitsOnly.includes(digits)) found.push(leakLabel(original, rules));
  }
  const outWords = wordSet(texts.join("\n"));
  for (const w of rules.wordLeaks) if (outWords.has(fold(w))) found.push(`${w} (nome ou palavra)`);

  // Facts for the test report.
  const all = pages.flatMap((p) => p.items).filter((it) => it.str.trim());
  const chars = all.reduce((n, it) => n + it.str.length, 0);
  const stats = {
    pages: pages.length,
    pagesWithoutText: pages.filter((p) => !p.items.some((it) => it.str.trim())).length,
    textPieces: all.length,
    averageCharsPerPiece: all.length ? +(chars / all.length).toFixed(1) : 0,
    singleCharPieces: all.filter((it) => it.str.trim().length === 1).length,
    rotatedPieces: all.filter((it) => Math.abs(it.angle) > 1).length,
    rotatedPages: pages.filter((p) => p.rotate).length,
    replaced: counts,
    hiddenValues: leaks.size,
    wordsReplaced: rules.wordLeaks.size,
  };

  // Lines a person must read. The leak check only knows what we replaced; a name nobody typed in
  // is not "replaced", so it is not caught. These lines often carry names: the account holder, and
  // in an extrato the people paid or paying by PIX/TED.
  const review = [];
  texts.forEach((t, pageIndex) => t.split("\n").forEach((line) => {
    if (/\b(titular|nome|cliente|portador|pagador|favorecid[oa]|benefici[aá]ri[oa]|destinat[aá]ri[oa]|remetente|sr\.?|sra\.?)\b/i.test(line)
        || /\b(pix|ted|doc|transf\w*)\b/i.test(line)) {
      review.push({ page: pageIndex + 1, line });
    }
  }));

  const chain = {
    original: checkBalanceChain(originalText.flat()),
    clean: checkBalanceChain(texts.flatMap((t) => t.split("\n"))),
  };
  const amounts = plan ? { ...plan.adjusted } : null;

  return { cleanBytes, factor, amountMode, stats, chain, amounts, leaksFound: found, review, cleanText: texts };
}
