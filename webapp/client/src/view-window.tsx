// Makes or changes one of the person's own views.
import { useState } from 'react';
import { useInMain, useNow } from './screens';
import { useStore } from './store';
import { Button, Field, Icon, Modal, Money } from './ui';
import { account, walletsOf } from './views';

export function ViewWindow({ id, accounts }: { id?: string; accounts?: string[] }) {
  const s = useStore(), now = useNow(), inMain = useInMain(), old = s.views.find((v) => v.id === id) ?? null;
  const [name, setName] = useState(old?.name ?? ''), [on, setOn] = useState<ReadonlySet<string>>(() => new Set(old ? walletsOf(s.data, old).map(account) : accounts)), [tried, setTried] = useState(false);
  const turn = (a: string) => setOn((o) => { const n = new Set(o); if (!n.delete(a)) n.add(a); return n; });
  const chosen = s.data.wallets.filter((w) => on.has(account(w))), worth = chosen.map((w) => inMain(now(w.id), w.currency)), about = chosen.some((w) => w.currency !== s.main.currency);
  const save = () => { setTried(true); if (!name.trim() || !chosen.length) return; s.saveView(old, name, on); s.close(); };
  return <Modal title={old ? 'Edit view' : 'New view'} sub="The same dashboard, with only these wallets added up." width={440} onClose={s.close} onSubmit={save} foot={<>{old && <><Button look="sm r" icon="trash-2" onClick={() => { s.deleteView(old); s.close(); }}>Delete</Button><span className="sp" /></>}<Button look="sm q" onClick={s.close}>Cancel</Button><Button look="sm" submit>{old ? 'Save' : 'Create view'}</Button></>}>
    <Field label="Name" error={tried && !name.trim() ? 'Write a name' : ''}>{(p) => <input {...p} value={name} maxLength={40} autoComplete="off" placeholder="Daily banks" onChange={(e) => setName(e.target.value)} />}</Field>
    <div className="fld"><span>Wallets in this view</span><div role="group" aria-label="Wallets in this view">{s.data.wallets.map((w) => { const a = account(w), yes = on.has(a); return <button key={w.id} type="button" role="checkbox" aria-checked={yes} className="li vt" onClick={() => turn(a)}><span className={`ck ${yes ? 'on' : ''}`}>{yes && <Icon n="check" s={13} w={3} />}</span><span className="tx"><b>{w.name}</b></span><Money c={now(w.id)} cur={w.currency} sign /></button>; })}</div></div>
    {tried && !chosen.length && <p className="err" role="alert">Choose at least one wallet.</p>}
    <div className="row b" aria-live="polite"><span className="sp">{chosen.length} {chosen.length === 1 ? 'wallet' : 'wallets together'}</span><span>{about && '≈ '}<Money c={worth.reduce((a: number, x) => a + (x ?? 0), 0)} sign /></span></div>
    <p className="xs mut">Your wallets and cards stay as they are. {s.skipShared ? 'Your phones will show this view too, after their next update.' : 'In a family group this view stays on this computer.'}</p>
  </Modal>;
}
