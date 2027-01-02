// The only page anyone can open. It has nothing of the app in it: it signs the person in with Google
// and asks the server to open the door.
import { initializeApp } from 'firebase/app';
import { browserPopupRedirectResolver, GoogleAuthProvider, initializeAuth, inMemoryPersistence, signInWithPopup, signOut, type Auth } from 'firebase/auth';
import { StrictMode, useEffect, useState } from 'react';
import { createRoot } from 'react-dom/client';
import { tr } from '../src/i18n';
import '../src/nituva.css';
import { Icon, Mark } from '../src/ui';
import art from './login.png';

const SAY: Record<string, string> = {
  not_on_list: tr('Nituva on the web is not available for this account yet. It is a private test for now.'),
  google_only: tr('Use a Google account to sign in to this test.'),
  failed: tr('The sign-in did not work. Please try again.'),
  popup: tr('The browser blocked the Google window. Allow pop-ups for this page, then try again.'),
};
const Google = () => <svg width="20" height="20" viewBox="0 0 48 48" aria-hidden><path fill="#4285F4" d="M45.1 24.5c0-1.6-.1-3.1-.4-4.5H24v8.5h11.8a10.1 10.1 0 0 1-4.4 6.6v5.5h7.1c4.200-3.800 6.600-9.500 6.600-16.100z"/><path fill="#34A853" d="M24 46c5.900 0 10.900-2 14.500-5.400l-7.100-5.500c-2 1.300-4.500 2.100-7.400 2.100-5.700 0-10.500-3.900-12.300-9.100H4.400v5.700A22 22 0 0 0 24 46z"/><path fill="#FBBC05" d="M11.700 28.100a13.200 13.200 0 0 1 0-8.400V14H4.400a22 22 0 0 0 0 19.800z"/><path fill="#EA4335" d="M24 10.700c3.200 0 6.100 1.100 8.400 3.300l6.300-6.300A22 22 0 0 0 4.400 14l7.300 5.700C13.500 14.600 18.300 10.700 24 10.700z"/></svg>;

// Firebase Hosting gives the project's public settings at this address, so they are not in the code.
const ready: Promise<Auth> = fetch('/__/firebase/init.json').then((r) => r.json()).then((config) => {
  const auth = initializeAuth(initializeApp(config), { persistence: inMemoryPersistence, popupRedirectResolver: browserPopupRedirectResolver });
  return auth;
});

function Login() {
  const [error, setError] = useState(new URLSearchParams(location.search).has('closed') ? 'not_on_list' : '');
  const [busy, setBusy] = useState(false);
  const [auth, setAuth] = useState<Auth | null>(null);
  // Ready before the click: a browser only allows the Google window straight after it.
  useEffect(() => { ready.then(setAuth, () => setError('failed')); }, []);
  const signIn = async () => {
    if (!auth) return;
    setBusy(true);
    setError('');
    try {
      const provider = new GoogleAuthProvider();
      provider.setCustomParameters({ prompt: 'select_account' });
      const { user } = await signInWithPopup(auth, provider);
      const res = await fetch('/api/session', { method: 'POST', headers: { 'content-type': 'application/json' }, body: JSON.stringify({ idToken: await user.getIdToken() }) });
      // From here the cookie is the session; this page keeps nothing.
      await signOut(auth);
      if (res.ok) { location.replace(`/${/^#d2\.[\w-]+$/.test(location.hash) ? location.hash : ''}`); return; }
      const why = ((await res.json().catch(() => ({}))) as { error?: string }).error ?? '';
      setError(why in SAY ? why : 'failed');
    } catch (e) {
      const code = (e as { code?: string }).code ?? '';
      if (code === 'auth/popup-blocked') setError('popup');
      else if (code !== 'auth/popup-closed-by-user' && code !== 'auth/cancelled-popup-request') setError('failed');
    }
    setBusy(false);
  };
  return (
    <div className="nv" data-theme={matchMedia('(prefers-color-scheme: dark)').matches ? 'dark' : 'light'}><div className="stage">
      <main className="form"><div style={{ width: 400, maxWidth: '100%', display: 'flex', flexDirection: 'column', gap: 20 }}>
        <div className="row"><Mark s={40} /><span className="t-lg">Nituva</span></div>
        <div><h1 className="t-lg">{tr('Welcome!')}</h1><p className="mut" style={{ fontSize: 16, lineHeight: '24px' }}>{tr('This is a private test of Nituva on the web.')}</p></div>
        {error && <div className={`bn lines ${error === 'not_on_list' ? 'm' : 'a'}`} role="alert"><span className={error === 'not_on_list' ? 'acc' : 'am'}><Icon n="info" /></span><span>{SAY[error]}</span></div>}
        <button type="button" className="btn q w" disabled={busy || !auth} onClick={signIn}><Google />{busy ? tr('Waiting for Google…') : tr('Sign in with Google')}</button>
      </div></main><div className="art" style={{ backgroundImage: `url(${art})` }} /></div></div>
  );
}
document.title = tr('Sign in · Nituva');
createRoot(document.getElementById('root')!).render(<StrictMode><Login /></StrictMode>);
