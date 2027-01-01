// Asks Google for a key that can only open Nituva's own hidden folder in the person's Drive, and the family
// group files that Nituva made or the person chose in Nituva. The web only reads them. The key
// lasts about an hour and lives in this tab's memory. It never goes to our server.
import { initializeApp } from 'firebase/app';
import { browserPopupRedirectResolver, GoogleAuthProvider, initializeAuth, inMemoryPersistence, signInWithPopup, signOut, type Auth } from 'firebase/auth';
import { DriveError } from './drive';

export const SCOPES = ['https://www.googleapis.com/auth/drive.appdata', 'https://www.googleapis.com/auth/drive.file'];
let auth: Auth | undefined;

/** Before the click: a browser only allows Google's window straight after it. */
export async function prepare() {
  if (auth) return;
  const r = await fetch('/__/firebase/init.json');
  if (!r.ok) throw new DriveError('network');
  auth = initializeAuth(initializeApp(await r.json()), { persistence: inMemoryPersistence, popupRedirectResolver: browserPopupRedirectResolver });
}

export async function askGoogle(email: string): Promise<string> {
  const provider = new GoogleAuthProvider();
  for (const s of SCOPES) provider.addScope(s);
  provider.setCustomParameters({ login_hint: email });
  const result = await signInWithPopup(auth!, provider);
  const token = GoogleAuthProvider.credentialFromResult(result)?.accessToken;
  await signOut(auth!);
  if (!token) throw new DriveError('sign_in');
  return token;
}
