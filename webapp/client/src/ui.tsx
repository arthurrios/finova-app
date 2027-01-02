// Small building blocks shared by every screen.
import { LOCALE, tr } from './i18n';
import { useEffect, useId, useLayoutEffect, useRef, useState, type CSSProperties, type ReactNode } from 'react';
import { setDecimals } from './model';
import { useLeave } from './motion';
import icons from './icons.json';

const ICONS = icons as Record<string, string>;
/** The drawings come from icons.json, made at build time from our own files: never from a person. */
export function Icon({ n, s = 20, w }: { n: string; s?: number; w?: number }) {
  const body = ICONS[n] ?? ICONS.Tag;
  if (body.startsWith('<svg')) return <span aria-hidden style={{ width: s, height: s, display: 'inline-flex' }} dangerouslySetInnerHTML={{ __html: body.replace('<svg', `<svg width="${s}" height="${s}"`) }} />;
  const ofTheApp = /^[A-Z]/.test(n);
  return <svg aria-hidden width={s} height={s} viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth={w ?? (ofTheApp ? 1.15 : 1.5)} strokeLinecap="round" strokeLinejoin="round" dangerouslySetInnerHTML={{ __html: body }} />;
}
export const Mark = ({ s = 28 }: { s?: number }) => (
  <svg width={s} height={s} viewBox="0 0 144 144" aria-hidden><g strokeWidth="9" strokeLinejoin="round"><polygon points="47,23 103,23 65,88 9,88" fill="#D28AD0" stroke="#D28AD0" /><polygon points="94,55 136,55 96,120 40,120 52,95 67,95" fill="#DA4BDD" stroke="#DA4BDD" /></g></svg>
);

/** Where each currency is at home, so its numbers are written as people there write them. The phones take this from the phone's
    region. A browser only tells its language, so here the main currency decides, for every amount on the page: with reais as the
    main currency, "R$ 39,53" and "US$ 1.000,00", as on a phone set to Brazil. */
const HOME: Record<string, string> = { BRL: 'pt-BR', USD: 'en-US', EUR: 'de-DE', GBP: 'en-GB', AUD: 'en-AU', BGN: 'bg-BG', CAD: 'en-CA', CHF: 'de-CH', CNY: 'zh-CN', CZK: 'cs-CZ', DKK: 'da-DK', HKD: 'en-HK', HUF: 'hu-HU', IDR: 'id-ID', ILS: 'he-IL', INR: 'en-IN', ISK: 'is-IS', JPY: 'ja-JP', KRW: 'ko-KR', MXN: 'es-MX', MYR: 'ms-MY', NOK: 'nb-NO', NZD: 'en-NZ', PHP: 'en-PH', PLN: 'pl-PL', RON: 'ro-RO', SEK: 'sv-SE', SGD: 'en-SG', THB: 'th-TH', TRY: 'tr-TR', ZAR: 'en-ZA' };
/** The euro is at home in many places that write it differently: the browser's own language says which one, when it is one of them. */
const EURO = /-(AT|BE|BG|CY|DE|EE|ES|FI|FR|GR|HR|IE|IT|LT|LU|LV|MT|NL|PT|SI|SK)$/;
export const styleOf = (main: string, langs: readonly string[] = globalThis.navigator?.languages ?? []) => (main === 'EUR' && langs.find((l) => EURO.test(l))) || HOME[main] || 'en-US';

/** The main currency of what is on the screen. Set when the data is chosen, before anything is drawn. */
let base = 'USD', style = 'en-US';
export const showIn = (currency: string) => { const next = styleOf(currency); if (next !== style) { style = next; made.clear(); } base = currency; setDecimals(money(currency).digits); };
/** `gap`: what stands between the sign and the number. `after`: the sign comes last, as in "39,53 €". */
const made = new Map<string, { sign: string; gap: string; after: boolean; digits: number; f: Intl.NumberFormat }>();
function money(cur: string) {
  let m = made.get(cur);
  if (!m) {
    let mark = cur, digits = 2, gap = '\u00a0', after = false;
    try {
      const f = new Intl.NumberFormat(style, { style: 'currency', currency: cur }), parts = f.formatToParts(0), at = parts.findIndex((x) => x.type === 'currency'), number = parts.findIndex((x) => x.type === 'integer');
      // Hebrew and a few others add invisible direction marks, which only matter inside their own text.
      mark = parts[at].value.replace(/[\u200e\u200f]/g, ''); after = at > number; digits = f.resolvedOptions().maximumFractionDigits ?? 2;
      gap = parts.slice(Math.min(at, number), Math.max(at, number)).some((x) => x.type === 'literal' && /\s/.test(x.value)) ? '\u00a0' : '';
    } catch { /* a code nobody knows is shown as it is */ }
    made.set(cur, (m = { sign: mark, gap, after, digits, f: fixed(digits) }));
  }
  return m;
}
const fixed = (digits: number) => new Intl.NumberFormat(style, { minimumFractionDigits: digits, maximumFractionDigits: digits, useGrouping: 'always' });
const place = (number: string, cur: string) => { const m = money(cur); return m.after ? number + m.gap + m.sign : m.sign + m.gap + number; };
export const sign = (cur = base) => money(cur).sign;
export const decimalsOf = (cur: string) => money(cur).digits;
export const plain = (cents: number, cur = base) => money(cur).f.format(Math.abs(cents) / 10 ** money(cur).digits);
export const cash = (cents: number, cur = base) => place(plain(cents, cur), cur);
/** "US$ 1 = R$ 5,7651" */
export const rateText = (from: string, rate: number, to = base) => `${place('1', from)} = ${place(fixed(4).format(rate), to)}`;
/** An amount of another currency in the main one. */
export const convert = (cents: number, from: string, rate: number) => Math.round((cents / 10 ** money(from).digits) * rate * 10 ** money(base).digits);
export const currencyName = (cur: string) => { try { return new Intl.DisplayNames(LOCALE, { type: 'currency' }).of(cur) ?? cur; } catch { return cur; } };
/** ForeignCurrencyService.allCurrencies on the phone, the usual ones first. */
export const CURRENCIES = ['BRL', 'USD', 'EUR', 'GBP', 'AUD', 'BGN', 'CAD', 'CHF', 'CNY', 'CZK', 'DKK', 'HKD', 'HUF', 'IDR', 'ILS', 'INR', 'ISK', 'JPY', 'KRW', 'MXN', 'MYR', 'NOK', 'NZD', 'PHP', 'PLN', 'RON', 'SEK', 'SGD', 'THB', 'TRY', 'ZAR'];
export const currencyIcon = (cur: string) => (cur === 'USD' ? 'Dollar' : cur === 'EUR' ? 'Euro' : 'wallet');
/** An amount with the small currency sign. A balance below zero keeps its minus. */
/** A number whose digits roll to the new value, as the phone app does. Each digit keeps its place from the right. */
export const Roll = ({ text }: { text: string }) => <><span className="sr">{text}</span><span aria-hidden className="roll">{[...text].map((c, i) => <span key={text.length - i} className={c >= '0' && c <= '9' ? 'dg' : undefined} style={c >= '0' && c <= '9' ? { '--d': c } as CSSProperties : undefined}>{c}</span>)}</span></>;
export const Money = ({ c, cur = base, sign: signed, roll, className = '' }: { c: number; cur?: string; sign?: boolean; roll?: boolean; className?: string }) => (
  <span className={`v ${className}`}>{signed && c < 0 ? '−' : ''}{!money(cur).after && <small className={money(cur).gap && 'gap'}>{sign(cur)}{money(cur).gap}</small>}{roll ? <Roll text={plain(c, cur)} /> : plain(c, cur)}{money(cur).after && <small className="gap">{money(cur).gap}{sign(cur)}</small>}</span>
);
export const round = (cents: number) => place(fixed(0).format(Math.round(Math.abs(cents) / 10 ** money(base).digits)), base);
/** Always a point, as on the phones: "R$28,3k" reads as a wrong thousands separator in Brazil. */
export const short = (cents: number) => {
  const n = Math.abs(cents) / 10 ** money(base).digits, [part, letter] = n >= 1e6 ? [n / 1e6, 'M'] : [n / 1000, 'k'];
  return n < 1000 ? round(cents) : `${sign()}${part.toFixed(part >= (letter === 'M' ? 10 : 100) ? 0 : 1)}${letter}`;
};

export const Arrow = ({ up, s = 14 }: { up: boolean; s?: number }) => <span className={up ? 'gr' : 'rd'} style={{ display: 'inline-flex' }}><Icon n={up ? 'up' : 'down'} s={s} /><span className="sr">{up ? tr('in') : tr('out')}</span></span>;
export const Box = ({ n, off, big, tint }: { n: string; off?: boolean; big?: boolean; tint?: number }) => <span className={`bx ${off ? 'off' : tint != null ? `k${tint}` : ''} ${big ? 'l' : ''}`}><Icon n={n} s={big ? 22 : 20} /></span>;
export const IconButton = ({ label, n, onClick, on, small, disabled, s = 20 }: { label: string; n: string; onClick: () => void; on?: boolean; disabled?: boolean; small?: boolean; s?: number }) => (
  <button disabled={disabled} type="button" className={`ib ${small ? 's' : ''} ${on ? 'on' : ''}`} aria-label={label} title={label} aria-pressed={on} onClick={onClick}><Icon n={n} s={s} /></button>
);
export const Button = ({ children, icon, look = '', onClick, submit, disabled }: { children: ReactNode; icon?: string; look?: string; onClick?: () => void; submit?: boolean; disabled?: boolean }) => (
  <button type={submit ? 'submit' : 'button'} className={`btn ${look}`} onClick={onClick} disabled={disabled}>{icon && <Icon n={icon} s={18} w={icon === 'plus' ? 2 : 1.5} />}{children}</button>
);
export const Panel = ({ title, n, end, children, style }: { title: string; n?: number; end?: ReactNode; children: ReactNode; style?: CSSProperties }) => (
  <section className="card" style={style}><div className="ch"><h2 className="cap">{title}</h2>{n != null && <span className="count">{n}</span>}<span className="sp" />{end}</div>{children}</section>
);
/** Rows a list adds with one press. More at once makes a long list slow to open. */
const ADDS = 100;
/** A long list starts with its first rows, and the last line brings the rest. Give it a `key` that changes with what it lists. */
export function Rows<T>({ list, first, of = '', children }: { list: T[]; first: number; /** What the rows are, when the title does not say it. */ of?: string; children: (x: T, i: number) => ReactNode }) {
  const [most, setMost] = useState(first), left = list.length - most, name = of && ` ${of}`;
  return <>{list.slice(0, most).map((x, i) => children(x, i))}
    {left > 0 ? <button type="button" className="li more" onClick={() => setMost(left > ADDS ? most + ADDS : list.length)}>{left > ADDS ? tr('Show {0} more of {1}{2}', ADDS, list.length.toLocaleString(LOCALE), name) : tr('Show all {0}{1}', list.length.toLocaleString(LOCALE), name)}<Icon n="chevron-down" s={16} /></button>
      : most > first && list.length > first && <button type="button" className="li more" onClick={() => setMost(first)}>{tr('Show fewer')}<Icon n="chevron-down" s={16} /></button>}</>;
}
export const Bar = ({ part, edge }: { part: number; edge?: boolean }) => <div className={`bar ${edge ? 'e' : ''}`}><i className={part > 1 ? 'rd' : part >= 0.75 ? 'am' : ''} style={{ width: `${Math.min(Math.max(part, 0), 1) * 100}%` }} /></div>;
export function Seg<T extends string>({ label, options, value, onChange }: { label: string; options: [T, string][]; value: T; onChange: (v: T) => void }) {
  const ref = useRef<HTMLDivElement>(null);
  const [at, setAt] = useState<CSSProperties | null>(null);
  useLayoutEffect(() => {
    const put = () => { const b = ref.current?.querySelector<HTMLElement>('.on'); if (b) setAt({ width: b.offsetWidth, transform: `translateX(${b.offsetLeft}px)` }); };
    put();
    const o = new ResizeObserver(put);
    o.observe(ref.current!);
    return () => o.disconnect();
  }, [value]);
  return <div ref={ref} className="seg" role="group" aria-label={label}>{at && <i style={at} aria-hidden />}{options.map(([v, t]) => <button key={v} type="button" className={v === value ? 'on' : ''} aria-pressed={v === value} onClick={() => onChange(v)}><span data-t={t}>{t}</span></button>)}</div>;
}
export const Switch = ({ label, on, onChange }: { label: string; on: boolean; onChange: (v: boolean) => void }) => <button type="button" role="switch" aria-checked={on} aria-label={label} className={`sw ${on ? 'on' : ''}`} onClick={() => onChange(!on)} />;
export const Check = ({ label, on, onChange }: { label: string; on: boolean; onChange: (v: boolean) => void }) => (
  <button type="button" role="checkbox" aria-checked={on} aria-label={label} className={`ck ${on ? 'on' : ''}`} onClick={(e) => { e.stopPropagation(); onChange(!on); }}>{on && <Icon n="check" s={13} w={3} />}</button>
);
export const Empty = ({ children }: { children: ReactNode }) => <p className="mut" style={{ padding: '28px 20px', textAlign: 'center' }}>{children}</p>;
export const Facts = ({ rows }: { rows: [string, ReactNode][] }) => <dl>{rows.map(([k, v]) => <div className="kv" key={k}><dt>{k}</dt><dd>{v}</dd></div>)}</dl>;

export function Field({ label, error, children, lead }: { label: string; error?: string; children: (p: { id: string; 'aria-invalid'?: boolean; 'aria-describedby'?: string }) => ReactNode; lead?: ReactNode }) {
  const id = useId();
  return (
    <div className="fld"><label htmlFor={id}>{label}</label>
      <span className={`in ${error ? 'bad' : ''}`} style={error ? { borderColor: 'var(--red)' } : undefined}>{lead}{children({ id, ...(error ? { 'aria-invalid': true, 'aria-describedby': `${id}e` } : {}) })}</span>
      {error && <span className="err" id={`${id}e`}>{error}</span>}
    </div>
  );
}
export const Select = ({ label, value, onChange, options, lead, error }: { label: string; value: string; onChange: (v: string) => void; options: [string, string][]; lead?: ReactNode; error?: string }) => (
  <Field label={label} lead={lead} error={error}>{(p) => <><select {...p} value={value} onChange={(e) => onChange(e.target.value)}>{options.map(([v, t]) => <option key={v} value={v}>{t}</option>)}</select><Icon n="chevron-down" s={18} /></>}</Field>
);

/** Focus moves in when a layer opens and goes back to where it was; Esc closes it. */
function useLayer(onClose: () => void, kind: 'drawer' | 'modal' | 'pop') {
  const ref = useRef<HTMLDivElement>(null);
  useLeave(ref, kind);
  const close = useRef(onClose);
  close.current = onClose;
  useEffect(() => {
    const before = document.activeElement as HTMLElement | null;
    const first = ref.current?.querySelector<HTMLElement>('[data-first]') ?? ref.current?.querySelector<HTMLElement>('input,select') ?? ref.current;
    first?.focus();
    const key = (e: KeyboardEvent) => { if (e.key === 'Escape') { e.stopPropagation(); close.current(); } };
    document.addEventListener('keydown', key);
    return () => { document.removeEventListener('keydown', key); before?.focus?.(); };
  }, []);
  return ref;
}
export function Modal({ title, sub, onClose, children, foot, onSubmit, width = 560 }: { title: string; sub?: string; onClose: () => void; children: ReactNode; foot: ReactNode; onSubmit: () => void; width?: number }) {
  const ref = useLayer(onClose, 'modal');
  return (
    <div className="scrim" onMouseDown={(e) => { if (e.target === e.currentTarget) onClose(); }}>
      <div ref={ref} tabIndex={-1} className="modal" role="dialog" aria-modal aria-label={title} style={{ width }}>
        <div className="mh"><div className="sp"><h2 className="t-md">{title}</h2>{sub && <p className="mut">{sub}</p>}</div><IconButton label={tr('Close')} n="x" onClick={onClose} /></div>
        <form noValidate onSubmit={(e) => { e.preventDefault(); onSubmit(); }}><div className="mb">{children}</div><div className="mf">{foot}</div></form>
      </div>
    </div>
  );
}
export function Drawer({ title, onClose, step, children, foot }: { title: string; onClose: () => void; step?: [(() => void) | undefined, (() => void) | undefined]; children: ReactNode; foot?: ReactNode }) {
  const ref = useLayer(onClose, 'drawer');
  return (
    <div className="side-layer"><div className="veil" onClick={onClose} /><div ref={ref} tabIndex={-1} className="drawer" role="dialog" aria-modal aria-label={title}>
      <div className="mh" style={{ borderBottom: '1px solid var(--g300)', paddingBottom: 16 }}><h2 className="t-md sp">{title}</h2>
        {step?.[0] && <IconButton small label={tr('Previous')} n="chevron-up" onClick={step[0]} />}{step?.[1] && <IconButton small label={tr('Next')} n="chevron-down" onClick={step[1]} />}<IconButton small label={tr('Close')} n="x" onClick={onClose} /></div>
      <div className="dbody" style={{ padding: '20px 24px', display: 'flex', flexDirection: 'column', gap: 16, flex: 1 }}>{children}</div>
      {foot && <div className="mf">{foot}</div>}
    </div></div>
  );
}
export function Popover({ label, name = '', onClose, children, style }: { label: string; /** For the styles and the guides: a label changes with the language. */ name?: string; onClose: () => void; children: ReactNode; style: CSSProperties }) {
  const ref = useLayer(onClose, 'pop');
  return <div className="pop-layer"><div className="away" onMouseDown={onClose} /><div ref={ref} tabIndex={-1} className={`pop ${name}`} role="dialog" aria-label={label} style={style}>{children}</div></div>;
}
