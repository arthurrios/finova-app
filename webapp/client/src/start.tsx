// The first page of someone who has no data yet: the two things Nituva needs to begin.
import { tr } from './i18n';
import { useState } from 'react';
import { digits } from './real';
import { Button, CURRENCIES, currencyName, Field, Icon, Mark, Select, Seg, plain, showIn, sign } from './ui';
import { parseMoney } from './model';

export function Start({ guess, error, onStart, onBack }: { guess: string; error: string; onStart: (currency: string, cents: number) => void; onBack: () => void }) {
  const [currency, setCurrency] = useState(guess);
  const [value, setValue] = useState('');
  const [side, setSide] = useState<'have' | 'owe'>('have');
  const [tried, setTried] = useState(false);
  showIn(currency); // the amount is written as people with this currency write it
  const empty = !value.trim(), zero = /^[0.,\s]+$/.test(value), cents = empty || zero ? 0 : parseMoney(value, digits(currency));
  const save = () => { setTried(true); if (cents == null) return; onStart(currency, side === 'owe' ? -cents : cents); };
  return (
    <main className="door"><form className="doorbox" noValidate onSubmit={(e) => { e.preventDefault(); save(); }}>
      <div className="row"><Mark s={40} /><span className="t-lg">Nituva</span></div>
      <div><h1 className="t-lg">{tr('Start here')}</h1><p className="mut">{tr('There is no Nituva data in this Google Drive yet. Two answers, and your space is ready.')}</p></div>
      {error && <div className="bn lines a" role="alert"><span className="am"><Icon n="info" /></span><span className="sp">{error}</span></div>}
      <Select label={tr('Your main currency')} value={currency} onChange={setCurrency} options={CURRENCIES.map((c) => [c, `${currencyName(c)} (${c})`])} />
      <div className="col g8">
        <Field label={tr('How much is in your account today?')} error={tried && cents == null ? tr('Write an amount, or leave it empty for zero') : ''} lead={<span className="mut">{sign(currency)}</span>}>{(p) => <input {...p} inputMode="decimal" placeholder={plain(0, currency)} value={value} onChange={(e) => setValue(e.target.value)} autoComplete="off" />}</Field>
        <Seg label={tr('Above or below zero')} value={side} onChange={setSide} options={[['have', tr('I have this')], ['owe', tr('I am below zero')]]} />
        <p className="xs mut">{tr('Add up the accounts you use day to day. Leave out credit cards: they get their own place.')}</p>
      </div>
      <ul className="facts">
        <li><Icon n="cloud" />{tr('It is saved only in your own Google Drive, in a folder that only Nituva opens.')}</li>
        <li><Icon n="user" />{tr('On a phone later, sign in to Nituva with this same Google account and connect Google Drive. Your data comes along.')}</li>
      </ul>
      <Button look="w" submit>{tr('Start')}</Button>
      <Button look="w q" onClick={onBack}>{tr('Back')}</Button>
    </form></main>
  );
}
