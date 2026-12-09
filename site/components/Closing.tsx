import type { Dict } from '@/lib/content';
import { Bank, X } from './icons';
import { Logo, Mark } from './Logo';

export function Privacy({ d }: { d: Dict }) {
  const pt = d.lang === 'pt';
  return (
    <section className="privacy" id="privacidade">
      <div className="wrap privacy-box">
        <div style={{ display: 'flex', flexDirection: 'column', gap: 16 }}>
          <p className="kicker" style={{ margin: 0 }}>{d.privacy.kicker}</p>
          <h2 className="h2">{d.privacy.title}</h2>
          <p className="lead">{d.privacy.body}</p>
          <p style={{ margin: 0 }}><a className="privacy-link" href={`/${d.lang}/privacidade`}>{d.privacy.link}</a></p>
        </div>
        <div className="device-diagram" aria-hidden="true">
          <div className="dd-node"><div className="dd-box"><Bank size={24} /></div>{pt ? 'Seu banco' : 'Your bank'}</div>
          <X size={20} className="dd-cross" />
          <div className="dd-node"><div className="dd-box on"><Mark size={32} tone="dark" /></div>{pt ? 'Seu telefone' : 'Your phone'}</div>
        </div>
      </div>
    </section>
  );
}

export function Footer({ d }: { d: Dict }) {
  return (
    <footer className="footer">
      <div className="wrap footer-inner">
        <span className="wordmark"><Logo tile /></span>
        <nav className="footer-links" aria-label="Footer">
          <a href={`/${d.lang}/privacidade`}>{d.footer.privacy}</a>
          <a href="/delete-account">{d.footer.deleteAccount}</a>
          <a href={d.nav.otherHref}>{d.footer.lang}</a>
        </nav>
        <span>© 2026 Nituva</span>
      </div>
    </footer>
  );
}
