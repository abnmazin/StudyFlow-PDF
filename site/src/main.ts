// Entry point: style sheet, router, nothing else — the whole first load is
// this file, the router and the shell; pdf.js arrives only on a file route.

import './styles.css';
import { route } from './router';

window.addEventListener('hashchange', () => {
  void route();
});

// A config mistake (missing .env key) throws at import time in config.ts's
// consumers; surfacing it as a readable card beats a blank page.
void route().catch((error: unknown) => {
  const root = document.getElementById('app');
  if (!root) return;
  const message =
    error instanceof Error
      ? error.message.replace(/</g, '&lt;')
      : 'خطأ غير متوقع أثناء الإقلاع.';
  root.innerHTML = `
    <main class="login-wrap">
      <div class="login-card">
        <h1>تعذّر تشغيل الموقع</h1>
        <p class="login-sub">${message}</p>
      </div>
    </main>`;
});
