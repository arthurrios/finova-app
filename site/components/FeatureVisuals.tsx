'use client';
import { SYNC_LIVE } from '@/lib/flags';
import { forwardRef, useId, useRef, useState } from 'react';
import { usePlayOnce } from './usePlayOnce';
import { motion, useReducedMotion } from 'motion/react';
import { Check, Cloud, File, X } from './icons';
import { Mark } from './Logo';

/**
 * Drawn visuals for the feature pages. All numbers are the Demo build's fake data (the same
 * account as the screenshots), never a real account and never anything from a bank PDF.
 */
export type VisualName = 'early' | 'forecast' | 'pdf-rows' | 'catuse' | 'scope' | 'alloc' | 'income' | 'fx' | 'currencies' | 'businessday' | 'pdf-file' | 'pdf-review' | 'pdf-extrato' | 'icons' | 'cloud-choice' | 'sync' | 'sync-clouds' | 'sync-lock' | 'group-members' | 'group-budget' | 'group-activity';
type L = 'pt' | 'en';

const fmt = (l: L, v: number, cur?: string) => {
  const c = cur ?? (l === 'pt' ? 'BRL' : 'USD');
  const s = new Intl.NumberFormat(l === 'pt' ? 'pt-BR' : 'en-US', { style: 'currency', currency: c }).format(v);
  return s.replace(/\u00a0/g, ' ');
};

const Panel = forwardRef<HTMLDivElement, { children: React.ReactNode; className?: string }>(function Panel({ children, className = '' }, ref) {
  return <div ref={ref} className={`fv-panel ${className}`}>{children}</div>;
});

/* Cards: pay the last three installments of the phone early. */
function Early({ l }: { l: L }) {
  const D = l === 'pt'
    ? { title: 'Antecipar parcelas', item: 'Celular novo', rows: [['10/12', 'Vence 13/06/2027', 'R$ 799,91', true], ['11/12', 'Vence 13/07/2027', 'R$ 799,91', true], ['12/12', 'Vence 13/08/2027', 'R$ 799,91', true], ['9/12', 'Vence 13/05/2027', 'R$ 799,91', false]] as const, total: 'Valor antecipado', sum: 'R$ 2.399,73', btn: 'Confirmar antecipação' }
    : { title: 'Pay installments early', item: 'New phone', rows: [['10/12', 'Due 06/13/2027', '$99.91', true], ['11/12', 'Due 07/13/2027', '$99.91', true], ['12/12', 'Due 08/13/2027', '$99.91', true], ['9/12', 'Due 05/13/2027', '$99.91', false]] as const, total: 'Amount paid early', sum: '$299.73', btn: 'Confirm early payment' };
  return (
    <Panel className="fv-early">
      <div className="fv-row fv-between"><span className="fv-label">{D.title}</span><span className="fv-chip">{D.item}</span></div>
      <ul className="fv-rows">
        {D.rows.map(([n, due, a, on]) => (
          <li key={n} className={on ? '' : 'off'}>
            <span className={on ? 'fv-check' : 'fv-check none'}>{on && <Check size={12} />}</span>
            <span className="fv-n">{n} <small>{due}</small></span><b>{a}</b>
          </li>
        ))}
      </ul>
      <div className="fv-row fv-between fv-total"><span>{D.total}</span><b>{D.sum}</b></div>
      <span className="fv-btn fv-wide">{D.btn}</span>
    </Panel>
  );
}

/* Next month: the balance on the 31st of the next months. */
function Forecast({ l }: { l: L }) {
  const reduce = useReducedMotion();
  const rows = l === 'pt'
    ? [['Dez', 71718.3, false], ['Jan', 64902.14, true], ['Fev', 68183.96, true], ['Mar', 69470.55, true]] as const
    : [['Dec', 14575.69, false], ['Jan', 12840.22, true], ['Feb', 9000.59, true], ['Mar', 10212.8, true]] as const;
  const max = Math.max(...rows.map((r) => r[1]));
  return (
    <Panel className="fv-forecast">
      <p className="fv-label">{l === 'pt' ? 'Saldo no dia 31' : 'Balance on the 31st'}</p>
      <div className="fv-bars">
        {rows.map(([m, v, proj], i) => (
          <div key={m} className="fv-bar-col">
            <b>{fmt(l, v).replace(/[,.]\d\d$/, '')}</b>
            <motion.i className={proj ? 'proj' : ''} initial={reduce ? false : { scaleY: 0 }} whileInView={{ scaleY: 1 }} viewport={{ once: true }} transition={{ delay: 0.1 + i * 0.12, duration: 0.6, ease: [0.22, 1, 0.36, 1] }} style={{ height: `${(v / max) * 100}%` }} />
            <span>{m}</span>
          </div>
        ))}
      </div>
      <p className="fv-note">{l === 'pt' ? 'Listrado: meses que ainda vão chegar, com as contas e faturas já lançadas' : 'Striped: months still to come, with the bills and statements already added'}</p>
    </Panel>
  );
}

/* PDF import: fix rows before importing; one purchase in 4/12 creates all 12 installments. */
function PdfRows({ l }: { l: L }) {
  const D = l === 'pt'
    ? { head: 'Ajustar linhas', a: ['ACAD MENSAL 0412', 'Academia'], b: 'Pagamento recebido', bTag: 'fora', c: 'Celular novo 4/12', cTag: '12 parcelas criadas', d: 'Doação – ONG do bairro', amtA: 'R$ 129,90', amtB: 'R$ 1.650,00', amtC: 'R$ 799,91', amtD: 'R$ 50,00', hint: 'Toque para deixar de fora. Segure para renomear.' }
    : { head: 'Adjust rows', a: ['GYM MONTHLY 0412', 'Gym membership'], b: 'Payment received', bTag: 'left out', c: 'New phone 4/12', cTag: '12 installments created', d: 'Donation – local shelter', amtA: '$24.99', amtB: '$1,050.00', amtC: '$99.91', amtD: '$15.00', hint: 'Tap to leave a row out. Hold to rename it.' };
  return (
    <Panel className="fv-pdfrows">
      <p className="fv-label">{D.head}</p>
      <ul className="fv-rows">
        <li><span className="fv-check"><Check size={12} /></span><span className="fv-n"><s>{D.a[0]}</s> <em className="fv-renamed">{D.a[1]}</em></span><b>{D.amtA}</b></li>
        <li className="off"><span className="fv-check none" /><span className="fv-n">{D.b} <span className="fv-tag">{D.bTag}</span></span><b>{D.amtB}</b></li>
        <li><span className="fv-check"><Check size={12} /></span><span className="fv-n">{D.c}</span><b>{D.amtC}</b></li>
        <li><span className="fv-check"><Check size={12} /></span><span className="fv-n">{D.d}</span><b>{D.amtD}</b></li>
      </ul>
      <div className="fv-inst" aria-hidden="true">
        {Array.from({ length: 12 }, (_, i) => <i key={i} className={i < 3 ? 'past' : i === 3 ? 'now' : ''} />)}
      </div>
      <p className="fv-note">{D.cTag}: {l === 'pt' ? '1 a 3 nas faturas que já passaram, 5 a 12 nas próximas' : '1 to 3 on past statements, 5 to 12 on the next ones'}</p>
      <p className="fv-note fv-hint">{D.hint}</p>
    </Panel>
  );
}

/* Categories: your own categories inside the budget. */
function CatUse({ l }: { l: L }) {
  const rows = l === 'pt'
    ? [['Pet', '#1E7A6E', 412, 500], ['Café', '#C2622D', 96.5, 120], ['Plantas', '#5A8A2E', 58, 80]] as const
    : [['Pets', '#1E7A6E', 82, 100], ['Coffee', '#C2622D', 31.5, 40], ['Plants', '#5A8A2E', 18, 25]] as const;
  return (
    <Panel className="fv-catuse">
      <p className="fv-label">{l === 'pt' ? 'Alocações de dezembro' : 'December allocations'}</p>
      {rows.map(([n, c, used, of]) => (
        <div key={n} className="fv-cur-row">
          <div className="fv-row fv-between"><b><span className="fv-dot" style={{ background: c }} />{n}</b><span className="fv-muted">{fmt(l, used)} / {fmt(l, of)}</span></div>
          <div className="fv-bar"><i style={{ width: `${(used / of) * 100}%`, background: c }} /></div>
        </div>
      ))}
      <p className="fv-note">{l === 'pt' ? 'Suas categorias entram no orçamento como as padrão' : 'Your categories go into the budget like the default ones'}</p>
    </Panel>
  );
}

/* Repeating bills: change one month, or this one and the rest. */
function Scope({ l }: { l: L }) {
  const t = l === 'pt'
    ? { title: 'Editar transação recorrente', body: 'Internet + celular passa de R$ 189,90 para R$ 199,90.', a: 'Editar apenas esta', b: 'Esta e as próximas' }
    : { title: 'Edit repeating transaction', body: 'Phone + internet goes from $85.00 to $90.00.', a: 'Edit only this one', b: 'This one and the next ones' };
  return (
    <Panel className="fv-scope">
      <p className="fv-label">{t.title}</p>
      <p className="fv-sub">{t.body}</p>
      <span className="fv-opt">{t.a}</span>
      <span className="fv-opt on">{t.b}</span>
    </Panel>
  );
}

/* Budgets: move money to one allocation and watch "unallocated" change. */
function Alloc({ l }: { l: L }) {
  const D = l === 'pt'
    ? { total: 18000, rows: [['Essenciais', 8200, '#7B6CF6'], ['Sem etiqueta', 2868, '#A1A2A1']] as [string, number, string][], move: 'Lazer', start: 1500, free: 'Não alocado', label: 'Orçamento de dezembro', hint: 'Arraste para dar mais ao lazer' }
    : { total: 8100, rows: [['Essentials', 5300, '#7B6CF6'], ['Untagged', 1422, '#A1A2A1']] as [string, number, string][], move: 'Lifestyle', start: 1000, free: 'Unallocated', label: 'December budget', hint: 'Drag to give more to lifestyle' };
  const fixed = D.rows.reduce((a, r) => a + r[1], 0);
  const max = D.total - fixed;
  const [v, setV] = useState(D.start);
  const free = D.total - fixed - v;
  const id = useId();
  const seg = (x: number) => `${(x / D.total) * 100}%`;
  // Plays once on screen: the month fills from the left, then the legend lines come in.
  const ref = useRef<HTMLDivElement>(null);
  const play = usePlayOnce(ref);
  return (
    <Panel ref={ref} className={`fv-alloc is-${play}`}>
      <div className="fv-row fv-between"><span className="fv-label">{D.label}</span><b>{fmt(l, D.total)}</b></div>
      <div className="fv-stack" aria-hidden="true">
        {D.rows.map(([n, x, c]) => <i key={n} style={{ width: seg(x), background: c }} />)}
        <i className="fv-move" style={{ width: seg(v) }} />
        <i className="fv-free" style={{ width: seg(free) }} />
      </div>
      <ul className="fv-legend">
        {D.rows.map(([n, x, c], i) => <li key={n} style={{ '--i': i } as React.CSSProperties}><span style={{ background: c }} />{n}<b>{fmt(l, x)}</b></li>)}
        <li className="on" style={{ '--i': 2 } as React.CSSProperties}><span className="fv-dot-move" />{D.move}<b>{fmt(l, v)}</b></li>
        <li className={free < D.total * 0.05 ? 'warn' : ''} style={{ '--i': 3 } as React.CSSProperties}><span className="fv-dot-free" />{D.free}<b>{fmt(l, free)}</b></li>
      </ul>
      <label className="fv-range" htmlFor={id}>
        <span>{D.hint}</span>
        <input id={id} type="range" min={0} max={max} step={l === 'pt' ? 50 : 10} value={v} onChange={(e) => setV(Number(e.target.value))} />
      </label>
    </Panel>
  );
}

/* Budgets: the budget follows the month's income; a month can keep a fixed budget. */
function Income({ l }: { l: L }) {
  const rows = l === 'pt'
    ? [['Dezembro', 18000, 18000, false], ['Janeiro', 16500, 16500, false], ['Fevereiro', 17200, 15000, true]] as const
    : [['December', 8100, 8100, false], ['January', 7900, 7900, false], ['February', 8250, 8400, true]] as const;
  // Plays once on screen: the switch turns on, then each month takes its income as its budget.
  const ref = useRef<HTMLDivElement>(null);
  const play = usePlayOnce(ref);
  return (
    <Panel ref={ref} className={`fv-income is-${play}`}>
      <div className="fv-row fv-between">
        <span className="fv-label">{l === 'pt' ? 'Orçamento segue a renda' : 'Budget follows income'}</span>
        <span className="fv-switch on" aria-hidden="true"><i /></span>
      </div>
      <p className="fv-sub">{l === 'pt' ? '100% da renda de cada mês' : '100% of each month’s income'}</p>
      <ul className="fv-months">
        {rows.map(([m, inc, bud, fixed], i) => (
          <li key={m} style={{ '--i': i } as React.CSSProperties}>
            <span className="fv-m">{m}</span>
            <span className="fv-inc">{l === 'pt' ? 'Renda' : 'Income'} {fmt(l, inc)}</span>
            <span className="fv-arrow" aria-hidden="true">→</span>
            <b>{fmt(l, bud)}</b>
            {fixed && <span className="fv-tag">{l === 'pt' ? 'fixo' : 'fixed'}</span>}
          </li>
        ))}
      </ul>
    </Panel>
  );
}

/* Wallets: a transfer with your own rate and fee. */
function Fx({ l }: { l: L }) {
  const D = l === 'pt'
    ? { from: 'Principal', to: 'Wise', out: fmt(l, 5000), fee: fmt(l, 12.9), got: 'US$ 854,39', mine: 'US$ 1 = R$ 5,8370', market: 'US$ 1 = R$ 5,7651' }
    : { from: 'Main', to: 'Wise', out: '$1,000.00', fee: '$4.50', got: '€909.13', mine: '€1 = $1.0950', market: '€1 = $1.0810' };
  const t = l === 'pt'
    ? { title: 'Transferência', send: 'Sai', rec: 'Chega', fee: 'Taxa', mine: 'Sua cotação', market: 'Mercado hoje' }
    : { title: 'Transfer', send: 'Sent', rec: 'Received', fee: 'Fee', mine: 'Your rate', market: 'Market today' };
  return (
    <Panel className="fv-fx">
      <p className="fv-label">{t.title}</p>
      <div className="fv-fx-legs">
        <div><span>{t.send} · {D.from}</span><b>{D.out}</b></div>
        <span className="fv-fx-arrow" aria-hidden="true">→</span>
        <div><span>{t.rec} · {D.to}</span><b className="fv-accent">{D.got}</b></div>
      </div>
      <dl className="fv-dl">
        <div><dt>{t.mine}</dt><dd>{D.mine}</dd></div>
        <div><dt>{t.fee}</dt><dd>{D.fee}</dd></div>
        <div className="muted"><dt>{t.market}</dt><dd>{D.market}</dd></div>
      </dl>
    </Panel>
  );
}

/* Wallets: one budget per currency, never mixed. */
function Currencies({ l }: { l: L }) {
  const rows = l === 'pt'
    ? [['R$', 'R$ 13.965,23', 'R$ 18.000,00', 78, '#DA4BDD'], ['US$', 'US$ 622,56', 'US$ 1.300,00', 48, '#1E9AA8']] as const
    : [['$', '$6,427.64', '$8,100.00', 79, '#DA4BDD'], ['€', '€622.56', '€1,300.00', 48, '#1E9AA8']] as const;
  return (
    <Panel className="fv-cur">
      <p className="fv-label">{l === 'pt' ? 'Dezembro por moeda' : 'December by currency'}</p>
      {rows.map(([c, used, of, p, col]) => (
        <div key={c} className="fv-cur-row">
          <div className="fv-row fv-between"><b><span className="fv-dot" style={{ background: col }} />{c}</b><span className="fv-muted">{p}%</span></div>
          <p className="fv-cur-amt"><b>{used}</b> {l === 'pt' ? 'de' : 'of'} {of}</p>
          <div className="fv-bar"><i style={{ width: `${p}%`, background: col }} /></div>
        </div>
      ))}
      <p className="fv-note">{l === 'pt' ? 'Cada moeda tem seu próprio orçamento. Nada é convertido.' : 'Each currency has its own budget. Nothing is converted.'}</p>
    </Panel>
  );
}

/* Repeating bills: the 15th falls on a Saturday, so the bill moves to Monday the 17th. */
function BusinessDay({ l }: { l: L }) {
  // May 2027 starts on a Saturday.
  const days = Array.from({ length: 31 }, (_, i) => i + 1);
  const lead = 6; // Sunday-first grid: Sat is column 7
  const wk = l === 'pt' ? ['D', 'S', 'T', 'Q', 'Q', 'S', 'S'] : ['S', 'M', 'T', 'W', 'T', 'F', 'S'];
  return (
    <Panel className="fv-cal">
      <div className="fv-row fv-between">
        <span className="fv-label">{l === 'pt' ? 'Maio 2027' : 'May 2027'}</span>
        <span className="fv-chip">{l === 'pt' ? 'Próximo dia útil' : 'Next business day'}</span>
      </div>
      <div className="fv-grid" aria-hidden="true">
        {wk.map((w, i) => <span key={i} className="fv-wk">{w}</span>)}
        {Array.from({ length: lead }, (_, i) => <span key={`e${i}`} />)}
        {days.map((d) => {
          const dow = (lead + d - 1) % 7;
          const cls = d === 15 ? 'from' : d === 17 ? 'to' : dow === 0 || dow === 6 ? 'we' : '';
          return <span key={d} className={`fv-day ${cls}`}>{d}</span>;
        })}
      </div>
      <p className="fv-note">{l === 'pt' ? 'Internet + celular vence dia 15, um sábado. O Nituva lança na segunda, dia 17.' : 'Phone + internet is due on the 15th, a Saturday. Nituva puts it on Monday the 17th.'}</p>
    </Panel>
  );
}

/* PDF import, step 1: pick a card bill or an account statement; a protected file asks for its password. */
function PdfFile({ l }: { l: L }) {
  const files = l === 'pt'
    ? [['fatura-cartao-dezembro.pdf', 'Fatura do cartão · 214 KB'], ['extrato-conta-dezembro.pdf', 'Extrato da conta · 186 KB']]
    : [['card-statement-december.pdf', 'Card statement · 214 KB'], ['account-statement-december.pdf', 'Bank account statement · 186 KB']];
  return (
    <div className="fv-pdffile">
      {files.map(([name, meta]) => (
        <Panel key={name} className="fv-file">
          <span className="fv-file-icon"><File size={28} /></span>
          <div><b>{name}</b><span className="fv-muted">{meta}</span></div>
        </Panel>
      ))}
      <Panel className="fv-pass">
        <p className="fv-label">{l === 'pt' ? 'Senha necessária' : 'Password needed'}</p>
        <div className="fv-input" aria-hidden="true">••••••</div>
        <span className="fv-btn">{l === 'pt' ? 'Abrir' : 'Open'}</span>
      </Panel>
      <p className="fv-note fv-center"><Check size={14} /> {l === 'pt' ? 'Aberto e lido no telefone' : 'Opened and read on the phone'}</p>
    </div>
  );
}

/* PDF import: an account statement brings everything that moved in the account, not only card
   purchases. Fake demo figures; the closing balance also counts the rows hidden behind "+ 9". */
function PdfExtrato({ l }: { l: L }) {
  const reduce = useReducedMotion();
  const D = l === 'pt'
    ? { head: 'Revisar extrato', bank: 'Banco Horizonte · conta', rows: [['Salário', 'Renda', '+ R$ 6.800,00', true], ['Pix recebido – Ana', 'Transferência', '+ R$ 120,00', true], ['Para a poupança', 'Transferência', '− R$ 1.000,00', false], ['Conta de luz', 'Moradia', '− R$ 189,40', false], ['Pagamento da fatura', 'Cartão de crédito', '− R$ 1.799,49', false]] as [string, string, string, boolean][], more: '+ 9 linhas', ok: 'Bate com o saldo final', total: 'R$ 2.781,11' }
    : { head: 'Review statement', bank: 'Northwind · checking', rows: [['Salary', 'Income', '+ $4,200.00', true], ['Transfer from Sam', 'Transfer', '+ $60.00', true], ['To savings', 'Transfer', '− $500.00', false], ['Electric bill', 'Housing', '− $92.30', false], ['Card payment', 'Credit card', '− $1,184.41', false]] as [string, string, string, boolean][], more: '+ 9 rows', ok: 'Matches the closing balance', total: '$1,873.29' };
  return (
    <Panel className="fv-review fv-extrato">
      <div className="fv-row fv-between"><span className="fv-label">{D.head}</span><span className="fv-chip">{D.bank}</span></div>
      <ul className="fv-rows">
        {D.rows.map(([n, tag, a, isIn], i) => (
          <motion.li key={n} initial={reduce ? false : { opacity: 0, x: -8 }} whileInView={{ opacity: 1, x: 0 }} viewport={{ once: true }} transition={{ delay: 0.1 + i * 0.12, duration: 0.4 }}>
            <span className="fv-check"><Check size={12} /></span><span className="fv-n">{n} <span className="fv-tag">{tag}</span></span><b className={isIn ? 'in' : ''}>{a}</b>
          </motion.li>
        ))}
        <li className="fv-more">{D.more}</li>
      </ul>
      <motion.div className="fv-ok" initial={reduce ? false : { opacity: 0, y: 6 }} whileInView={{ opacity: 1, y: 0 }} viewport={{ once: true }} transition={{ delay: 0.8, duration: 0.4 }}>
        <span><Check size={16} /> {D.ok}</span><b>{D.total}</b>
      </motion.div>
    </Panel>
  );
}

/* PDF import, step 2: the review, with the bank found and the total checked. */
function PdfReview({ l }: { l: L }) {
  const reduce = useReducedMotion();
  const D = l === 'pt'
    ? { bank: 'Banco Horizonte Black', rows: [['Celular novo', '4/12', 'R$ 799,91'], ['Passagens – Florianópolis', '3/6', 'R$ 230,00'], ['Fone de ouvido', '2/5', 'R$ 89,98'], ['Academia', '', 'R$ 129,90']], more: '+ 3 linhas', ok: 'Bate com o total da fatura', total: 'R$ 1.799,49', head: 'Revisar fatura', change: 'Trocar' }
    : { bank: 'Northwind Gold', rows: [['New phone', '4/12', '$99.91'], ['Flights – NYC ⇄ Miami', '3/3', '$228.00'], ['Headphones', '2/5', '$69.80'], ['Gym membership', '', '$24.99']], more: '+ 3 rows', ok: 'Matches the statement total', total: '$1,184.41', head: 'Review statement', change: 'Change' };
  return (
    <Panel className="fv-review">
      <div className="fv-row fv-between"><span className="fv-label">{D.head}</span><span className="fv-chip">{D.bank} · {D.change}</span></div>
      <ul className="fv-rows">
        {D.rows.map(([n, f, a], i) => (
          <motion.li key={n} initial={reduce ? false : { opacity: 0, x: -8 }} whileInView={{ opacity: 1, x: 0 }} viewport={{ once: true }} transition={{ delay: 0.1 + i * 0.12, duration: 0.4 }}>
            <span className="fv-check"><Check size={12} /></span><span className="fv-n">{n}{f && <small> {f}</small>}</span><b>{a}</b>
          </motion.li>
        ))}
        <li className="fv-more">{D.more}</li>
      </ul>
      <motion.div className="fv-ok" initial={reduce ? false : { opacity: 0, y: 6 }} whileInView={{ opacity: 1, y: 0 }} viewport={{ once: true }} transition={{ delay: 0.7, duration: 0.4 }}>
        <span><Check size={14} /> {D.ok}</span><b>{D.total}</b>
      </motion.div>
    </Panel>
  );
}

/* Categories: real category icons from the app's set, one picked. */
function Icons({ l }: { l: L }) {
  const names = ['Pet', 'Groceries', 'Meals', 'Gifts', 'Utilities', 'Entertainment', 'Transportation', 'Travel', 'Healthcare', 'Fitness', 'Education', 'Subscriptions', 'HomeMaintenance'];
  return (
    <Panel className="fv-icons">
      <div className="fv-row fv-between"><span className="fv-label">{l === 'pt' ? 'Nova categoria' : 'New category'}</span><span className="fv-btn">{l === 'pt' ? 'Salvar' : 'Save'}</span></div>
      <div className="fv-input fv-name">{l === 'pt' ? 'Pet' : 'Pets'}</div>
      <div className="fv-icon-grid" aria-hidden="true">
        {names.map((n, i) => (
          <span key={n} className={i === 0 ? 'on' : ''}>
            {/* eslint-disable-next-line @next/next/no-img-element */}
            <img src={`/icons/${n}.svg`} alt="" width={22} height={22} />
          </span>
        ))}
      </div>
      <div className="fv-colors" aria-hidden="true">
        {['#1E7A6E', '#C2622D', '#5A8A2E', '#DA4BDD', '#4F6BD8', '#8A8F98'].map((c, i) => <span key={c} className={i === 0 ? 'on' : ''} style={{ background: c }} />)}
      </div>
      <p className="fv-note">{l === 'pt' ? '180 ícones em grupos, e uma cor para cada categoria' : '180 icons in groups, and a color for each category'}</p>
    </Panel>
  );
}

/* Sync: where to keep the copy. Drawn until the Sync settings screen exists. */
function CloudChoice({ l }: { l: L }) {
  const opts = l === 'pt'
    ? [['iCloud', 'iPhone e iPad', false], ['Google Drive', 'iPhone, iPad e Android', true], ['Desligada', 'Tudo fica só no telefone', false]] as const
    : [['iCloud', 'iPhone and iPad', false], ['Google Drive', 'iPhone, iPad and Android', true], ['Off', 'Everything stays on the phone', false]] as const;
  return (
    <Panel className="fv-choice">
      <p className="fv-label">{l === 'pt' ? 'Onde guardar a cópia' : 'Where to keep the copy'}</p>
      <ul>
        {opts.map(([t, s, on]) => (
          <li key={t} className={on ? 'on' : ''}>
            <span className="fv-radio" aria-hidden="true" />
            <span><b>{t}</b><small>{s}</small></span>
          </li>
        ))}
      </ul>
      <p className="fv-note">{l === 'pt' ? (SYNC_LIVE ? 'Desenho. A tela no app pode ser diferente.' : 'Desenho do recurso. Ainda não está no app.') : (SYNC_LIVE ? 'A drawing. The screen in the app may look different.' : 'A sketch of the feature. It is not in the app yet.')}</p>
    </Panel>
  );
}

/* Sync: iPhone and Android, one copy in your own account. */
function Sync({ l }: { l: L }) {
  return (
    <div className="fv-sync">
      <div className="yd-sync" aria-hidden="true">
        <div className="yd-sync-phone"><span>iPhone</span></div>
        <div className="yd-sync-cloud"><Cloud size={30} /><small>{l === 'pt' ? 'Seu Google Drive' : 'Your Google Drive'}</small></div>
        <div className="yd-sync-phone android"><span>Android</span></div>
      </div>
      <div className="fv-sync-no" aria-hidden="true">
        <span className="fv-sync-mark"><Mark size={20} tone="dark" /></span>
        <X size={14} />
        <span>{l === 'pt' ? 'Nenhum servidor do Nituva no meio' : 'No Nituva server in between'}</span>
      </div>
    </div>
  );
}

/* Sync: the Settings → Sync screen, both clouds on. Texts match the app (cloudSync.* strings). */
function SyncClouds({ l }: { l: L }) {
  const pt = l === 'pt';
  const rows = [['iCloud', pt ? 'Sincronizado há 2 min' : 'Synced 2 min ago'], ['Google Drive', pt ? 'Sincronizado há 2 min' : 'Synced 2 min ago']];
  return (
    <Panel className="fv-clouds">
      <p className="fv-label">{pt ? 'Nuvens' : 'Clouds'}</p>
      <ul>
        {rows.map(([t, s]) => (
          <li key={t}>
            <span className="fv-cloud-ic" aria-hidden="true"><Cloud size={18} /></span>
            <span className="fv-cloud-t"><b>{t}</b><small><i className="fv-dot" aria-hidden="true" />{s}</small></span>
            <span className="fv-cloud-btn">{pt ? 'Desconectar' : 'Disconnect'}</span>
          </li>
        ))}
      </ul>
      <p className="fv-note">{pt ? 'Se uma nuvem falhar, o Nituva continua sincronizando com a outra e tenta de novo mais tarde.' : 'If one cloud fails, Nituva keeps syncing with the other one and tries the failed one again later.'}</p>
      <span className="fv-btn fv-btn-wide">{pt ? 'Sincronizar agora' : 'Sync now'}</span>
    </Panel>
  );
}

/* Sync: the Live Activity on the lock screen during a first sync. Texts match NituvaSyncActivity. */
function SyncLock({ l }: { l: L }) {
  const pt = l === 'pt';
  const n = (v: number) => new Intl.NumberFormat(pt ? 'pt-BR' : 'en-US').format(v);
  return (
    <div className="fv-lock">
      <div className="fv-lock-time" aria-hidden="true"><small>{pt ? 'sexta-feira, 11 de dezembro' : 'Friday, December 11'}</small><b>9:41</b></div>
      <div className="fv-lock-card">
        <div className="fv-lock-head"><span className="fv-lock-mark" aria-hidden="true"><Mark size={16} tone="dark" /></span><b>{pt ? 'Primeira sincronização' : 'First sync'}</b><small>{pt ? 'iCloud e Google Drive' : 'iCloud and Google Drive'}</small></div>
        <p>{pt ? `Enviando ${n(1200)} de ${n(2347)}` : `Sending ${n(1200)} of ${n(2347)}`}</p>
        <div className="fv-lock-bar" aria-hidden="true"><span style={{ width: '51%' }} /></div>
      </div>
    </div>
  );
}

/* Family groups (hidden preview): the group's people and what each can do. Made-up names. */
function GroupMembers({ l }: { l: L }) {
  const pt = l === 'pt';
  const rows = pt
    ? [['Ana', 'Dona do grupo', 'iPhone'], ['Bruno', 'Pode lançar e editar', 'Android'], ['Clara', 'Só vê', 'iPad']]
    : [['Ana', 'Group owner', 'iPhone'], ['Ben', 'Can add and edit', 'Android'], ['Clara', 'View only', 'iPad']];
  return (
    <Panel className="fv-group">
      <div className="fv-row fv-between"><span className="fv-label">{pt ? 'Casa' : 'Home'}</span><span className="fv-chip">{pt ? '3 de 6 pessoas' : '3 of 6 people'}</span></div>
      <ul className="fv-people">
        {rows.map(([n, role, dev]) => (
          <li key={n}><span className="fv-avatar" aria-hidden="true">{n[0]}</span><span><b>{n}</b><small>{role}</small></span><em>{dev}</em></li>
        ))}
      </ul>
      <span className="fv-btn fv-wide">{pt ? 'Convidar alguém' : 'Invite someone'}</span>
    </Panel>
  );
}

/* Family groups: one shared budget, with who used what. */
function GroupBudget({ l }: { l: L }) {
  const pt = l === 'pt';
  const rows = pt
    ? [['Mercado', 'Ana e Bruno', 1840, 2200], ['Contas da casa', 'Ana', 960, 1100], ['Lazer', 'Clara', 310, 600]] as const
    : [['Groceries', 'Ana and Ben', 640, 800], ['Home bills', 'Ana', 410, 450], ['Fun', 'Clara', 120, 250]] as const;
  return (
    <Panel className="fv-group">
      <div className="fv-row fv-between"><span className="fv-label">{pt ? 'Orçamento da casa · dezembro' : 'Home budget · December'}</span></div>
      <ul className="fv-gbudget">
        {rows.map(([t, who, used, cap]) => (
          <li key={t}>
            <div className="fv-row fv-between"><span><b>{t}</b><small>{who}</small></span><span className="fv-n">{fmt(l, used)} <small>/ {fmt(l, cap)}</small></span></div>
            <span className="fv-bar"><i style={{ width: `${Math.round((used / cap) * 100)}%` }} /></span>
          </li>
        ))}
      </ul>
      <p className="fv-note">{pt ? 'Desenho do recurso. Ainda não está no app.' : 'A sketch of the feature. It is not in the app yet.'}</p>
    </Panel>
  );
}

/* Family groups: every change by one person reaches the others. */
function GroupActivity({ l }: { l: L }) {
  const pt = l === 'pt';
  const rows = pt
    ? [['Bruno', 'lançou Mercado', fmt(l, -412.37), 'agora'], ['Clara', 'lançou Cinema', fmt(l, -64), '2 h'], ['Ana', 'mudou Contas da casa', fmt(l, 1100), 'ontem']]
    : [['Ben', 'added Groceries', fmt(l, -112.37), 'now'], ['Clara', 'added Movies', fmt(l, -24), '2 h'], ['Ana', 'changed Home bills', fmt(l, 450), 'yesterday']];
  return (
    <Panel className="fv-group">
      <div className="fv-row fv-between"><span className="fv-label">{pt ? 'No grupo' : 'In the group'}</span></div>
      <ul className="fv-people">
        {rows.map(([n, what, v, when]) => (
          <li key={n + what}><span className="fv-avatar" aria-hidden="true">{n[0]}</span><span><b>{n} {what}</b><small>{when}</small></span><em>{v}</em></li>
        ))}
      </ul>
      <p className="fv-note">{pt ? 'Cada pessoa recebe um aviso. Quem fez não recebe.' : 'Everyone else gets a notice. The person who made it does not.'}</p>
    </Panel>
  );
}

export function FeatureVisual({ name, lang }: { name: VisualName; lang: L }) {
  switch (name) {
    case 'early': return <Early l={lang} />;
    case 'forecast': return <Forecast l={lang} />;
    case 'pdf-rows': return <PdfRows l={lang} />;
    case 'catuse': return <CatUse l={lang} />;
    case 'scope': return <Scope l={lang} />;
    case 'alloc': return <Alloc l={lang} />;
    case 'income': return <Income l={lang} />;
    case 'fx': return <Fx l={lang} />;
    case 'currencies': return <Currencies l={lang} />;
    case 'businessday': return <BusinessDay l={lang} />;
    case 'pdf-file': return <PdfFile l={lang} />;
    case 'pdf-review': return <PdfReview l={lang} />;
    case 'pdf-extrato': return <PdfExtrato l={lang} />;
    case 'icons': return <Icons l={lang} />;
    case 'cloud-choice': return <CloudChoice l={lang} />;
    case 'sync': return <Sync l={lang} />;
    case 'sync-clouds': return <SyncClouds l={lang} />;
    case 'sync-lock': return <SyncLock l={lang} />;
    case 'group-members': return <GroupMembers l={lang} />;
    case 'group-budget': return <GroupBudget l={lang} />;
    case 'group-activity': return <GroupActivity l={lang} />;
  }
}
