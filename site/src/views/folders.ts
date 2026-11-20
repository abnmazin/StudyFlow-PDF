// The library home: every folder of the signed-in user's university.

import { AuthError, session } from '../auth';
import { listFolders } from '../firestore';
import { esc } from '../format';
import { icons } from '../icons';
import {
  bindNavbar,
  emptyBlock,
  errorBlock,
  navbar,
  skeletonCards,
} from './shell';

export async function renderFolders(root: HTMLElement): Promise<void> {
  const active = session();
  if (!active) return; // router guards this; belt and braces

  root.innerHTML = `
    ${navbar()}
    <main class="page">
      <div class="page-head">
        <h1>المكتبة الجامعية</h1>
        <p class="page-sub">مجلدات ${esc(active.displayName || active.username)}</p>
      </div>
      <div id="folders-region" class="folder-grid" aria-busy="true">
        ${skeletonCards(6)}
      </div>
    </main>`;
  bindNavbar(root);

  await loadFolders(root, active.universityId);
}

async function loadFolders(root: HTMLElement, universityId: string): Promise<void> {
  const region = root.querySelector<HTMLElement>('#folders-region');
  if (!region) return;

  region.setAttribute('aria-busy', 'true');
  try {
    const folders = await listFolders(universityId);
    region.setAttribute('aria-busy', 'false');

    if (folders.length === 0) {
      region.classList.remove('folder-grid');
      region.innerHTML = emptyBlock('لا توجد مجلدات في مكتبتك بعد.');
      return;
    }

    region.classList.add('folder-grid');
    region.innerHTML = folders
      .map(
        (folder) => `
        <a class="card folder-card" href="#/folder/${encodeURIComponent(folder.id)}">
          <span class="card-icon">${icons.folder}</span>
          <span class="card-title">${esc(folder.name)}</span>
          <span class="card-cta">فتح المجلد ${icons.chevronLeft}</span>
        </a>`,
      )
      .join('');
  } catch (error) {
    region.setAttribute('aria-busy', 'false');
    region.classList.remove('folder-grid');
    region.innerHTML = errorBlock(messageOf(error), 'إعادة المحاولة');
    region.querySelector('[data-retry]')?.addEventListener('click', () => {
      void loadFolders(root, universityId);
    });
  }
}

function messageOf(error: unknown): string {
  if (error instanceof AuthError || error instanceof Error) return error.message;
  return 'تعذّر تحميل المجلدات.';
}
