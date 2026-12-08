'use client';
import { useRef } from 'react';
import { motion, useInView, useReducedMotion, useScroll, useTransform } from 'motion/react';

const ease = [0.65, 0, 0.35, 1] as const;

/** A box in the image's own pixels; the pill shows exactly that box. */
export type Crop = { x: number; y: number; w: number; h: number; iw: number; ih: number };

/**
 * A real app screenshot in a pill frame, the way Mastercard opens its photos: the pill starts at half
 * width and opens to full width the first time it is seen, while the picture settles from a small zoom.
 * A thin outline pill sits a little behind it and drifts with scroll.
 */
export function PillReveal({ src, alt, crop, tone = 'light', className }: { src: string; alt: string; crop: Crop; tone?: 'light' | 'dark'; className?: string }) {
  const zoom = crop.iw / crop.w;
  const ref = useRef<HTMLDivElement>(null);
  const reduce = useReducedMotion();
  const seen = useInView(ref, { once: true, amount: 0.5 });
  const { scrollYProgress } = useScroll({ target: ref, offset: ['start end', 'end start'] });
  const drift = useTransform(scrollYProgress, [0, 1], reduce ? [0, 0] : [-16, 16]);
  const shut = 'inset(0% 25% 0% 25% round 999px)';
  const open = 'inset(0% 0% 0% 0% round 999px)';

  return (
    <div ref={ref} className={`pill-reveal pill-${tone} ${className ?? ''}`} style={{ aspectRatio: `${crop.w} / ${crop.h}` }}>
      <motion.span
        className="pill-outline"
        aria-hidden="true"
        style={{ x: drift }}
        initial={reduce ? false : { opacity: 0, scaleX: 0.5 }}
        animate={seen ? { opacity: 1, scaleX: 1 } : {}}
        transition={{ duration: 2, delay: 0.5, ease }}
      />
      <motion.div
        className="pill-frame"
        initial={reduce ? false : { clipPath: shut }}
        animate={seen ? { clipPath: open } : {}}
        transition={{ duration: 2, delay: 0.5, ease }}
        style={reduce ? { clipPath: open } : undefined}
      >
        <motion.img
          src={src}
          alt={alt}
          style={{
            width: `${zoom * 100}%`,
            marginLeft: `${(-crop.x / crop.iw) * zoom * 100}%`,
            marginTop: `${(-crop.y / crop.iw) * zoom * 100}%`, // % margins follow the width
            transformOrigin: `${((crop.x + crop.w / 2) / crop.iw) * 100}% ${((crop.y + crop.h / 2) / crop.ih) * 100}%`,
          }}
          initial={reduce ? false : { scale: 1.18 }}
          animate={seen ? { scale: 1 } : {}}
          transition={{ duration: 2.4, delay: 0.5, ease }}
        />
      </motion.div>
    </div>
  );
}
