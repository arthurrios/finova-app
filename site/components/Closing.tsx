import type { Dict } from '@/lib/content';
import { APP_STORE_URL } from '@/lib/content';
import { AppleLogo, Bank, Phone, X } from './icons';

export function Privacy({ d }: { d: Dict }) {
  const pt = d.lang === 'pt';
  return (
    <section className="privacy" id="privacidade">
      <div className="wrap privacy-box">
        <div style={{ display: 'flex', flexDirection: 'column', gap: 16 }}>
          <p className="kicker" style={{ margin: 0 }}>{d.privacy.kicker}</p>
          <h2 className="h2">{d.privacy.title}</h2>
          <p className="lead">{d.privacy.body}</p>
          <p style={{ margin: 0 }}><a className="privacy-link" href="/privacidade">{d.privacy.link}</a></p>
        </div>
        <div className="device-diagram" aria-hidden="true">
          <div className="dd-node"><div className="dd-box"><Bank size={24} /></div>{pt ? 'Seu banco' : 'Your bank'}</div>
          <X size={20} className="dd-cross" />
          <div className="dd-node"><div className="dd-box on"><Phone size={24} /></div>{pt ? 'Seu telefone' : 'Your phone'}</div>
        </div>
      </div>
    </section>
  );
}

export function Download({ d }: { d: Dict }) {
  return (
    <section className="download">
      <div className="wrap">
        <div className="download-inner">
          <div>
            <h2 className="h2">{d.download.title}</h2>
            <p className="lead">{d.download.body}</p>
          </div>
          <div className="download-actions">
            <a className="btn btn-light" href={APP_STORE_URL}><AppleLogo className="apple" />{d.download.cta}</a>
            <span className="download-soon">{d.download.android}</span>
          </div>
        </div>
        <div className="download-months" aria-hidden="true">
          {d.months.slice(0, 2).map((m) => <span key={m.short}>{m.short}</span>)}
          <b>{d.months[2].short}</b>
          {d.months.slice(3).map((m) => <span key={m.short}>{m.short}</span>)}
        </div>
      </div>
    </section>
  );
}

export function Footer({ d }: { d: Dict }) {
  return (
    <footer className="footer">
      <div className="wrap footer-inner">
        <span className="wordmark">Nituva</span>
        <nav className="footer-links" aria-label="Footer">
          <a href="/privacidade">{d.footer.privacy}</a>
          <a href="/delete-account">{d.footer.deleteAccount}</a>
          <a href={d.nav.otherHref}>{d.footer.lang}</a>
        </nav>
        <span>© 2026 Nituva</span>
      </div>
    </footer>
  );
}
