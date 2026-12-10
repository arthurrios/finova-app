import type { Dict } from '@/lib/content';
import { Logo } from './Logo';

export function Footer({ d }: { d: Dict }) {
  return (
    <footer className="footer">
      <div className="wrap footer-inner">
        <span className="wordmark"><Logo tile /></span>
        <nav className="footer-links" aria-label="Footer">
          <a href={`/${d.lang}/your-data`}>{d.lang === 'pt' ? 'Seus dados' : 'Your data'}</a>
          <a href={`/${d.lang}/privacy`}>{d.footer.privacy}</a>
          <a href="/delete-account">{d.footer.deleteAccount}</a>
          <a href={d.nav.otherHref}>{d.footer.lang}</a>
        </nav>
        <span>© 2026 Nituva</span>
      </div>
    </footer>
  );
}
