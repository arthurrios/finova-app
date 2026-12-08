'use client';
import { useEffect, useState } from 'react';
import type { Dict } from '@/lib/content';
import { APP_STORE_URL } from '@/lib/content';
import { Logo } from './Logo';

export function Header({ d }: { d: Dict }) {
  const [scrolled, setScrolled] = useState(false);
  useEffect(() => {
    const on = () => setScrolled(window.scrollY > window.innerHeight - 80);
    on();
    window.addEventListener('scroll', on, { passive: true });
    return () => window.removeEventListener('scroll', on);
  }, []);
  return (
    <header className="header" data-scrolled={scrolled}>
      <div className="wrap header-inner">
        <a className="wordmark" href={`/${d.lang}`} aria-label="Nituva"><Logo tone={scrolled ? 'light' : 'dark'} /></a>
        <nav className="nav" aria-label="Main">
          <a href="#how">{d.nav.how}</a>
          <a href="#novo">{d.nav.new}</a>
          <a href="#privacidade">{d.nav.privacy}</a>
        </nav>
        <div className="header-actions">
          <a className="lang-link" href={d.nav.otherHref} hrefLang={d.lang === 'pt' ? 'en' : 'pt-BR'}>{d.nav.other}</a>
          <a className="btn btn-dark btn-sm" href={APP_STORE_URL}>{d.nav.download}</a>
        </div>
      </div>
    </header>
  );
}
