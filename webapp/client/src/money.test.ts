import { afterEach, describe, expect, it } from 'vitest';
import { cash, CURRENCIES, plain, rateText, round, short, showIn, styleOf } from './ui';
import { parseMoney } from './model';

const flat = (s: string) => s.replace(/[\u00a0\u202f]/g, ' ');
afterEach(() => showIn('USD'));

describe('amounts as the phones write them', () => {
  it('reais', () => { showIn('BRL'); expect([cash(3953), cash(123456789), cash(100000, 'USD'), round(123456), short(2830000), short(25000000), short(150000000)].map(flat)).toEqual(['R$ 39,53', 'R$ 1.234.567,89', 'US$ 1.000,00', 'R$ 1.235', 'R$28.3k', 'R$250k', 'R$1.5M']); });
  it('dollars', () => { showIn('USD'); expect([cash(3953), cash(123456789), cash(3953, 'BRL')].map(flat)).toEqual(['$39.53', '$1,234,567.89', 'R$39.53']); });
  it('euros, by the browser language', () => { showIn('EUR'); expect(flat(cash(123456))).toBe('1.234,56 €'); expect([styleOf('EUR', ['en-US', 'en-IE']), styleOf('EUR', ['en-US']), styleOf('BRL', ['en-US'])]).toEqual(['en-IE', 'de-DE', 'pt-BR']); });
  it('a currency without cents', () => { showIn('JPY'); expect(flat(cash(12345))).toBe('￥12,345'); });
  it('rates', () => { showIn('BRL'); expect(flat(rateText('USD', 5.7651))).toBe('US$ 1 = R$ 5,7651'); });
});

it('reads back every amount it writes, in every currency', () => {
  for (const main of CURRENCIES) {
    showIn(main);
    for (const cents of [5, 50, 1200, 3953, 100000, 123456, 123456789]) expect([main, parseMoney(plain(cents))]).toEqual([main, cents]);
  }
});
