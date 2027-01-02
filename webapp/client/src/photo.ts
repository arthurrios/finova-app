// This person's own photo. It stays in this browser, as it stays on a phone, and the people of a family group get a small
// copy on this person's own row (GroupMemberPhotos on the phones, the same size and rules).
import type { Row } from './drive';

const SIDE = 192, MOST = 96 * 1024, DAY = 86400;
export interface Kept { getItem(k: string): string | null; setItem(k: string, v: string): void }
const own = (me: string) => `nituva-photo-${me}`, sent = (me: string, group: string) => `${own(me)}-${group}`;
const safe = <T>(work: () => T, none: T): T => { try { return work(); } catch { return none; } };

/** Base64 of the JPEG. '': taken away. undefined: never chosen here. */
export const photoOf = (me: string, kept: Kept = localStorage): string | undefined => safe(() => kept.getItem(own(me)) ?? undefined, undefined);
export const keepPhoto = (me: string, text: string, kept: Kept = localStorage) => safe(() => kept.setItem(own(me), text), undefined);

/** The middle square of a picture, small, with nothing of the original file's own notes (place, camera). */
export async function square(file: Blob): Promise<string> {
  const picture = await createImageBitmap(file), edge = Math.min(picture.width, picture.height), at = document.createElement('canvas').getContext('2d')!;
  at.canvas.width = at.canvas.height = SIDE;
  at.fillStyle = '#fff'; at.fillRect(0, 0, SIDE, SIDE); at.imageSmoothingQuality = 'high';
  at.drawImage(picture, (picture.width - edge) / 2, (picture.height - edge) / 2, edge, edge, 0, 0, SIDE, SIDE);
  picture.close();
  for (const quality of [0.7, 0.5, 0.3]) { const text = at.canvas.toDataURL('image/jpeg', quality).split(',')[1]; if (text && text.length <= MOST) return text; }
  throw new Error('large');
}

/** What this person's row in an open group should get now. undefined: nothing. `chosen`: the person chose it just now.
 *  A browser with an old photo never replaces a newer one from a phone. */
export function toSend(me: string, group: string, row: Row | undefined, now: number, chosen = false, kept: Kept = localStorage): string | null | undefined {
  const photo = photoOf(me, kept);
  if (photo === undefined || !row) return undefined;
  const mark = photo ? `${photo.length}.${photo.slice(-24)}` : '', current = typeof row.photo === 'string' ? row.photo : '', state = safe(() => kept.getItem(sent(me, group)), null), [last, at] = (state ?? '|0').split('|');
  const note = () => safe(() => kept.setItem(sent(me, group), `${mark}|${now}`), undefined);
  if (!chosen) {
    if (state == null && current) { note(); return undefined; }
    // Gone from the row although it was sent: an older app erased it. Once a day it goes again.
    if (state != null && last === mark && (current || !mark || now - Number(at) < DAY)) return undefined;
  }
  note();
  return photo === current ? undefined : photo || (current ? null : undefined);
}
