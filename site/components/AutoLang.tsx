import Script from 'next/script';
import { Logo } from './Logo';

/**
 * A page that sends the visitor to the Portuguese or English page by itself, with no choice to make.
 * Portuguese when the browser's language is Portuguese or the clock is on a Brazilian time zone
 * (a stand-in for location the browser gives without asking); English otherwise. On Firebase the
 * `i18n` setting answers "/" by country before this page loads, so this is the fallback.
 */
export function AutoLang({ pt, en }: { pt: string; en: string }) {
  const js = `(function(){try{var l=(navigator.languages&&navigator.languages[0])||navigator.language||'';var z=(Intl.DateTimeFormat().resolvedOptions().timeZone||'');var br=/^(America\\/(Sao_Paulo|Bahia|Fortaleza|Recife|Maceio|Belem|Araguaina|Manaus|Cuiaba|Campo_Grande|Porto_Velho|Boa_Vista|Rio_Branco|Eirunepe|Santarem|Noronha)|Brazil\\/)/.test(z);location.replace(/^pt/i.test(l)||br?${JSON.stringify(pt)}:${JSON.stringify(en)});}catch(e){location.replace(${JSON.stringify(pt)});}})();`;
  return (
    <main className="picker">
      <Script id="lang" strategy="beforeInteractive">{js}</Script>
      <noscript><meta httpEquiv="refresh" content={`0;url=${pt}`} /></noscript>
      <p className="wordmark" style={{ justifyContent: 'center', display: 'flex' }}><Logo size={40} /></p>
    </main>
  );
}
