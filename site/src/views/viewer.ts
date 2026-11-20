// In-page PDF viewer, rendered with pdf.js.
//
// This whole module — pdf.js included — is only reached when the router sees
// a #/file/ route: `router.ts` imports it with dynamic import, so the pdfjs
// chunk (~1 MB) never enters the first paint of the library itself.
//
// Rendering policy: pages render as they approach the viewport and release
// themselves when they leave it (canvas backing store is dropped), so a
// 300-page PDF costs about a viewportful of memory, not 300 canvases.

import * as pdfjs from 'pdfjs-dist';
import type { PDFDocumentProxy, RenderTask } from 'pdfjs-dist';

import { buildOverlaySvg, groupByPage, loadAnnotationsForFile } from '../annotations';
import { downloadStoredPdf } from '../download';
import { publicPdfUrl } from '../config';
import { getFile } from '../firestore';
import { esc, formatBytes } from '../format';
import { icons } from '../icons';
import { runCleanup, setCleanup } from '../runtime';
import { bindNavbar, navbar } from './shell';

// pdf.js wants a worker URL; Vite resolves this into an emitted asset, and
// because it sits in this lazily-imported module the worker asset is lazy too.
pdfjs.GlobalWorkerOptions.workerSrc = new URL(
  'pdfjs-dist/build/pdf.worker.min.mjs',
  import.meta.url,
).toString();

const ZOOM_MIN = 0.5;
const ZOOM_MAX = 4;
const ZOOM_STEP = 1.25;
const ZOOM_CLASSES = 3; // device-pixel-ratio cap for the backing store

interface ViewerState {
  pdf: PDFDocumentProxy;
  pages: HTMLElement[];
  pageWidth: number;
  pageHeight: number;
  zoom: number;
  current: number;
  renderTokens: number[];
  tasks: Map<number, RenderTask>;
  observer: IntersectionObserver;
  tops: number[] | null;
}

export async function renderViewer(root: HTMLElement, fileId: string): Promise<void> {
  runCleanup();
  root.innerHTML = `
    ${navbar()}
    <main class="viewer">
      <div class="viewer-bar">
        <div class="viewer-bar-group viewer-title-group">
          <a class="icon-btn" href="#/" title="رجوع" aria-label="رجوع إلى المكتبة">${icons.back}</a>
          <span class="viewer-name" id="viewer-name">…</span>
        </div>
        <div class="viewer-bar-group viewer-controls">
          <button class="icon-btn" id="zoom-out" type="button" title="تصغير" aria-label="تصغير">${icons.zoomOut}</button>
          <span class="viewer-zoom" id="zoom-label">100%</span>
          <button class="icon-btn" id="zoom-in" type="button" title="تكبير" aria-label="تكبير">${icons.zoomIn}</button>
          <span class="viewer-sep" aria-hidden="true"></span>
          <button class="icon-btn" id="page-prev" type="button" title="الصفحة السابقة" aria-label="الصفحة السابقة">${icons.chevronRight}</button>
          <input class="page-input" id="page-input" type="text" inputmode="numeric" aria-label="رقم الصفحة" value="1" />
          <span class="viewer-pages" id="page-total">/ –</span>
          <button class="icon-btn" id="page-next" type="button" title="الصفحة التالية" aria-label="الصفحة التالية">${icons.chevronLeft}</button>
          <span class="viewer-sep" aria-hidden="true"></span>
          <button class="icon-btn" id="file-download" type="button" title="تنزيل الملف" aria-label="تنزيل الملف">${icons.download}</button>
          <button class="icon-btn" id="native-toggle" type="button"
                  title="فتح بالعارض الأصلي للمتصفح — للنصوص الصعبة"
                  aria-label="التبديل إلى العارض الأصلي" aria-pressed="false">${icons.monitor}</button>
        </div>
      </div>
      <div class="viewer-status" id="viewer-status" role="status">
        <p>جارٍ فتح الملف… <span id="load-percent"></span></p>
      </div>
      <div class="viewer-body" id="viewer-body">
        <div class="pages" id="pages" style="--zoom: 1"></div>
        <div class="native-view" id="native-view" hidden></div>
      </div>
    </main>`;
  bindNavbar(root);

  try {
    const file = await getFile(fileId);
    if (!file) {
      statusError(root, 'هذا الملف غير موجود أو تم حذفه.');
      return;
    }

    const nameEl = root.querySelector<HTMLElement>('#viewer-name');
    if (nameEl) {
      nameEl.textContent = file.name;
      nameEl.title = `${file.name} · ${formatBytes(file.sizeBytes)}`;
    }
    root.querySelector('#file-download')?.addEventListener('click', () => {
      void downloadStoredPdf(file.name, file.storagePath);
    });

    const url = publicPdfUrl(file.storagePath);
    if (!url || url.endsWith('/')) {
      statusError(root, 'بيانات الملف غير مكتملة (لا يوجد مسار تخزين).');
      return;
    }

    await openDocument(root, url, file.totalPages, file.fileHash);
  } catch (error) {
    statusError(root, messageOf(error), fileId);
  }
}

async function openDocument(
  root: HTMLElement,
  url: string,
  expectedPages: number | null,
  fileHash: string,
): Promise<ViewerState | null> {
  const status = root.querySelector<HTMLElement>('#viewer-status');
  const percent = root.querySelector<HTMLElement>('#load-percent');
  if (status) status.hidden = false;

  // The loading task, not just the document, is held: task.destroy() is what
  // aborts the network fetch and tears the worker down on navigation.
  // onProgress is a property of the task in pdf.js v6, not a getDocument
  // option — assigning it right after creation still catches the first byte
  // because the fetch settles asynchronously.
  //
  // standardFontDataUrl is required for fonts the file does NOT embed: this
  // project's PDFs carry non-embedded Times New Roman, and without the
  // bundled substitutes pdf.js positions those glyphs with wrong metrics —
  // text that lands apart from its own advances reads as "fragmented".
  // useSystemFonts lets Windows supply the real Times/Arial instead when
  // they are installed, which is closer to what the app's renderer does.
  const loadingTask = pdfjs.getDocument({
    url,
    standardFontDataUrl: `${import.meta.env.BASE_URL}standard_fonts/`,
    useSystemFonts: true,
  });
  loadingTask.onProgress = ({ loaded, total }: { loaded: number; total: number }) => {
    if (!percent) return;
    percent.textContent = total > 0 ? ` ${Math.round((loaded / total) * 100)}%` : '';
  };
  const pdf = await loadingTask.promise.catch((error: unknown) => {
    throw new Error(messageOf(error));
  });

  const firstPage = await pdf.getPage(1);
  const base = firstPage.getViewport({ scale: 1 });
  const totalPages = pdf.numPages;

  // The stored page count is advisory: the document itself is the truth once
  // parsed, and a mismatch would otherwise leave empty placeholder pages.
  const shownTotal = totalPages || expectedPages || 0;
  const totalEl = root.querySelector('#page-total');
  if (totalEl) totalEl.textContent = `/ ${shownTotal}`;

  const pagesEl = root.querySelector<HTMLElement>('#pages');
  if (!pagesEl) return null;
  pagesEl.style.setProperty('--page-w', `${base.width}px`);
  pagesEl.style.setProperty('--page-h', `${base.height}px`);

  const pages: HTMLElement[] = [];
  for (let i = 1; i <= totalPages; i += 1) {
    const div = document.createElement('div');
    div.className = 'pdf-page';
    div.dataset.n = String(i);
    const canvas = document.createElement('canvas');
    canvas.className = 'page-canvas';
    // A never-rendered canvas reports width 300 by spec; starting at 0 makes
    // "has pixels" a truthful test for releasePage and the zoom pass.
    canvas.width = 0;
    canvas.height = 0;
    div.append(canvas);
    pagesEl.append(div);
    pages.push(div);
  }

  if (status) status.hidden = true;

  const state: ViewerState = {
    pdf,
    pages,
    pageWidth: base.width,
    pageHeight: base.height,
    zoom: 1,
    current: 1,
    renderTokens: pages.map(() => 0),
    tasks: new Map(),
    observer: null as unknown as IntersectionObserver,
    tops: null,
  };

  // One observer drives both directions: entering renders, leaving (beyond
  // the 800px apron) releases the canvas. Pages close together therefore
  // overlap in the apron and stay painted while scrolling.
  state.observer = new IntersectionObserver(
    (entries) => {
      for (const entry of entries) {
        const index = pages.indexOf(entry.target as HTMLElement);
        if (index < 0) continue;
        if (entry.isIntersecting) {
          void renderPage(state, index);
        } else {
          releasePage(state, index);
        }
      }
    },
    { rootMargin: '800px 0px' },
  );
  pages.forEach((div) => state.observer.observe(div));

  bindControls(root, state);
  bindNativeToggle(root, url);
  // Notes and drawings load beside the document, not before it: the reader
  // sees pages immediately and the overlay lands when Firestore answers.
  // A failure here is silent — the PDF is the content, notes are the bonus.
  void attachAnnotations(state, fileHash);
  setCleanup(() => {
    state.observer.disconnect();
    for (const task of state.tasks.values()) {
      try {
        task.cancel();
      } catch {
        // Already finished — nothing to cancel.
      }
    }
    state.tasks.clear();
    void loadingTask.destroy().catch(() => undefined);
  });

  return state;
}

/// Overlays every page box with its slice of the file's annotations.
async function attachAnnotations(
  state: ViewerState,
  fileHash: string,
): Promise<void> {
  if (!fileHash || !state.pdf.numPages) return;
  try {
    const items = await loadAnnotationsForFile(fileHash);
    if (items.length === 0) return;
    const byPage = groupByPage(items, state.pdf.numPages);
    for (const [pageIndex, pageItems] of byPage) {
      const div = state.pages[pageIndex];
      if (!div) continue;
      div.querySelector('.anno-layer')?.remove(); // retry safety
      div.append(
        buildOverlaySvg(pageItems, state.pageWidth, state.pageHeight),
      );
    }
  } catch {
    // Rules deny, network gone, malformed item — the page still reads.
  }
}

/// The pdf.js view and the browser's own PDF engine side by side.
///
/// Some files render hard to read in any canvas renderer; PDFium (Chrome,
/// Edge) shapes Arabic and substitutes missing fonts with the document's
/// metrics, so one click swaps to it. The iframe loads lazily on first use —
/// never both engines on the same file at once.
function bindNativeToggle(root: HTMLElement, url: string): void {
  const button = root.querySelector<HTMLButtonElement>('#native-toggle');
  const native = root.querySelector<HTMLElement>('#native-view');
  const pages = root.querySelector<HTMLElement>('#pages');
  if (!button || !native || !pages) return;

  let showing = false;
  button.addEventListener('click', () => {
    showing = !showing;
    button.setAttribute('aria-pressed', String(showing));
    button.classList.toggle('is-on', showing);
    if (showing) {
      if (!native.querySelector('iframe')) {
        const iframe = document.createElement('iframe');
        iframe.className = 'native-frame';
        iframe.title = 'العارض الأصلي للمتصفح';
        iframe.src = url;
        native.append(iframe);
      }
      native.hidden = false;
      pages.hidden = true; // observer releases the canvases while hidden
    } else {
      native.hidden = true;
      pages.hidden = false;
    }
  });
}

/// Paints one page at the current zoom. The token pattern exists because
/// three events can race for the same page — observer entry, zoom, scroll
/// back — and only the most recent request may touch the canvas; an older
/// render finishing late would otherwise leave a stale-scale page behind.
async function renderPage(state: ViewerState, index: number): Promise<void> {
  const div = state.pages[index];
  if (!div) return;
  const token = state.renderTokens[index] + 1;
  state.renderTokens[index] = token;

  try {
    const page = await state.pdf.getPage(index + 1);
    if (state.renderTokens[index] !== token) return;

    cancelTask(state, index);

    const dpr = Math.min(window.devicePixelRatio || 1, ZOOM_CLASSES);
    const cssViewport = page.getViewport({ scale: state.zoom });
    const canvas = div.querySelector<HTMLCanvasElement>('canvas');
    if (!canvas) return;

    // A page whose size differs from page one keeps its own box — the
    // placeholder assumed uniform pages, which most PDFs honour but not all.
    div.style.width = `${Math.round(cssViewport.width)}px`;
    div.style.height = `${Math.round(cssViewport.height)}px`;

    // The overlay's viewBox is the page in points; refresh it so a mixed-size
    // document's annotations stay aligned rather than inheriting page 1's box.
    const layer = div.querySelector('.anno-layer');
    if (layer) {
      layer.setAttribute(
        'viewBox',
        `0 0 ${cssViewport.width / state.zoom} ${cssViewport.height / state.zoom}`,
      );
    }

    canvas.width = Math.max(1, Math.floor(cssViewport.width * dpr));
    canvas.height = Math.max(1, Math.floor(cssViewport.height * dpr));
    canvas.style.width = `${cssViewport.width}px`;
    canvas.style.height = `${cssViewport.height}px`;

    // pdf.js v6 takes the canvas itself; it derives the context internally,
    // so the viewer never touches `getContext` and cannot desync the two.
    const renderViewport = page.getViewport({ scale: state.zoom * dpr });
    const task = page.render({ canvas, viewport: renderViewport });
    state.tasks.set(index, task);
    await task.promise;
    state.tasks.delete(index); // finished tasks must not pin the map
    if (state.renderTokens[index] === token) state.tops = null; // height settled
  } catch (error) {
    if (isCancelled(error)) return;
    if (state.renderTokens[index] !== token) return;
    div.dataset.failed = '1';
  }
}

/// Drops a page's pixels while keeping its placeholder box, so scrolling back
/// re-renders it instead of holding every page ever visited in memory.
function releasePage(state: ViewerState, index: number): void {
  const div = state.pages[index];
  if (!div) return;
  state.renderTokens[index] += 1; // invalidate an in-flight render
  cancelTask(state, index);
  const canvas = div.querySelector<HTMLCanvasElement>('canvas');
  if (canvas && (canvas.width > 0 || canvas.height > 0)) {
    canvas.width = 0;
    canvas.height = 0;
  }
}

function cancelTask(state: ViewerState, index: number): void {
  const task = state.tasks.get(index);
  if (!task) return;
  state.tasks.delete(index);
  try {
    task.cancel();
  } catch {
    // Already finished.
  }
}

function isCancelled(error: unknown): boolean {
  return error instanceof Error && error.name === 'RenderingCancelledException';
}

function bindControls(root: HTMLElement, state: ViewerState): void {
  const zoomLabel = root.querySelector<HTMLElement>('#zoom-label');
  const pageInput = root.querySelector<HTMLInputElement>('#page-input');
  const syncZoomLabel = () => {
    if (zoomLabel) zoomLabel.textContent = `${Math.round(state.zoom * 100)}%`;
  };
  const syncPageInput = () => {
    if (pageInput && document.activeElement !== pageInput) {
      pageInput.value = String(state.current);
    }
  };

  const applyZoom = (next: number) => {
    const clamped = Math.min(ZOOM_MAX, Math.max(ZOOM_MIN, next));
    if (clamped === state.zoom) return;
    state.zoom = clamped;
    state.tops = null;
    syncZoomLabel();

    const pagesEl = root.querySelector<HTMLElement>('#pages');
    pagesEl?.style.setProperty('--zoom', String(state.zoom));
    // Page boxes are explicit pixel sizes (they may differ page to page), so
    // zoom resizes each placeholder the same way the CSS var resizes the
    // container, then repaints what is on screen and lets the observer bring
    // the rest back as they are scrolled to.
    for (let i = 0; i < state.pages.length; i += 1) {
      const div = state.pages[i];
      // Page boxes are explicit pixels (a document may mix page sizes), so
      // every placeholder is resized directly rather than through the var.
      div.style.width = `${Math.round(state.pageWidth * state.zoom)}px`;
      div.style.height = `${Math.round(state.pageHeight * state.zoom)}px`;
      const rect = div.getBoundingClientRect();
      const near = rect.bottom > -800 && rect.top < window.innerHeight + 800;
      if (near) {
        void renderPage(state, i);
      } else {
        const canvas = div.querySelector<HTMLCanvasElement>('canvas');
        if (state.tasks.has(i) || (canvas && canvas.width > 0)) releasePage(state, i);
      }
    }
    // Layout changed under the scroll position; the spy recomputes lazily.
    requestAnimationFrame(() => {
      state.tops = null;
      trackScroll();
    });
  };

  root.querySelector('#zoom-in')?.addEventListener('click', () => {
    applyZoom(state.zoom * ZOOM_STEP);
  });
  root.querySelector('#zoom-out')?.addEventListener('click', () => {
    applyZoom(state.zoom / ZOOM_STEP);
  });

  const goToPage = (n: number) => {
    const target = Math.min(state.pages.length, Math.max(1, n));
    const top = tops(state)[target - 1];
    if (top == null) return;
    window.scrollTo({ top: Math.max(0, top - 16), behavior: 'smooth' });
  };

  root.querySelector('#page-prev')?.addEventListener('click', () => {
    goToPage(state.current - 1);
  });
  root.querySelector('#page-next')?.addEventListener('click', () => {
    goToPage(state.current + 1);
  });
  pageInput?.addEventListener('change', () => {
    const n = Number.parseInt(pageInput.value, 10);
    if (Number.isFinite(n)) goToPage(n);
    else syncPageInput();
  });
  pageInput?.addEventListener('keydown', (event) => {
    if (event.key === 'Enter') {
      event.preventDefault();
      pageInput.blur();
    }
  });

  /// Page tops are cached: a scroll handler that reads offsetTop for every
  /// page on every frame is what makes a long PDF stutter. The cache drops on
  /// zoom, on resize and whenever a page settles into a new height.
  function tops(current: ViewerState): number[] {
    if (current.tops) return current.tops;
    current.tops = current.pages.map((div) => div.getBoundingClientRect().top + window.scrollY);
    return current.tops;
  }

  let spyFrame = 0;
  function trackScroll(): void {
    if (spyFrame) return;
    spyFrame = requestAnimationFrame(() => {
      spyFrame = 0;
      const positions = tops(state);
      const probe = window.scrollY + 120;
      let page = 1;
      for (let i = 0; i < positions.length; i += 1) {
        if (positions[i] <= probe) page = i + 1;
        else break;
      }
      if (page !== state.current) {
        state.current = page;
        syncPageInput();
      }
    });
  }

  const onResize = () => {
    state.tops = null;
    trackScroll();
  };
  window.addEventListener('scroll', trackScroll, { passive: true });
  window.addEventListener('resize', onResize);
  setCleanup(() => {
    window.removeEventListener('scroll', trackScroll);
    window.removeEventListener('resize', onResize);
    if (spyFrame) cancelAnimationFrame(spyFrame);
  });

  syncZoomLabel();
  syncPageInput();
  trackScroll();
}

/// Replaces the loading card with an error card. Retry re-runs the whole
/// view — the document was never opened, so there is nothing to resume.
function statusError(root: HTMLElement, message: string, retryFileId?: string): void {
  const status = root.querySelector<HTMLElement>('#viewer-status');
  if (!status) return;
  status.hidden = false;
  status.innerHTML = `
    <span class="state-icon danger">${icons.alert}</span>
    <p>${esc(message)}</p>
    <div class="status-actions">
      <a class="btn btn-ghost" href="#/">العودة إلى المكتبة</a>
      ${retryFileId ? `<button class="btn btn-primary" data-retry type="button">إعادة المحاولة</button>` : ''}
    </div>`;
  status.classList.add('viewer-status-error');
  if (retryFileId) {
    status.querySelector('[data-retry]')?.addEventListener('click', () => {
      void renderViewer(root, retryFileId);
    });
  }
}

function messageOf(error: unknown): string {
  if (error instanceof Error) {
    if (error.message.includes('Invalid PDF')) return 'الملف ليس PDF صالحًا.';
    if (error.message.includes('Missing PDF') || error.message.includes('404')) {
      return 'تعذّر جلب الملف من التخزين (الرابط غير موجود).';
    }
    if (error instanceof DOMException && error.name === 'AbortError') {
      return 'انقطع تحميل الملف. تحقق من الاتصال.';
    }
    return error.message;
  }
  return 'تعذّر فتح الملف.';
}
