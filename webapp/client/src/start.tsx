// The first page of someone who has no data yet: the two things Nituva needs to begin.
import { useState } from 'react';
import { digits } from './real';
import { Button, currencyName, Field, Icon, Mark, Select, Seg, sign } from './ui';
import { parseMoney } from './model';

/** ForeignCurrencyService.allCurrencies on the phone, the usual ones first. */
const CURRENCIES = ['BRL', 'USD', 'EUR', 'GBP', 'AUD', 'BGN', 'CAD', 'CHF', 'CNY', 'CZK', 'DKK', 'HKD', 'HUF', 'IDR', 'ILS', 'INR', 'ISK', 'JPY', 'KRW', 'MXN', 'MYR', 'NOK', 'NZD', 'PHP', 'PLN', 'RON', 'SEK', 'SGD', 'THB', 'TRY', 'ZAR'];

export function Start({ guess, error, onStart, onBack }: { guess: string; error: string; onStart: (currency: string, cents: number) => void; onBack: () => void }) {
  const [currency, setCurrency] = useState(guess);
  const [value, setValue] = useState('');
  const [side, setSide] = useState<'have' | 'owe'>('have');
  const [tried, setTried] = useState(false);
  const empty = !value.trim(), zero = /^[0.,\s]+$/.test(value), cents = empty || zero ? 0 : parseMoney(value, digits(currency));
  const save = () => { setTried(true); if (cents == null) return; onStart(currency, side === 'owe' ? -cents : cents); };
  return (
    <main className="door"><form className="doorbox" noValidate onSubmit={(e) => { e.preventDefault(); save(); }}>
      <div className="row"><Mark s={40} /><span className="t-lg">Nituva</span></div>
      <div><h1 className="t-lg">Start here</h1><p className="mut">There is no Nituva data in this Google Drive yet. Two answers, and your space is ready.</p></div>
      {error && <div className="bn lines a" role="alert"><span className="am"><Icon n="info" /></span><span className="sp">{error}</span></div>}
      <Select label="Your main currency" value={currency} onChange={setCurrency} options={CURRENCIES.map((c) => [c, `${currencyName(c)} (${c})`])} />
      <div className="col g8">
        <Field label="How much is in your account today?" error={tried && cents == null ? 'Write an amount, or leave it empty for zero' : ''} lead={<span className="mut">{sign(currency)}</span>}>{(p) => <input {...p} inputMode="decimal" placeholder="0.00" value={value} onChange={(e) => setValue(e.target.value)} autoComplete="off" />}</Field>
        <Seg label="Above or below zero" value={side} onChange={setSide} options={[['have', 'I have this'], ['owe', 'I am below zero']]} />
        <p className="xs mut">Add up the accounts you use day to day. Leave out credit cards: they get their own place.</p>
      </div>
      <ul className="facts">
        <li><Icon n="cloud" />It is saved only in your own Google Drive, in a folder that only Nituva opens.</li>
        <li><Icon n="user" />On a phone later, sign in to Nituva with this same Google account and connect Google Drive. Your data comes along.</li>
      </ul>
      <Button look="w" submit>Start</Button>
      <Button look="w q" onClick={onBack}>Back</Button>
    </form></main>
  );
}
