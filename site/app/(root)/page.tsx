import Script from 'next/script';
import { Logo } from '@/components/Logo';

// "/" has no server to read Accept-Language, so the browser picks: English phones go to /en, the rest to /pt.
export default function Home() {
  return (
    <main className="picker">
      <Script id="lang" strategy="beforeInteractive">{`(function(){var l=(navigator.languages&&navigator.languages[0])||navigator.language||'pt';location.replace(/^pt/i.test(l)?'/pt':'/en');})();`}</Script>
      <div>
        <p className="wordmark" style={{ justifyContent: 'center', display: 'flex' }}><Logo size={40} /></p>
        <div className="picker-links">
          <a className="btn btn-dark" href="/pt" hrefLang="pt-BR">Português</a>
          <a className="btn btn-ghost" href="/en" hrefLang="en">English</a>
        </div>
      </div>
    </main>
  );
}
