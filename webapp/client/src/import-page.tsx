// The file of a bank: pick it, look at the rows, and add them. The file is read in this browser and goes nowhere else.
import { useMemo, useRef, useState } from 'react';
import { assign, BankFileError, column, daysOf, formOf, kindOf, leadingDate, MAX_BYTES, readTable, ready, ways, type Decimal, type Problem, type Role, type Shape, type Table, type Way } from './bank-file';
import { centsOf, entries, goesIn, planRows, type Choice, type Entry, type PlanRow } from './bank-plan';
import { billOf, importRows, type Imported, type Ready } from './bank-write';
import { cardWallet } from './accounts';
import { CategorySelect, look } from './parts';
import { LOCALE, tr, trx } from './i18n';
import { dateLabel } from './model';
import type { Statement } from './statement';
import { useStore } from './store';
import { Box, Button, cash, Check, decimalsOf, Empty, Field, Icon, Modal, Money, Panel, Rows, Seg, Select } from './ui';
import { derived } from './write';

/** One time is enough: more than this is slow to look at, and to send. */
const MOST = 1000;
interface Opened { name: string; mark: string; table?: Table; pdf?: Statement }
const WRONG: Record<Exclude<Problem, 'password'>, string> = {
  read: tr('That file could not be read.'), empty: tr('That file is empty.'), big: tr('That file is too big. The limit is {0} MB.', MAX_BYTES / 1024 / 1024), rows: tr('That file has too many rows. Try splitting it.'), quote: tr('A text in that file has a quote that is never closed.'),
  format: tr('Nituva can’t read this kind of file. Download the statement as PDF, CSV or Excel.'), locked: tr('That spreadsheet has a password. Save a copy without it, then try again.'), table: tr('No date and amount columns could be found in that file.'), pdf: tr('We could not find transactions in this PDF. A scanned page is a picture, and Nituva can’t read it.'), 'wrong-password': tr('That password does not open this PDF.'),
};
const CHECK = { balance: tr('closing balance'), out: tr('total out'), in: tr('total in'), total: tr('bill total') };
const BAD = { date: (v: string) => (v ? tr('Could not read the date “{0}”', v) : tr('Could not read this line')), amount: (v: string) => tr('Could not read the amount “{0}”', v), zero: () => tr('Amount is zero'), short: () => tr('This row does not have the same columns as the others') };

export function ImportPage() {
  const [file, setFile] = useState<Opened | null>(null), [n, setN] = useState(0);
  return file ? <Review key={n} file={file} close={() => setFile(null)} /> : <Start open={(f) => { setFile(f); setN(n + 1); }} />;
}

function Start({ open }: { open: (f: Opened) => void }) {
  const s = useStore(), pick = useRef<HTMLInputElement>(null), [busy, setBusy] = useState(false), [wrong, setWrong] = useState(''), [over, setOver] = useState(false), [locked, setLocked] = useState<{ name: string; data: Uint8Array; wrong: boolean } | null>(null), [asking, setAsking] = useState<Imported | null>(null);
  const read = async (name: string, data: Uint8Array, password?: string) => {
    setBusy(true); setWrong('');
    try {
      const mark = derived([...new Uint8Array(await crypto.subtle.digest('SHA-256', data as BufferSource))].join());
      if (kindOf(data) !== 'pdf') return open({ name, mark, table: await readTable(data) });
      const [{ pagesOf }, { readStatement }] = await Promise.all([import('./pdf'), import('./statement')]), pdf = readStatement(await pagesOf(data, password), s.today);
      if (!pdf.entries.some((e) => !e.bad)) throw new BankFileError('pdf');
      open({ name, mark, pdf });
    } catch (e) {
      const why = e instanceof BankFileError ? e.why : 'read';
      if (why === 'password' || why === 'wrong-password') setLocked({ name, data, wrong: why === 'wrong-password' }); else { setLocked(null); setWrong(WRONG[why]); }
    } finally { setBusy(false); }
  };
  const take = async (f?: File) => { if (!f || busy) return; if (f.size > MAX_BYTES) return setWrong(WRONG.big); await read(f.name, new Uint8Array(await f.arrayBuffer())); };
  return <div className="col g20" style={{ maxWidth: 720 }}>
    <section className={`card pad col g16 drop ${over ? 'on' : ''}`} onDragOver={(e) => { e.preventDefault(); setOver(true); }} onDragLeave={() => setOver(false)} onDrop={(e) => { e.preventDefault(); setOver(false); void take(e.dataTransfer.files[0]); }}>
      <input ref={pick} type="file" accept=".pdf,.csv,.txt,.tsv,.xlsx,.xls,application/pdf,text/csv" hidden onChange={(e) => { void take(e.target.files?.[0]); e.target.value = ''; }} />
      <span className="acc"><Icon n="file-up" s={32} /></span>
      <div><h2 className="t-md">{tr('Choose a file of your bank')}</h2><p className="mut">{tr('A statement or a card bill, as PDF, CSV or Excel. You see every row before anything is added.')}</p></div>
      <Button icon="upload" onClick={() => pick.current?.click()} disabled={busy}>{busy ? tr('Reading the file…') : tr('Choose a file')}</Button>
      {wrong && <p className="rd" role="alert">{wrong}</p>}
      <p className="xs mut">{tr('The file is read on this computer. Nituva does not send it or keep it.')}</p>
    </section>
    {s.imports.length > 0 && <Panel title={tr('Added before')}>{s.imports.map((x) => <div className="li" key={x.at}><span className="mut"><Icon n="file-text" /></span><span className="tx"><b style={{ overflowWrap: 'anywhere' }}>{x.name}</b><span className="xs mut">{x.count === 1 ? tr('1 transaction') : tr('{0} transactions', x.count)} · {new Date(x.at).toLocaleDateString(LOCALE, { day: 'numeric', month: 'short', year: 'numeric' })}</span></span><Button look="sm q" onClick={() => setAsking(x)}>{tr('Take out')}</Button></div>)}<p className="xs mut" style={{ padding: '4px 20px 16px' }}>{tr('This list is kept in this browser only.')}</p></Panel>}
    {locked && <Password wrong={locked.wrong} busy={busy} close={() => setLocked(null)} open={(p) => void read(locked.name, locked.data, p).then(() => undefined)} />}
    {asking && <Modal width={440} title={tr('Take this file out?')} sub={asking.name} onClose={() => setAsking(null)} onSubmit={() => { s.undoImport(asking); setAsking(null); }} foot={<><Button look="sm q" onClick={() => setAsking(null)}>{tr('Cancel')}</Button><Button look="sm r" submit>{tr('Take out')}</Button></>}><p>{tr('The transactions this file added go away, here and on your phones. Anything you changed afterwards stays. Bills it marked paid stay paid.')}</p></Modal>}
  </div>;
}
function Password({ wrong, busy, open, close }: { wrong: boolean; busy: boolean; open: (p: string) => void; close: () => void }) {
  const [p, setP] = useState('');
  return <Modal width={440} title={tr('This PDF has a password')} sub={tr('Banks often use part of your CPF. It is only used to open the file.')} onClose={close} onSubmit={() => p && open(p)} foot={<><Button look="sm q" onClick={close}>{tr('Cancel')}</Button><Button look="sm" submit disabled={busy}>{tr('Open#do')}</Button></>}>
    <Field label={tr('Password')} error={wrong ? WRONG['wrong-password'] : ''}>{(a) => <input {...a} type="password" autoComplete="off" value={p} onChange={(e) => setP(e.target.value)} />}</Field></Modal>;
}

const SHOWN: [string, PlanRow['state'][]][] = [['ask', ['ask']], ['in', []], ['payment', ['payment']], ['out', ['same', 'new', 'twice', 'like']], ['bad', ['bad']]];
function Review({ file, close }: { file: Opened; close: () => void }) {
  const s = useStore(), { pdf } = file, cards = s.data.cards.filter((c) => !c.gone), wallets = s.data.wallets, bill = !!pdf?.info.bill;
  const [to, setTo] = useState(() => { const last = s.lastWallet(), card = bill && (cards.find((c) => pdf!.cards.includes(c.last4)) ?? (cards.length === 1 ? cards[0] : undefined)); return card ? `c:${card.id}` : `w:${wallets.find((w) => w.id === last)?.id ?? wallets[0].id}`; });
  const [shape, setShape] = useState(file.table?.shape), [told, setTold] = useState({ way: false, form: false }), [fix, setFix] = useState(false), [choices, setChoices] = useState<Record<number, Choice>>({}), [editing, setEditing] = useState<PlanRow | null>(null);
  const card = to.startsWith('c:') ? cards.find((c) => c.id === to.slice(2)) : undefined, wallet = wallets.find((w) => w.id === (card ? 'main' : to.slice(2))) ?? wallets[0], cur = wallet.currency, sure = file.table?.sure;
  const needWay = !!sure && sure.way < 0.6 && !told.way, good = !shape || ready(shape), needForm = useMemo(() => !!shape && good && !told.form && formOf(daysOf(file.table!, shape))[1] < 0.6, [file, shape, good, told.form]);
  const list = useMemo((): Entry[] => {
    const all = pdf ? pdf.entries : good ? entries({ ...file.table!, shape: shape! }) : [], scale = 10 ** (decimalsOf(cur) - 2);
    return scale === 1 ? all : all.map((e) => (e.cents ? { ...e, cents: Math.round(e.cents * scale) } : e));
  }, [pdf, file, shape, good, cur]);
  const due = card && pdf?.info.bill ? pdf.info.due ?? pdf.info.end : undefined, closing = card && due ? billOf(card, due) : undefined;
  const rows = useMemo(() => {
    const txs = s.data.txs.filter((t) => !t.statement), named = (k: string) => s.categories.find((c) => c.key === k)?.name;
    return planRows(list, { here: txs.filter((t) => (card ? t.card === card.id : !t.card && t.wallet === wallet.id)), past: txs, named, cats: s.categories.filter((c) => !c.hidden).map((c) => c.name), bill: !!card || bill, due, unsure: needWay || needForm, payment: tr('Card bill payment'), untitled: tr('Untitled transaction') });
  }, [list, s.data, s.categories, card, bill, due, wallet.id, needWay, needForm]);
  const choice = (r: PlanRow) => choices[r.line] ?? {}, put = (r: PlanRow, c: Choice) => setChoices({ ...choices, [r.line]: { ...choices[r.line], ...c } });
  const inside = rows.filter((r) => goesIn(r, choice(r))), paid = rows.filter((r) => r.state === 'payment' && choice(r).pays), total = inside.reduce((n, r) => n + centsOf(r, choice(r)), 0), before = s.imports.find((x) => x.mark === file.mark), many = inside.length > MOST;
  const add = () => {
    const out = inside.map((r): Ready => { const c = choice(r); return { title: c.title?.trim() || r.title, cat: c.cat ?? r.cat, cents: centsOf(r, c), date: r.date!, part: r.part }; });
    s.importFile(file.name, file.mark, out.length, (g) => importRows(g, out, { wallet: wallet.id, card: card?.id, bill: closing }, paid.map((r) => ({ card: choice(r).pays!, date: r.date!, cents: r.cents! }))));
    close();
  };
  const TITLES: Record<string, [string, string]> = {
    ask: [tr('Needs a decision'), tr('Say how this file is read, above, or open a row.')], in: [tr('Will be added'), ''],
    payment: [tr('Card bill payments'), card ? tr('Left out: this is you paying the bill, not a purchase.') : tr('Left out: the purchases on your card already count this money. Open one to mark that bill paid.')],
    out: [tr('Left out'), tr('Nituva already has these, or you took them out. Tick one to add it anyway.')], bad: [tr('Could not be read'), tr('These rows are skipped. The others are fine.')],
  };
  const group = (key: string, states: PlanRow['state'][]) => (key === 'in' ? inside : rows.filter((r) => states.includes(r.state) && !goesIn(r, choice(r))));
  const moves = (v: Way) => { setShape({ ...shape!, way: v }); setTold({ ...told, way: true }); };
  return <div className="col g20 imp" style={{ maxWidth: 860 }}>
    <section className="card pad col g16"><div className="row wrap g8"><span className="acc"><Icon n="file-text" /></span><b className="sp" style={{ overflowWrap: 'anywhere', minWidth: 0 }}>{file.name}</b><Button look="sm q" onClick={close}>{tr('Choose another')}</Button></div>
      <Select label={tr('These rows belong to')} value={to} onChange={(v) => { setTo(v); setChoices({}); }} options={[...wallets.map((w): [string, string] => [`w:${w.id}`, w.name]), ...cards.map((c): [string, string] => [`c:${c.id}`, tr('{0}, credit card', c.last4 ? `${c.name} •••• ${c.last4}` : c.name)])]} />
      {card && wallets.length > 1 && <p className="xs mut">{trx('This card belongs to {0}.', cardWallet(s.data, card))}</p>}
      {bill && !card && <Note>{cards.length ? tr('This is the bill of a card. Choose the card above, or its purchases go in as plain expenses of the account.') : tr('This is the bill of a card, and you have no card in Nituva yet. Add the card first, or its purchases go in as plain expenses.')}</Note>}
      {closing && <p className="mut">{trx('Everything goes on the bill due {0}.', dateLabel(due!))}</p>}
      {before && <Note>{tr('You already added this file on {0}.', new Date(before.at).toLocaleDateString(LOCALE, { day: 'numeric', month: 'long' }))}</Note>}
      {file.table?.damaged && <Note>{tr('This file has some damaged letters. Check the descriptions below.')}</Note>}
      {pdf && (pdf.check ? (pdf.check.rows === pdf.check.printed ? <p className="gr row g8"><Icon n="check" s={18} /><span>{tr('The rows match the {0} of the statement: {1}.', CHECK[pdf.check.what], cash(pdf.check.printed, cur))}</span></p>
        : <Note>{tr('From the rows, the {0} is {1}. The statement says {2}. Check the rows below.', CHECK[pdf.check.what], money(pdf.check.rows, cur), money(pdf.check.printed, cur))}</Note>) : <p className="mut">{tr('This statement has no total to check the rows against.')}</p>)}
    </section>
    {file.table && shape && <Panel title={tr('How this file was read')} end={good && !fix && !needForm ? <button type="button" className="lk" onClick={() => setFix(true)}>{tr('Check the columns')}</button> : undefined}>
      <div className="pad col g16">
        {good && needWay && !needForm && shape.way !== 'columns' && <div className="col g8"><p><b>{tr('Is an amount above zero money coming in, or going out?')}</b></p><p className="xs mut">{tr('In the file of an account it is usually money in. In the file of a card it is usually a purchase.')}</p><div className="row wrap g8"><Button look="sm o" onClick={() => moves('minus')}>{tr('It is money in')}</Button><Button look="sm o" onClick={() => moves('plus')}>{tr('It is money out')}</Button></div></div>}
        {(fix || needForm || !good || (needWay && shape.way === 'columns')) ? <Columns t={file.table} s={shape} set={setShape} tell={(k) => setTold({ ...told, [k]: true })} told={{ form: needForm, way: needWay }} />
          : !needWay && <p className="mut">{says(shape)}</p>}
        {!good && <p className="rd" role="alert">{tr('A date column and an amount column are both required.')}</p>}
      </div></Panel>}
    {SHOWN.map(([key, states]) => { const l = group(key, states); return l.length || (key === 'in' && good) ? <Panel key={key} title={TITLES[key][0]} n={l.length}>
      {TITLES[key][1] && <p className="mut" style={{ padding: '12px 20px 4px' }}>{TITLES[key][1]}</p>}
      {l.length ? <Rows key={`${key}${to}`} list={l} first={key === 'in' ? 100 : 20}>{(r) => <RowLine key={r.line} r={r} c={choice(r)} cur={cur} card={!!card} on={goesIn(r, choice(r))} toggle={(on) => put(r, { on, pays: undefined })} open={() => setEditing(r)} pays={cards.find((c) => c.id === choice(r).pays)?.name} />}</Rows> : <Empty>{tr('Nothing to add yet.')}</Empty>}</Panel> : null; })}
    <div className="impfoot"><span className="sp"><b>{inside.length === 1 ? tr('1 transaction') : tr('{0} transactions', inside.length.toLocaleString(LOCALE))}</b><span className="xs mut" style={{ display: 'block' }}>{many ? tr('At most {0} at once. Try splitting the file.', MOST.toLocaleString(LOCALE)) : trx('Together {0}', <Money c={total} cur={cur} sign />)}</span></span>
      <Button icon="check" disabled={many || !(inside.length || paid.length)} onClick={add}>{tr('Add to Nituva')}</Button></div>
    {editing && <Edit r={editing} c={choice(editing)} cards={card ? [] : cards.map((c) => [c.id, c.name])} cur={cur} close={() => setEditing(null)} save={(c) => { put(editing, c); setEditing(null); }} />}
  </div>;
}
const money = (c: number, cur: string) => `${c < 0 ? '−' : ''}${cash(c, cur)}`;
const Note = ({ children }: { children: string }) => <div className="bn lines a" role="status"><span className="am"><Icon n="info" /></span><span className="sp">{children}</span></div>;
const says = (s: Shape) => (s.way === 'columns' ? tr('Money in and money out are in two columns.') : s.way === 'flag' ? tr('A column says if it is money in or out.') : s.way === 'plus' ? tr('Amounts above zero are money out.') : tr('Amounts below zero are money out.'));

function RowLine({ r, c, cur, card, on, toggle, open, pays }: { r: PlanRow; c: Choice; cur: string; card: boolean; on: boolean; toggle: (on: boolean) => void; open: () => void; pays?: string }) {
  if (r.state === 'bad') return <div className="li"><span className="am"><Icon n="info" /></span><span className="tx"><b style={{ overflowWrap: 'anywhere' }}>{r.text}</b><span className="xs mut">{BAD[r.bad?.[0] ?? 'zero'](r.bad?.[1] ?? '')}</span></span></div>;
  const title = c.title?.trim() || r.title, cat = c.cat ?? r.cat, cents = centsOf(r, c), part = r.part?.join('/');
  const notes = [pays && tr('Marks the {0} bill paid. Not added as an expense.', pays), r.state === 'same' && tr('Already in Nituva'), r.state === 'like' && tr('Looks like “{0}”, {1}', r.other!.title, dateLabel(r.other!.date)), r.state === 'twice' && tr('Twice in this file'), r.both && tr('Money in both columns'), r.rounded && tr('Rounded to cents'), r.off && tr('The balance does not match here'), part && (card && cents < 0 && r.state !== 'same' ? tr('Installment {0}, the others come along', part) : tr('Installment {0}', part))].filter(Boolean);
  return <div className="li"><Check label={on ? tr('Leave {0} out', title) : tr('Add {0}', title)} on={on} onChange={toggle} /><button type="button" className="row sp" style={{ textAlign: 'left', minWidth: 0, gap: 12 }} onClick={open} aria-label={tr('Change {0}', title)}><Box {...look(cat)} off={!on} /><span className="tx"><b>{title}</b><span className="xs mut">{dateLabel(r.date!)} · {cat}</span>{notes.map((n) => <span key={String(n)} className="xs am" style={{ display: 'block' }}>{n}</span>)}</span><span className={on ? '' : 'mut'}><Money c={cents} cur={cur} sign={r.state !== 'ask' || on} /></span></button></div>;
}
function Edit({ r, c, cards, cur, close, save }: { r: PlanRow; c: Choice; cards: [string, string][]; cur: string; close: () => void; save: (c: Choice) => void }) {
  const [title, setTitle] = useState(c.title ?? r.title), [cat, setCat] = useState(c.cat ?? r.cat), [income, setIncome] = useState(c.income ?? (r.state === 'ask' ? undefined : r.cents! > 0)), [pays, setPays] = useState(c.pays ?? ''), payment = r.state === 'payment' && !!cards.length;
  const done = () => save({ ...(title.trim() && title !== r.title ? { title } : { title: undefined }), cat: cat === r.cat ? undefined : cat, income: income === undefined || (r.state !== 'ask' && income === r.cents! > 0) ? undefined : income, pays: pays || undefined, ...(pays ? { on: undefined } : {}) });
  return <Modal width={480} title={tr('Change this row')} sub={`${dateLabel(r.date!)} · ${cash(r.cents!, cur)}`} onClose={close} onSubmit={done} foot={<><Button look="sm q" onClick={close}>{tr('Cancel')}</Button><Button look="sm" submit>{tr('Save')}</Button></>}>
    <Field label={tr('Title')}>{(p) => <input {...p} value={title} maxLength={120} autoComplete="off" onChange={(e) => setTitle(e.target.value)} />}</Field>
    {payment && <Select label={tr('This pays the bill of')} value={pays} onChange={setPays} options={[['', tr('None')], ...cards]} />}
    {!pays && <><Seg label={tr('Type')} value={(income === undefined ? '' : income ? 'in' : 'out') as 'in'} onChange={(v) => setIncome(v === 'in')} options={[['in', tr('Income')], ['out' as 'in', tr('Expense')]]} /><CategorySelect value={cat} onChange={setCat} income={income} /></>}
    <p className="xs mut" style={{ overflowWrap: 'anywhere' }}>{trx('In the file: {0}', r.raw)}</p></Modal>;
}

const ROLE = (): [Role, string, boolean][] => [['date', tr('Date column'), true], ['title', tr('Description column'), false], ['amount', tr('Amount column'), true], ['debit', tr('Money out column'), false], ['credit', tr('Money in column'), false]];
function Columns({ t, s, set, tell, told }: { t: Table; s: Shape; set: (s: Shape) => void; tell: (k: 'way' | 'form') => void; told: { form: boolean; way: boolean } }) {
  const sample = t.rows.slice(s.skip + Number(s.header)).filter((r) => r.cells.length === t.width).slice(0, 3), name = (i: number) => t.names[i]?.trim() || tr('Column {0}', i + 1), like = (i: number) => { const v = sample.map((r) => r.cells[i]).find((c) => c?.trim()); return v ? `${name(i)} (${v.slice(0, 24)})` : name(i); };
  const dated = (i: number) => { const next = assign(s, 'date', i); return { ...next, form: formOf(daysOf(t, next))[0] }; };
  const all = s.roles.map((_, i): [string, string] => [String(i), like(i)]), days = daysOf(t, s).filter((v) => /\d/.test(v)), FORM: [Shape['form'], string][] = [['dmy', tr('Day, month, year')], ['mdy', tr('Month, day, year')], ['ymd', tr('Year, month, day')], ['text', tr('With the name of the month')]];
  const WAY: Record<Way, string> = { minus: tr('Below zero is money out'), plus: tr('Above zero is money out'), columns: tr('A column for each way'), flag: tr('A D or C column says it') }, fits = FORM.filter(([f]) => f === s.form || days.slice(0, 50).some((v) => leadingDate(v, f))), seen = days.map((v) => leadingDate(v, s.form)?.date).find(Boolean);
  return <>{told.form && <div className="col g8"><p><b>{tr('Which comes first in the dates, the day or the month?')}</b></p><div className="row wrap g8">{(['dmy', 'mdy'] as const).map((f) => { const d = days.map((v) => leadingDate(v, f)?.date).find(Boolean); return <Button key={f} look="sm o" onClick={() => { set({ ...s, form: f }); tell('form'); }}>{f === 'dmy' ? tr('The day') : tr('The month')}{d ? ` (${dateLabel(d)})` : ''}</Button>; })}</div></div>}
    <div className="two">{ROLE().map(([role, label]) => <Select key={role} label={label} value={String(column(s, role))} onChange={(v) => set(v === '-1' ? { ...s, roles: s.roles.map((r) => (r === role ? '' : r)) } : role === 'date' ? dated(Number(v)) : assign(s, role, Number(v)))} options={[['-1', tr('Not set')], ...all]} />)}
      <Select label={tr('Date format')} value={s.form} onChange={(v) => { set({ ...s, form: v as Shape['form'] }); tell('form'); }} options={fits} />
      <Select label={tr('Cents come after')} value={s.mark} onChange={(v) => set({ ...s, mark: v as Decimal })} options={[[',', tr('A comma: 1.234,56')], ['.', tr('A dot: 1,234.56')]]} />
      {ways(s).length > 0 && <Select label={tr('Money direction')} value={s.way} onChange={(v) => { set({ ...s, way: v as Way }); tell('way'); }} options={ways(s).map((w) => [w, WAY[w]])} />}</div>
    {told.way && s.way === 'columns' && <div><Button look="sm" onClick={() => tell('way')}>{tr('These two columns are right')}</Button></div>}
    {seen && <p className="xs mut">{trx('The first date reads as {0}.', dateLabel(seen))}</p>}</>;
}
