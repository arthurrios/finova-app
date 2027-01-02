// How often, on which days and until when. The same choices as RepeatOptionsSheet on the phones, open inside the form.
import { useState } from 'react';
import { join } from './family';
import { tr } from './i18n';
import { addMonths, dateLabel, dayIn, dayOf, monthOf, weekday } from './model';
import { LAST, nextDays, type Pattern, type Weekend } from './repeat';
import { Field, IconButton, Seg, Select, Switch } from './ui';

export const everyText = (p: Pattern) => (p.unit === 'w' ? (p.every === 1 ? tr('Every week') : tr('Every {0} weeks', p.every)) : p.every === 1 ? tr('Every month') : tr('Every {0} months', p.every));
export function patternText(p: Pattern, date: string) {
  const days = p.days.filter((d) => d !== LAST).map(String), what = p.unit === 'w' ? [weekday(date)] : [...(days.length ? [days.length > 1 ? tr('days {0}', join(days)) : tr('day {0}', days[0])] : []), ...(p.days.includes(LAST) ? [tr('last workday')] : [])];
  return [everyText(p), join(what), ...(p.until ? [tr('until {0}', dateLabel(p.until))] : [])].filter(Boolean).join(' · ');
}
/** The date went to another day: that day of the repeat goes with it. */
export const withDay = (p: Pattern, from: string, to: string): Pattern => (p.unit === 'm' && to && p.days.includes(dayOf(from)) && !p.days.includes(dayOf(to)) ? { ...p, days: [...p.days.filter((d) => d !== dayOf(from)), dayOf(to)].sort((a, b) => a - b) } : p);

export function RepeatForm({ value: p, set, date, today, weekend, setWeekend, onCard, bad, note }: { value: Pattern; set: (p: Pattern) => void; date: string; today: string; weekend: Weekend; setWeekend: (w: Weekend) => void; /** The statement sets the day of a card purchase. */ onCard: boolean; bad?: boolean; note?: string }) {
  const [open, setOpen] = useState(false), ok = /^\d{4}-\d{2}-\d{2}$/.test(date), next = ok ? nextDays(p, date, onCard ? 'exact' : weekend) : [], toggle = (d: number) => set({ ...p, days: p.days.includes(d) ? p.days.filter((x) => x !== d) : [...p.days, d].sort((a, b) => a - b) });
  return <div className="rep" data-coach="repeat">
    <div className="row"><span className="sp"><b style={{ display: 'block' }}>{ok ? patternText(p, date) : everyText(p)}</b><span className={`xs ${bad ? 'bad' : 'mut'}`} role="status">{next.length ? tr('Next dates: {0}', next.map(dateLabel).join(' · ')) : tr('No date fits this repeat. Pick a day, or a later end date.')}</span></span><button type="button" className="lk" aria-expanded={open} onClick={() => setOpen(!open)}>{open ? tr('Done') : tr('Change')}</button></div>
    {note && <p className="xs mut">{note}</p>}
    {open && <div className="col" style={{ gap: 16 }}>
      <div className="fld"><span>{tr('How often')}</span><div className="row wrap"><Seg label={tr('How often')} value={p.unit} onChange={(unit) => unit !== p.unit && set({ ...p, unit, days: unit === 'm' ? [dayOf(date) || 1] : [] })} options={[['w', tr('Weeks')], ['m', tr('Months')]]} /><span className="row" style={{ marginLeft: 'auto', gap: 4 }}><IconButton n="minus" label={tr('One less')} disabled={p.every < 2} onClick={() => set({ ...p, every: p.every - 1 })} /><b style={{ minWidth: 104, textAlign: 'center' }} aria-live="polite">{everyText(p)}</b><IconButton n="plus" label={tr('One more')} disabled={p.every > 11} onClick={() => set({ ...p, every: p.every + 1 })} /></span></div>{p.unit === 'w' && ok && <p className="xs mut">{tr('Repeats on the weekday of the date: {0}.', weekday(date))}</p>}</div>
      {p.unit === 'm' && <div className="fld"><span>{tr('Days of the month')}</span><div className="days" role="group" aria-label={tr('Days of the month')}>{Array.from({ length: 31 }, (_, k) => k + 1).map((d) => <button key={d} type="button" aria-pressed={p.days.includes(d)} onClick={() => toggle(d)}>{d}</button>)}</div>
        <div className="row"><span className="sp">{tr('Last workday of the month')}</span><Switch label={tr('Last workday of the month')} on={p.days.includes(LAST)} onChange={() => toggle(LAST)} /></div><p className="xs mut">{tr('Pick one or more days. In a shorter month, days 29 to 31 are the last day. The last workday skips weekends, not holidays.')}</p></div>}
      {!onCard && !(p.unit === 'm' && p.days.join() === String(LAST)) && <div><Select label={tr('If the day is on a weekend')} value={weekend} onChange={(w) => setWeekend(w as Weekend)} options={[['exact', tr('Exact date')], ['next', tr('Next business day')], ['previous', tr('Previous business day')]]} /><p className="xs mut" style={{ marginTop: 6 }}>{tr('Moves dates off weekends only, not holidays.')}</p></div>}
      <div className="fld"><span>{tr('Ends')}</span><Seg label={tr('Ends')} value={p.until ? 'on' : 'never'} onChange={(v) => { const { until: _old, ...rest } = p, from = date > today ? date : today; set(v === 'on' ? { ...rest, until: dayIn(addMonths(monthOf(from), 12), dayOf(from)) } : rest); }} options={[['never', tr('Never')], ['on', tr('On a date')]]} /></div>
      {p.until && <Field label={tr('Last date')}>{(f) => <input {...f} type="date" min={date} value={p.until} onChange={(e) => e.target.value && set({ ...p, until: e.target.value })} />}</Field>}
    </div>}
  </div>;
}
