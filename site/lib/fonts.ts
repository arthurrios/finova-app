import localFont from 'next/font/local';

// Lato, the app's font (Finova/Resources/Lato, SIL Open Font License)
export const lato = localFont({
  src: [
    { path: '../app/fonts/Lato-Regular.ttf', weight: '400', style: 'normal' },
    { path: '../app/fonts/Lato-Bold.ttf', weight: '700', style: 'normal' },
    { path: '../app/fonts/Lato-Black.ttf', weight: '900', style: 'normal' },
  ],
  variable: '--font-lato',
  display: 'swap',
});
