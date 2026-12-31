'use client';
import { useEffect, useState } from 'react';
import { MeshGradient } from './MeshGradient';
import { Logo } from './Logo';
import { APP_STORE_URL } from '@/lib/content';

// The hero's "night" colours (PALETTES.night).
const NIGHT = { base: '#0F0F0F', colors: ['#DA4BDD', '#6E1F70', '#2D2D2D', '#B23BB5', '#160816'] };

const TEXT = {
  pt: {
    kicker: 'Convite para um grupo',
    titleNamed: (owner: string, group: string) => `${owner} convidou você para o grupo ${group}`,
    title: 'Você recebeu um convite para um grupo',
    lead: 'Abra o convite no app Nituva para entrar no grupo.',
    open: 'Abrir no Nituva',
    get: 'Baixar o Nituva',
    noApp: 'Ainda não tem o app? Instale o Nituva e toque no link do convite de novo.',
    private: 'A chave do grupo fica só neste link. Este site não recebe e não guarda o convite.',
    badTitle: 'Este link de convite está incompleto',
    badLead: 'Peça um novo link para quem convidou você.',
    home: 'Página inicial',
  },
  en: {
    kicker: 'Group invite',
    titleNamed: (owner: string, group: string) => `${owner} invited you to the group ${group}`,
    title: 'You have an invite to a group',
    lead: 'Open the invite in the Nituva app to join the group.',
    open: 'Open in Nituva',
    get: 'Get Nituva',
    noApp: "Don't have the app yet? Install Nituva, then tap the invite link again.",
    private: 'The group key is only in this link. This site does not receive or keep the invite.',
    badTitle: 'This invite link is not complete',
    badLead: 'Ask the person who invited you for a new link.',
    home: 'Home page',
  },
};

type State = { kind: 'wait' } | { kind: 'bad' } | { kind: 'ok'; fragment: string; owner?: string; group?: string };

// d1: a group folder. d2: a group whose files the member picks. The app reads both.
const PREFIX = /^d[12]\./;
const clip = (s: unknown) => (typeof s === 'string' ? s.trim().slice(0, 60) : '');

/** Reads the invite from the "#" part in the browser only. Same format as DriveGroupInvite in the app. */
function read(hash: string): State {
  const fragment = hash.replace(/^#/, '');
  if (!PREFIX.test(fragment)) return { kind: 'bad' };
  try {
    const b64 = fragment.replace(PREFIX, '').replace(/-/g, '+').replace(/_/g, '/');
    const bytes = Uint8Array.from(atob(b64 + '='.repeat((4 - (b64.length % 4)) % 4)), (c) => c.charCodeAt(0));
    const p = JSON.parse(new TextDecoder().decode(bytes));
    if (typeof p?.k !== 'string' || typeof p?.g !== 'string') return { kind: 'bad' };
    return { kind: 'ok', fragment, owner: clip(p.on) || undefined, group: clip(p.n) || undefined };
  } catch {
    return { kind: 'bad' };
  }
}

/** The /join page. The app opens the link directly when it is installed; this page is the fallback. */
export function JoinInvite() {
  const [lang, setLang] = useState<'pt' | 'en'>('pt');
  const [state, setState] = useState<State>({ kind: 'wait' });

  useEffect(() => {
    // One language for the whole page: the browser's language. ?lang=pt|en forces one (for testing;
    // the app's invite links never carry it).
    const asked = new URLSearchParams(window.location.search).get('lang');
    const l = asked === 'pt' || asked === 'en' ? asked : navigator.language?.toLowerCase().startsWith('pt') ? 'pt' : 'en';
    setLang(l);
    document.documentElement.lang = l === 'pt' ? 'pt-BR' : 'en';
    const update = () => setState(read(window.location.hash));
    update();
    window.addEventListener('hashchange', update);
    return () => window.removeEventListener('hashchange', update);
  }, []);

  const t = TEXT[lang];
  const bad = state.kind === 'bad';
  const title = bad ? t.badTitle : state.kind === 'ok' && state.owner && state.group ? t.titleNamed(state.owner, state.group) : t.title;

  return (
    <main className="nf join">
      <MeshGradient {...NIGHT} speed={0.5} />
      <div className="wrap nf-inner" style={{ visibility: state.kind === 'wait' ? 'hidden' : 'visible' }}>
        <a className="wordmark nf-logo" href={`/${lang}`} aria-label="Nituva" rel="noreferrer"><Logo tile /></a>
        <p className="kicker join-kicker">{t.kicker}</p>
        <h1 className="h2">{title}</h1>
        <p className="lead">{bad ? t.badLead : t.lead}</p>
        <div className="nf-actions">
          {state.kind === 'ok' && <a className="btn btn-light" href={`nituva://join#${state.fragment}`}>{t.open}</a>}
          {bad ? (
            <a className="btn btn-light" href={`/${lang}`} rel="noreferrer">{t.home}</a>
          ) : (
            <a className="nf-link" href={APP_STORE_URL} rel="noreferrer">{t.get}</a>
          )}
        </div>
        {!bad && (
          <div className="nf-en">
            <p>{t.noApp}</p>
            <p className="join-private">{t.private}</p>
          </div>
        )}
      </div>
    </main>
  );
}
