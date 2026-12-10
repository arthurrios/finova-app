import type { Metadata } from 'next';
import './globals.css';
import { lato } from '@/lib/fonts';
import { MeshGradient } from '@/components/MeshGradient';
import { Logo } from '@/components/Logo';

// The hero's "night" colours (PALETTES.night).
const NIGHT = { base: '#0F0F0F', colors: ['#DA4BDD', '#6E1F70', '#2D2D2D', '#B23BB5', '#160816'] };

export const metadata: Metadata = {
  title: 'Página não encontrada · Nituva',
  description: 'Esta página não existe. This page does not exist.',
  robots: { index: false, follow: true },
};

/** One 404 for the whole site (it has two root layouts). It cannot know the language, so it speaks both. */
export default function GlobalNotFound() {
  return (
    <html lang="pt-BR" className={lato.variable}>
      <body>
        <main className="nf">
          <MeshGradient {...NIGHT} speed={0.5} />
          <div className="wrap nf-inner">
            <a className="wordmark nf-logo" href="/" aria-label="Nituva"><Logo tile /></a>
            <p className="nf-code" aria-hidden="true">404</p>
            <h1 className="h2">Esta página não existe</h1>
            <p className="lead">O endereço pode ter mudado. Comece pela página inicial ou veja tudo o que o Nituva faz.</p>
            <div className="nf-actions">
              <a className="btn btn-light" href="/pt">Página inicial</a>
              <a className="nf-link" href="/pt/features/cards-installments">Ver os recursos</a>
            </div>
            <div className="nf-en" lang="en">
              <p><b>This page does not exist.</b> The address may have changed.</p>
              <div className="nf-actions">
                <a className="nf-link" href="/en">Home page</a>
                <a className="nf-link" href="/en/features/cards-installments">See the features</a>
              </div>
            </div>
          </div>
        </main>
      </body>
    </html>
  );
}
