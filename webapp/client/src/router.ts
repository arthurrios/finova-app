// The address bar decides the screen, so reload, back and links work as people expect.
import { useSyncExternalStore } from 'react';

const listeners = new Set<() => void>();
const tell = () => listeners.forEach((f) => f());
window.addEventListener('popstate', tell);
export const go = (path: string) => { if (path !== location.pathname) history.pushState(null, '', path); tell(); };
export const usePath = () => useSyncExternalStore((f) => { listeners.add(f); return () => listeners.delete(f); }, () => location.pathname);
