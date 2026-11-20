// Inside one folder: the PDF list first (the reason the folder exists), the
// folder's YouTube links second — matching FolderViewScreen's layout, where
// files are the content and videos sit after them
// (lib/widgets/university_folder_view.dart).

import { session } from '../auth';
import { downloadStoredPdf } from '../download';
import { getFolder, listFiles, listVideos } from '../firestore';
import type { LibraryFile, LibraryVideo } from '../types';
import { esc, formatBytes, formatPages } from '../format';
import { icons } from '../icons';
import {
  bindNavbar,
  emptyBlock,
  errorBlock,
  navbar,
  skeletonRows,
} from './shell';

export async function renderFolder(root: HTMLElement, folderId: string): Promise<void> {
  const active = session();
  if (!active) return;

  root.innerHTML = `
    ${navbar()}
    <main class="page">
      <div class="page-head page-head-row">
        <a class="btn btn-ghost" href="#/">${icons.back}<span>المكتبة</span></a>
        <h1 id="folder-title">…</h1>
      </div>
      <section class="section">
        <h2 class="section-title">الملفات</h2>
        <div id="files-region" class="list" aria-busy="true">${skeletonRows(5)}</div>
      </section>
      <section class="section" id="videos-section" hidden>
        <h2 class="section-title">الفيديوهات</h2>
        <div id="videos-region" class="video-grid"></div>
      </section>
    </main>`;
  bindNavbar(root);

  try {
    const [folder, files, videos] = await Promise.all([
      getFolder(folderId),
      listFiles(active.universityId, folderId),
      listVideos(active.universityId, folderId),
    ]);

    if (!folder) {
      renderFatal(root, 'هذا المجلد غير موجود أو تم حذفه.');
      return;
    }

    const title = root.querySelector('#folder-title');
    if (title) title.textContent = folder.name;

    renderFiles(root, files);
    renderVideos(root, videos);
  } catch (error) {
    renderFatal(root, messageOf(error), folderId);
  }
}

function renderFiles(root: HTMLElement, files: LibraryFile[]): void {
  const region = root.querySelector<HTMLElement>('#files-region');
  if (!region) return;
  region.setAttribute('aria-busy', 'false');

  if (files.length === 0) {
    region.classList.remove('list');
    region.innerHTML = emptyBlock('لا توجد ملفات في هذا المجلد.');
    return;
  }

  region.classList.add('list');
  region.innerHTML = files
    .map((file) => {
      const meta = [formatBytes(file.sizeBytes), formatPages(file.totalPages)]
        .filter(Boolean)
        .join(' · ');
      return `
        <div class="file-row" data-file="${esc(file.id)}">
          <a class="file-main" href="#/file/${encodeURIComponent(file.id)}">
            <span class="file-icon">${icons.pdf}</span>
            <span class="file-text">
              <span class="file-name">${esc(file.name)}</span>
              <span class="file-meta">${esc(meta)}</span>
            </span>
          </a>
          <button class="icon-btn" type="button" data-download="${esc(file.id)}"
                  title="تنزيل الملف" aria-label="تنزيل ${esc(file.name)}">
            ${icons.download}
          </button>
        </div>`;
    })
    .join('');

  // The row's download button is a plain fetch of the public URL — no SDK.
  // The file itself opens through the hash link (the in-page PDF viewer).
  region.querySelectorAll<HTMLButtonElement>('[data-download]').forEach((button) => {
    button.addEventListener('click', () => {
      const file = files.find((f) => f.id === button.dataset.download);
      if (file) void downloadStoredPdf(file.name, file.storagePath);
    });
  });
}

function renderVideos(root: HTMLElement, videos: LibraryVideo[]): void {
  const section = root.querySelector<HTMLElement>('#videos-section');
  const region = root.querySelector<HTMLElement>('#videos-region');
  if (!section || !region) return;
  if (videos.length === 0) return;

  section.hidden = false;
  region.innerHTML = videos
    .map(
      (video) => `
      <div class="video-card" data-video="${esc(video.videoId)}">
        <button class="video-thumb" type="button" aria-label="تشغيل ${esc(video.title)}">
          <img src="https://i.ytimg.com/vi/${encodeURIComponent(video.videoId)}/hqdefault.jpg"
               alt="" loading="lazy" referrerpolicy="no-referrer" />
          <span class="video-play">${icons.play}</span>
        </button>
        <p class="video-title">${esc(video.title)}</p>
      </div>`,
    )
    .join('');

  // Click swaps the thumbnail for the YouTube iframe — a visitor who never
  // opens a video never downloads a byte of the player.
  region.querySelectorAll<HTMLElement>('.video-card').forEach((card) => {
    card.querySelector('.video-thumb')?.addEventListener('click', () => {
      const videoId = card.dataset.video ?? '';
      card.innerHTML = `
        <div class="video-frame">
          <iframe src="https://www.youtube-nocookie.com/embed/${encodeURIComponent(videoId)}?autoplay=1"
                  title="مشغّل الفيديو" allow="autoplay; encrypted-media; picture-in-picture"
                  allowfullscreen referrerpolicy="no-referrer"></iframe>
        </div>`;
    });
  });
}

function renderFatal(root: HTMLElement, message: string, retryFolderId?: string): void {
  const filesRegion = root.querySelector<HTMLElement>('#files-region');
  const videosSection = root.querySelector<HTMLElement>('#videos-section');
  if (videosSection) videosSection.hidden = true;
  if (!filesRegion) return;
  filesRegion.setAttribute('aria-busy', 'false');
  filesRegion.classList.remove('list');
  filesRegion.innerHTML = errorBlock(message, 'إعادة المحاولة');
  if (retryFolderId) {
    filesRegion.querySelector('[data-retry]')?.addEventListener('click', () => {
      void renderFolder(root, retryFolderId);
    });
  }
}

function messageOf(error: unknown): string {
  if (error instanceof Error) return error.message;
  return 'تعذّر تحميل محتوى المجلد.';
}
