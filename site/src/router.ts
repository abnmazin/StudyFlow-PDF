// Hash-based router — no dependency, five routes, one cleanup pass.
//
// Hash routes keep the site a static bundle: no server rewrite rules, and the
// built `dist/` works from any path (see `base: './'` in vite.config.ts).

import { AuthError as AuthSessionError, logout, session } from './auth';
import { AuthError as FirestoreAuthError } from './firestore';
import { runCleanup } from './runtime';

export type ViewRenderer = (root: HTMLElement) => void | Promise<void>;

const routes: Array<{ test: RegExp; load: () => Promise<(root: HTMLElement, match: RegExpMatchArray) => void | Promise<void>> }> = [
  {
    test: /^$/,
    load: async () => (await import('./views/folders')).renderFolders,
  },
  {
    test: /^\/folder\/([^/]+)$/,
    load: async () => async (root, match) => {
      const { renderFolder } = await import('./views/folder');
      await renderFolder(root, decodeURIComponent(match[1]));
    },
  },
  {
    test: /^\/file\/([^/]+)$/,
    load: async () => async (root, match) => {
      const { renderViewer } = await import('./views/viewer');
      await renderViewer(root, decodeURIComponent(match[1]));
    },
  },
  {
    test: /^\/login$/,
    load: async () => (await import('./views/login')).renderLogin,
  },
];

export async function route(): Promise<void> {
  const root = document.getElementById('app');
  if (!root) return;

  runCleanup();

  const path = location.hash.replace(/^#/, '');

  // Session guards: no token → login; already signed in → library. The
  // replace (not assign) avoids stacking a history entry the back button
  // could then bounce between.
  if (!session() && path !== '/login') {
    location.replace('#/login');
    return;
  }
  if (session() && path === '/login') {
    location.replace('#/');
    return;
  }

  try {
    for (const entry of routes) {
      const match = path.match(entry.test);
      if (!match) continue;
      const render = await entry.load();
      await render(root, match);
      return;
    }
    // Unknown route — the library home is the only sensible fallback.
    location.replace('#/');
  } catch (error) {
    if (error instanceof AuthSessionError || error instanceof FirestoreAuthError) {
      logout();
      location.replace('#/login');
      return;
    }
    renderFatal(root, error);
  }
}

function renderFatal(root: HTMLElement, error: unknown): void {
  const message = error instanceof Error ? error.message : 'خطأ غير متوقع.';
  root.innerHTML = `
    <main class="login-wrap">
      <div class="login-card">
        <h1>تعذّر فتح الصفحة</h1>
        <p class="login-sub">${message.replace(/</g, '&lt;')}</p>
        <a class="btn btn-primary btn-block" href="#/">العودة إلى المكتبة</a>
      </div>
    </main>`;
}
