// The app's mark (two slanted cards, from Assets.xcassets/appLogo), redrawn as a vector.
// Back card = past month, front card with the step = the month ahead.
export const MARK_BACK = '47,23 103,23 65,88 9,88';
export const MARK_FRONT = '94,55 136,55 96,120 40,120 52,95 67,95';

export function Mark({ size = 24, tone = 'light', className }: { size?: number; tone?: 'light' | 'dark'; className?: string }) {
  const back = tone === 'dark' ? '#7A2F7C' : '#D28AD0';
  return (
    <svg className={className} width={size} height={size} viewBox="0 0 144 144" aria-hidden="true">
      <polygon points={MARK_BACK} fill={back} stroke={back} strokeWidth="9" strokeLinejoin="round" />
      <polygon points={MARK_FRONT} fill="#DA4BDD" stroke="#DA4BDD" strokeWidth="9" strokeLinejoin="round" />
    </svg>
  );
}

/** The wordmark. With `tile`, the mark sits on a dark tile like the app icon, so it reads on any background. */
export function Logo({ tone = 'light', size = 26, tile }: { tone?: 'light' | 'dark'; size?: number; tile?: boolean }) {
  return (
    <span className="logo">
      {tile ? <span className="logo-tile"><Mark size={22} tone="dark" /></span> : <Mark size={size} tone={tone} />}
      <span className="logo-word">Nituva</span>
    </span>
  );
}
