'use client';
import { createContext, useContext, useState, type ReactNode } from 'react';
import type { Dict } from '@/lib/content';
import { formatMoney } from '@/lib/content';

const HideCtx = createContext<{ hidden: boolean; toggle: () => void }>({ hidden: false, toggle: () => {} });

export function HideProvider({ children }: { children: ReactNode }) {
  const [hidden, setHidden] = useState(false);
  return <HideCtx.Provider value={{ hidden, toggle: () => setHidden((h) => !h) }}>{children}</HideCtx.Provider>;
}

export const useHide = () => useContext(HideCtx);

/** An amount that turns into dots when values are hidden, like the app. */
export function Amount({ value, d, text }: { value?: number; d?: Dict; text?: string }) {
  const { hidden } = useHide();
  if (hidden) return <span className="masked" aria-label="hidden">●●●●●●</span>;
  return <span className="num">{text ?? formatMoney(value ?? 0, d!)}</span>;
}
