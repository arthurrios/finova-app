// Small building blocks shared by every screen.
import { useEffect, useId, useRef, type CSSProperties, type ReactNode } from 'react';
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

const number = new Intl.NumberFormat('en-US', { minimumFractionDigits: 2, maximumFractionDigits: 2 });
export const SIGN = { USD: '$', EUR: '€' } as const;
export const plain = (cents: number) => number.format(Math.abs(cents) / 100);
/** An amount with the small currency sign. A balance below zero keeps its minus. */
export const Money = ({ c, cur = 'USD', sign, className = '' }: { c: number; cur?: 'USD' | 'EUR'; sign?: boolean; className?: string }) => (
  <span className={`v ${className}`}>{sign && c < 0 ? '−' : ''}<small>{SIGN[cur]}</small>{plain(c)}</span>
);
export const short = (cents: number) => (Math.abs(cents) >= 100000 ? `$${(cents / 100000).toFixed(2).replace(/\.?0+$/, '')}k` : `$${Math.round(cents / 100)}`);

export const Arrow = ({ up, s = 14 }: { up: boolean; s?: number }) => <span className={up ? 'gr' : 'rd'} style={{ display: 'inline-flex' }}><Icon n={up ? 'up' : 'down'} s={s} /><span className="sr">{up ? 'in' : 'out'}</span></span>;
export const Box = ({ n, off, big }: { n: string; off?: boolean; big?: boolean }) => <span className={`bx ${off ? 'off' : ''} ${big ? 'l' : ''}`}><Icon n={n} s={big ? 22 : 20} /></span>;
export const IconButton = ({ label, n, onClick, on, small, s = 20 }: { label: string; n: string; onClick: () => void; on?: boolean; small?: boolean; s?: number }) => (
  <button type="button" className={`ib ${small ? 's' : ''} ${on ? 'on' : ''}`} aria-label={label} title={label} aria-pressed={on} onClick={onClick}><Icon n={n} s={s} /></button>
);
export const Button = ({ children, icon, look = '', onClick, submit, disabled }: { children: ReactNode; icon?: string; look?: string; onClick?: () => void; submit?: boolean; disabled?: boolean }) => (
  <button type={submit ? 'submit' : 'button'} className={`btn ${look}`} onClick={onClick} disabled={disabled}>{icon && <Icon n={icon} s={18} w={icon === 'plus' ? 2 : 1.5} />}{children}</button>
);
export const Panel = ({ title, n, end, children, style }: { title: string; n?: number; end?: ReactNode; children: ReactNode; style?: CSSProperties }) => (
  <section className="card" style={style}><div className="ch"><h2 className="cap">{title}</h2>{n != null && <span className="count">{n}</span>}<span className="sp" />{end}</div>{children}</section>
);
export const Bar = ({ part, edge }: { part: number; edge?: boolean }) => <div className={`bar ${edge ? 'e' : ''}`}><i className={part > 1 ? 'rd' : part >= 0.75 ? 'am' : ''} style={{ width: `${Math.min(Math.max(part, 0), 1) * 100}%` }} /></div>;
export const Seg = <T extends string>({ label, options, value, onChange }: { label: string; options: [T, string][]; value: T; onChange: (v: T) => void }) => (
  <div className="seg" role="group" aria-label={label}>{options.map(([v, t]) => <button key={v} type="button" className={v === value ? 'on' : ''} aria-pressed={v === value} onClick={() => onChange(v)}>{t}</button>)}</div>
);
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
      <span className="in" style={error ? { borderColor: 'var(--red)' } : undefined}>{lead}{children({ id, ...(error ? { 'aria-invalid': true, 'aria-describedby': `${id}e` } : {}) })}</span>
      {error && <span className="err" id={`${id}e`}>{error}</span>}
    </div>
  );
}
export const Select = ({ label, value, onChange, options, lead }: { label: string; value: string; onChange: (v: string) => void; options: [string, string][]; lead?: ReactNode }) => (
  <Field label={label} lead={lead}>{(p) => <><select {...p} value={value} onChange={(e) => onChange(e.target.value)}>{options.map(([v, t]) => <option key={v} value={v}>{t}</option>)}</select><Icon n="chevron-down" s={18} /></>}</Field>
);

/** Focus moves in when a layer opens and goes back to where it was; Esc closes it. */
function useLayer(onClose: () => void) {
  const ref = useRef<HTMLDivElement>(null);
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
  const ref = useLayer(onClose);
  return (
    <div className="scrim" onMouseDown={(e) => { if (e.target === e.currentTarget) onClose(); }}>
      <div ref={ref} tabIndex={-1} className="modal" role="dialog" aria-modal aria-label={title} style={{ width }}>
        <div className="mh"><div className="sp"><h2 className="t-md">{title}</h2>{sub && <p className="mut">{sub}</p>}</div><IconButton label="Close" n="x" onClick={onClose} /></div>
        <form noValidate onSubmit={(e) => { e.preventDefault(); onSubmit(); }}><div className="mb">{children}</div><div className="mf">{foot}</div></form>
      </div>
    </div>
  );
}
export function Drawer({ title, onClose, step, children, foot }: { title: string; onClose: () => void; step?: [(() => void) | undefined, (() => void) | undefined]; children: ReactNode; foot?: ReactNode }) {
  const ref = useLayer(onClose);
  return (
    <div ref={ref} tabIndex={-1} className="drawer" role="dialog" aria-label={title}>
      <div className="mh" style={{ borderBottom: '1px solid var(--g300)', paddingBottom: 16 }}><h2 className="t-md sp">{title}</h2>
        {step?.[0] && <IconButton small label="Previous" n="chevron-up" onClick={step[0]} />}{step?.[1] && <IconButton small label="Next" n="chevron-down" onClick={step[1]} />}<IconButton small label="Close" n="x" onClick={onClose} /></div>
      <div className="dbody" style={{ padding: '20px 24px', display: 'flex', flexDirection: 'column', gap: 16, flex: 1 }}>{children}</div>
      {foot && <div className="mf">{foot}</div>}
    </div>
  );
}
export function Popover({ label, onClose, children, style }: { label: string; onClose: () => void; children: ReactNode; style: CSSProperties }) {
  const ref = useLayer(onClose);
  return <><div style={{ position: 'absolute', inset: 0, zIndex: 14 }} onMouseDown={onClose} /><div ref={ref} tabIndex={-1} className="pop" role="dialog" aria-label={label} style={style}>{children}</div></>;
}
