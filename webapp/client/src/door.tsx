// The first page for people who may try their real data: connect Google Drive, or use the made-up data.
import { useEffect, useState } from 'react';
import { DriveError, findSpaces, readSpace, type Space } from './drive';
import { realData, type Real } from './real';
import type { Me } from './store';
import { Button, Icon, Mark } from './ui';

const SAY: Record<string, string> = {
  popup: 'The browser blocked the Google window. Allow pop-ups for this page, then try again.',
  closed: 'The Google window was closed before it finished.',
  sign_in: 'Google did not open your Drive. Please try again.',
  permission: 'Nituva needs the Google Drive box ticked in the Google window. Try again and leave it on.',
  off: 'Google Drive is switched off for Nituva in Google Cloud.',
  other: 'Something went wrong while opening your data. Please try again.',
  network: 'Google Drive did not answer. Check your connection, then try again.',
  file: 'One of the files in your Drive could not be read. Nothing was changed.',
  empty: 'This Google Drive has no Nituva data yet. On your phone, open Settings, then Sync, and connect Google Drive with this same Google account. Then try again.',
  waiting: 'A phone is sending a fresh copy to Google Drive now. Try again when it finishes.',
};
/** What happened, and a short code to tell Claude. Error texts can hold data, so only their kind shows. */
const why = (e: unknown): [string, string] => {
  if (typeof e === 'string') return [e, ''];
  if (e instanceof DriveError) return [e.why, e.detail];
  const code = (e as { code?: string } | null)?.code ?? '';
  if (/popup-blocked/.test(code)) return ['popup', ''];
  if (/closed|cancelled/.test(code)) return ['closed', ''];
  return [code.includes('network') ? 'network' : 'other', code || (e instanceof Error ? e.name : 'unknown')];
};
/** Used only when no phone saved the currency. */
const guess = () => { try { return /-BR$/.test(navigator.language) || Intl.DateTimeFormat().resolvedOptions().timeZone === 'America/Sao_Paulo' ? 'BRL' : 'USD'; } catch { return 'USD'; } };
const when = (t: string) => (t ? new Date(t).toLocaleString('en-US', { month: 'short', day: 'numeric', hour: 'numeric', minute: '2-digit' }) : '');

export interface Opened extends Real { readAt: Date; sentAt: string; missing: number }

export function Door({ me, onOpen, onSample }: { me: Me; onOpen: (r: Opened) => void; onSample: () => void }) {
  const [ready, setReady] = useState(false);
  const [busy, setBusy] = useState('');
  const [[error, detail], setError] = useState<[string, string]>(['', '']);
  const [part, setPart] = useState(0);
  const [choice, setChoice] = useState<{ token: string; spaces: Space[] } | null>(null);
  const load = () => import('./google');
  useEffect(() => { load().then((g) => g.prepare()).then(() => setReady(true), (e) => setError(why(e))); }, []);

  const open = async (space: Space, token: string) => {
    if (space.waiting) throw 'waiting';
    setBusy('Reading your data…');
    const tables = await readSpace(space, token, (done, all) => setPart(all ? done / all : 1));
    onOpen({ ...realData(tables, guess()), readAt: new Date(), sentAt: space.last, missing: space.missing });
  };
  const run = async (work: () => Promise<void>) => {
    setError(['', '']); setPart(0);
    try { await work(); } catch (e) { setError(why(e)); setBusy(''); }
  };
  const connect = () => run(async () => {
    setBusy('Waiting for Google…');
    const g = await load();
    await g.prepare();
    const token = await g.askGoogle(me.email);
    setBusy('Looking for your data…');
    const spaces = await findSpaces(token);
    // The newest login comes first. Another one that is newer than this login may be the one the phone uses now, so ask.
    const mine = spaces.length === 1 || spaces[0]?.id === me.id ? spaces[0] : undefined;
    if (!spaces.length) throw 'empty';
    if (mine) return open(mine, token);
    setBusy('');
    setChoice({ token, spaces });
  });

  return (
    <main className="door"><div className="doorbox">
      <div className="row"><Mark s={40} /><span className="t-lg">Nituva</span></div>
      <div><h1 className="t-lg">See your own data</h1><p className="mut">Nituva opens the copy that your phone keeps in your Google Drive.</p></div>
      <ul className="facts">
        <li><Icon n="eye" />Only for viewing. Nothing changes on your phone or in your Drive.</li>
        <li><Icon n="shield-check" />It goes from Google straight to this tab, and is gone when you close it.</li>
        <li><Icon n="cloud" />Nituva can open only its own folder, not your other files.</li>
      </ul>
      {error && <div className={`bn lines ${error === 'empty' || error === 'waiting' ? 'm' : 'a'}`} role="alert"><span className={error === 'empty' || error === 'waiting' ? 'acc' : 'am'}><Icon n="info" /></span><span className="sp">{SAY[error]}{detail && <span className="xs mut" style={{ display: 'block' }}>Code: {detail}</span>}</span></div>}
      {choice && !busy ? <><p className="b">This Drive has more than one Nituva login. Which one do you want to open?</p>{choice.spaces.map((s, k) => <button key={s.id} type="button" className="opt" onClick={() => run(() => open(s, choice.token))}><span><b style={{ display: 'block' }}>Login {k + 1}{s.id === me.id ? ' (this one)' : ''}</b><span className="xs mut">{s.last ? `Last change sent ${when(s.last)}` : 'No date'}</span></span></button>)}</>
        : busy ? <div role="status"><div className="row"><span className="b">{busy}</span><span className="sp" />{part > 0 && <span className="mut">{Math.round(part * 100)}%</span>}</div><div className={`bar ${part ? '' : 'idle'}`} style={{ marginTop: 10 }}><i style={{ width: part ? `${part * 100}%` : '35%' }} /></div></div>
          : <Button look="w" icon="cloud" onClick={connect} disabled={!ready && !error}>Connect Google Drive</Button>}
      {!busy && <Button look="w q" onClick={onSample}>Use made-up data</Button>}
    </div></main>
  );
}
