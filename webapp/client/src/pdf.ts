// The words of a PDF and where they are, with Mozilla's reader. Loaded only when someone picks a PDF.
import { getDocument, GlobalWorkerOptions, Util } from 'pdfjs-dist';
import worker from 'pdfjs-dist/build/pdf.worker.min.mjs?url';
import { BankFileError, MAX_BYTES } from './bank-file';
import type { Page } from './statement';
import { wordsOf } from './words';

GlobalWorkerOptions.workerSrc = worker;
const MOST = 200;
export async function pagesOf(data: Uint8Array, password?: string): Promise<Page[]> {
  if (data.length > MAX_BYTES) throw new BankFileError('big', MAX_BYTES / 1024 / 1024);
  // The reader takes the bytes away, so it gets its own.
  const task = getDocument({ data: data.slice(), password, enableXfa: false });
  try {
    const doc = await task.promise, out: Page[] = [];
    for (let n = 1; n <= Math.min(doc.numPages, MOST); n++) {
      const page = await doc.getPage(n), view = page.getViewport({ scale: 1 }), items = (await page.getTextContent({ disableNormalization: false })).items;
      out.push({ height: view.height, words: wordsOf(items.flatMap((i) => { if (!('str' in i)) return []; const m = Util.transform(view.transform, i.transform) as number[]; return [{ t: i.str, x: m[4], y: m[5], w: i.width, size: Math.hypot(m[2], m[3]) || i.height, end: i.hasEOL }]; })) });
      page.cleanup();
    }
    return out;
  } catch (e) {
    if (e instanceof BankFileError) throw e;
    if (e instanceof Error && e.name === 'PasswordException') throw new BankFileError(password === undefined ? 'password' : 'wrong-password');
    throw new BankFileError('read');
  } finally { void task.destroy(); }
}
