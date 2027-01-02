// The person's categories: names, icons, colors, order and what is hidden. And tags, which group them for the budget card.
import { useMemo, useState, type ReactNode } from 'react';
import { byItself, fold, isOwn, isUsed, MAX_NAME, nextTint, PALETTE, putTag, staysShown, wrongName } from './categories';
import { tr, trx } from './i18n';
import groups from './icon-groups.json';
import type { Category, Tag } from './model';
import { catIcon, look, useTagOf } from './parts';
import { pickable } from './sample';
import { useStore } from './store';
import { Box, Button, Empty, Field, Icon, IconButton, Modal, Panel, cash } from './ui';

const TITLES: Record<string, string> = { food: tr('Food & drink'), shopping: tr('Shopping'), home: tr('Home#house'), bills: tr('Bills & services'), transport: tr('Transport'), travel: tr('Travel'), health: tr('Health'), fitness: tr('Sports & fitness'), care: tr('Personal care#icons'), pets: tr('Pets'), kids: tr('Kids & family'), education: tr('Education'), work: tr('Work'), money: tr('Money'), fun: tr('Fun'), other: tr('Other') };
const TONES = [tr('Sky blue'), tr('Orange'), tr('Teal'), tr('Rose'), tr('Lime'), tr('Indigo'), tr('Green'), tr('Violet')];
const Colors = ({ value, onChange, none }: { value?: number; onChange: (v?: number) => void; none?: boolean }) => (
  <div className="fld"><span>{tr('Color')}</span><div className="row g8 wrap">{[...(none ? [undefined] : []), ...PALETTE.keys()].map((i) => <button key={i ?? 'none'} type="button" aria-label={i == null ? tr('Magenta (default)') : TONES[i]} title={i == null ? tr('Magenta (default)') : TONES[i]} aria-pressed={i === value} onClick={() => onChange(i)} className="dotb" style={{ background: i == null ? 'var(--mag)' : PALETTE[i] }} />)}</div></div>
);

export function Categories() {
  const s = useStore(), all = s.categories.filter((c) => c.order < 9999), shown = all.filter((c) => !c.hidden), hidden = all.filter((c) => c.hidden);
  const row = (c: Category, end: ReactNode) => <div className="li" key={c.key}><Box {...look(c.name)} off={c.hidden} /><span className="tx"><b>{c.name}</b><span className="xs mut">{isOwn(c) ? tr('Made by you') : byItself(c) ? tr('Nituva uses it by itself') : fold(c.name) !== fold(c.base!) ? tr('Default: {0}', c.base) : ''}</span></span>{s.can && !s.mine && end}</div>;
  return <div className="col g20" style={{ maxWidth: 720 }}>
    <Panel title={tr('Shown')} n={shown.length}>{shown.map((c, at) => row(c, <span className="row" style={{ gap: 0 }}><IconButton small n="chevron-up" label={tr('Move {0} up', c.name)} disabled={!at} onClick={() => s.moveCategory(c, shown, -1)} /><IconButton small n="chevron-down" label={tr('Move {0} down', c.name)} disabled={at === shown.length - 1} onClick={() => s.moveCategory(c, shown, 1)} /><IconButton small n="pencil" label={tr('Edit {0}', c.name)} onClick={() => s.open({ kind: 'category', id: c.key })} /></span>))}</Panel>
    {hidden.length > 0 && <Panel title={tr('Hidden')} n={hidden.length}>{hidden.map((c) => row(c, <span className="row g8"><Button look="sm q" onClick={() => s.hideCategory(c, false)}>{tr('Show')}</Button><IconButton small n="pencil" label={tr('Edit {0}', c.name)} onClick={() => s.open({ kind: 'category', id: c.key })} /></span>))}</Panel>}
    <p className="xs mut">{tr('A hidden category is not offered any more. What is already in it stays, and your totals stay the same.')}</p>
  </div>;
}

export function CategoryWindow({ id }: { id?: string }) {
  const s = useStore(), old = s.categories.find((c) => c.key === id), used = !!old && isUsed(s.data, old.name);
  const [name, setName] = useState(old?.name ?? ''), [icon, setIcon] = useState(old?.icon ?? 'Tag'), [tint, setTint] = useState(old?.tint), [find, setFind] = useState(''), [tried, setTried] = useState(false), [asking, setAsking] = useState(false);
  const wrong = wrongName(s.categories, name, old), words = { empty: tr('Enter a name.'), twice: tr('You already have a category with this name.'), hidden: tr('A hidden category has this name.'), many: tr('You can have up to 100 categories of your own.') };
  const found = useMemo(() => { const q = fold(find); return (groups as [string, [string, string][]][]).map(([g, list]) => [g, q && !fold(TITLES[g]).includes(q) ? list.filter(([, k]) => q.split(/\s+/).every((w) => fold(k).includes(w))) : list] as const).filter(([, l]) => l.length); }, [find]);
  const save = () => { setTried(true); if (wrong) return; s.saveCategory({ name, icon, tint }, old); s.close(); };
  return (
    <Modal title={old ? tr('Edit category') : tr('New category')} onClose={s.close} onSubmit={save} foot={<>{old && !old.hidden && !staysShown(old) && <Button look="sm q" icon="eye-off" onClick={() => { s.hideCategory(old, true); s.close(); }}>{tr('Hide')}</Button>}{old && isOwn(old) && !used && <Button look="sm r" icon="trash-2" onClick={() => setAsking(true)}>{tr('Delete')}</Button>}<span className="sp" /><Button look="sm q" onClick={s.close}>{tr('Cancel')}</Button><Button look="sm" submit>{tr('Save')}</Button></>}>
      <div className="row" style={{ alignItems: 'flex-start' }}><span style={{ marginTop: 26 }}><Box big n={icon} tint={tint} /></span><Field label={tr('Name')} error={tried && wrong ? words[wrong.why] : ''}>{(p) => <input {...p} maxLength={MAX_NAME} value={name} placeholder={old?.base ?? ''} onChange={(e) => setName(e.target.value)} autoComplete="off" />}</Field></div>
      {tried && wrong?.why === 'hidden' && <Button look="sm o" icon="eye" onClick={() => { s.hideCategory(wrong.other!, false); s.close(); }}>{tr('Show it again')}</Button>}
      {old?.base && fold(name) !== fold(old.base) && <p className="xs mut">{tr('Default name: {0}. Leave it empty to go back to it.', old.base)}</p>}
      <Colors none value={tint} onChange={setTint} />
      <div className="fld"><span>{tr('Icon')}</span><div className="in"><Icon n="search" s={18} /><input type="search" aria-label={tr('Search icons')} placeholder={tr('Search icons')} value={find} onChange={(e) => setFind(e.target.value)} onKeyDown={(e) => { if (e.key === 'Enter') e.preventDefault(); }} /></div></div>
      <div className="icg" role="group" aria-label={tr('Icon')}>{found.length ? found.map(([g, list]) => <div key={g}><p className="xs mut b">{TITLES[g]}</p><div>{list.map(([n, k]) => <button key={n} type="button" aria-label={k.split(' ')[0]} title={k.split(' ')[0]} aria-pressed={n === icon} onClick={() => setIcon(n)}><Icon n={n} s={20} /></button>)}</div></div>) : <Empty>{tr('No icons found')}</Empty>}</div>
      {old && isOwn(old) && used && !old.hidden && <p className="xs mut">{tr('It has transactions or budgets, so it can be hidden but not deleted.')}</p>}
      {asking && old && <div className="bn lines a" role="alert" ref={(e) => e?.scrollIntoView({ block: 'end' })} style={{ flex: 'none' }}><span className="am"><Icon n="info" /></span><span className="sp"><b>{trx('Delete {0}?', old.name)}</b><span className="mut" style={{ display: 'block' }}>{tr('Nothing uses this category.')}</span><span className="row g8" style={{ marginTop: 10 }}><Button look="sm r" onClick={() => { s.close(); s.deleteCategory(old); }}>{tr('Delete category')}</Button><Button look="sm q" onClick={() => setAsking(false)}>{tr('Cancel')}</Button></span></span></div>}
    </Modal>
  );
}

export function Tags() {
  const s = useStore(), tags = s.data.tags, [id, setId] = useState(''), tag = tags.find((t) => t.id === id) ?? tags[0], tagOf = useTagOf();
  const sum = (cats: string[]) => s.plan.allocations.filter((a) => cats.includes(a.cat)).reduce((x, a) => x + a.planned, 0);
  const toggle = (c: string) => s.setTags(tr('Saved'), putTag(tags, { ...tag, cats: tag.cats.includes(c) ? tag.cats.filter((x) => x !== c) : [...tag.cats, c] }));
  const move = (at: number, by: number) => { const next = [...tags]; [next[at], next[at + by]] = [next[at + by], next[at]]; s.setTags(tr('Saved'), next); };
  const group = s.real?.place.kind === 'group', note = s.real && <p className="xs mut">{group ? tr('In a family group, your tags stay in this browser.') : tr('Your phones do not show these tags yet, and tags made on a phone do not come here yet.')}</p>;
  const add = s.can && <Button look="sm o" icon="plus" onClick={() => s.open({ kind: 'tag' })}>{tr('New tag')}</Button>;
  if (!tag) return <div className="col g20" style={{ maxWidth: 560 }}><div className="card pad col g16"><Empty>{tr('No tags yet. Create one to group your categories.')}</Empty><div style={{ alignSelf: 'center' }}>{add}</div></div>{note}</div>;
  return <div className="cols ml"><div className="col g16"><div className="card">{tags.map((t, at) => <div key={t.id} className="li" style={t.id === tag.id ? { background: 'var(--lowmag)' } : undefined}><button type="button" className="row sp" style={{ textAlign: 'left', minWidth: 0 }} aria-pressed={t.id === tag.id} onClick={() => setId(t.id)}><span className="dot" style={{ background: t.color }} /><span className="tx"><b>{t.name}</b><span className="xs mut">{t.cats.length === 1 ? tr('1 category') : t.cats.length ? trx('{0} categories', t.cats.length) : tr('No categories yet')} · <span className="v n">{cash(sum(t.cats))}</span></span></span></button>{s.can && <span className="row" style={{ gap: 0 }}>{tags.length > 1 && <><IconButton small n="chevron-up" label={tr('Move {0} up', t.name)} disabled={!at} onClick={() => move(at, -1)} /><IconButton small n="chevron-down" label={tr('Move {0} down', t.name)} disabled={at === tags.length - 1} onClick={() => move(at, 1)} /></>}<IconButton small n="pencil" label={tr('Edit {0}', t.name)} onClick={() => s.open({ kind: 'tag', id: t.id })} /></span>}</div>)}</div>{add && <div>{add}</div>}{note}</div>
    <Panel title={tr('What is in {0}', tag.name)}><div style={{ display: 'grid', gridTemplateColumns: 'repeat(auto-fill,minmax(200px,1fr))', gap: 8, padding: 20 }}>{pickable().map((c) => { const on = tag.cats.includes(c), other = tagOf(c); return <button key={c} type="button" role="checkbox" aria-checked={on} disabled={!s.can} className={`opt ${on ? 'on' : ''}`} style={{ padding: '10px 12px' }} onClick={() => toggle(c)}><span className={`ck ${on ? 'on' : ''}`}>{on && <Icon n="check" s={13} w={3} />}</span><span className="ic"><Icon n={catIcon(c)} s={18} /></span><span>{c}{!on && other.id && <span className="xs mut" style={{ display: 'block' }}>{trx('In {0}', other.name)}</span>}</span></button>; })}</div></Panel></div>;
}

export function TagWindow({ id }: { id?: string }) {
  const s = useStore(), tags = s.data.tags, old = tags.find((t) => t.id === id);
  const [name, setName] = useState(old?.name ?? ''), [tint, setTint] = useState(old ? old.tint ?? PALETTE.indexOf(old.color) : nextTint(tags)), [tried, setTried] = useState(false), [asking, setAsking] = useState(false);
  const save = () => { setTried(true); if (!name.trim()) return; const t: Tag = { ...(old ?? { id: crypto.randomUUID().toUpperCase(), cats: [] }), name: name.trim(), tint, color: PALETTE[tint] }; s.setTags(old ? tr('Saved') : tr('{0} was added', t.name), putTag(tags, t)); s.close(); };
  return (
    <Modal width={440} title={old ? tr('Edit tag') : tr('New tag')} onClose={s.close} onSubmit={save} foot={<>{old && <><Button look="sm r" icon="trash-2" onClick={() => setAsking(true)}>{tr('Delete')}</Button><span className="sp" /></>}<Button look="sm q" onClick={s.close}>{tr('Cancel')}</Button><Button look="sm" submit>{tr('Save')}</Button></>}>
      <Field label={tr('Name')} error={tried && !name.trim() ? tr('Write a name') : ''}>{(p) => <input {...p} maxLength={MAX_NAME} value={name} placeholder={tr('Essentials')} onChange={(e) => setName(e.target.value)} autoComplete="off" />}</Field>
      <Colors value={tint} onChange={(v) => setTint(v!)} />
      {asking && old && <div className="bn lines a" role="alert"><span className="am"><Icon n="info" /></span><span className="sp"><b>{trx('Delete {0}?', old.name)}</b><span className="mut" style={{ display: 'block' }}>{tr('Only the grouping is removed. Your allocations and transactions are untouched.')}</span><span className="row g8" style={{ marginTop: 10 }}><Button look="sm r" onClick={() => { s.close(); s.setTags(tr('{0} was deleted', old.name), tags.filter((t) => t.id !== old.id)); }}>{tr('Delete tag')}</Button><Button look="sm q" onClick={() => setAsking(false)}>{tr('Cancel')}</Button></span></span></div>}
    </Modal>
  );
}
