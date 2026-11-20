// Login — username + password against the same accounts the desktop app uses.

import { AuthError, emailForUsername, login } from '../auth';
import { icons } from '../icons';

export async function renderLogin(root: HTMLElement): Promise<void> {
  root.innerHTML = `
    <main class="login-wrap">
      <form class="login-card" id="login-form" novalidate>
        <div class="login-mark">${icons.book}</div>
        <h1>StudyFlow <b>PDF</b></h1>
        <p class="login-sub">المكتبة الجامعية — سجّل الدخول بحساب التطبيق</p>

        <label class="field">
          <span>اسم المستخدم</span>
          <input name="username" type="text" autocomplete="username" autofocus required />
        </label>

        <label class="field">
          <span>كلمة المرور</span>
          <input name="password" type="password" autocomplete="current-password" required />
        </label>

        <p class="form-error" id="login-error" role="alert" hidden></p>

        <button class="btn btn-primary btn-block" id="login-submit" type="submit">
          تسجيل الدخول
        </button>

        <p class="login-hint">
          نفس حسابات تطبيق سطح المكتب. لا يمكن إنشاء حساب جديد من هنا.
        </p>
      </form>
    </main>`;

  const form = root.querySelector<HTMLFormElement>('#login-form')!;
  const errorBox = root.querySelector<HTMLParagraphElement>('#login-error')!;
  const submit = root.querySelector<HTMLButtonElement>('#login-submit')!;

  form.addEventListener('submit', async (event) => {
    event.preventDefault();
    errorBox.hidden = true;

    const data = new FormData(form);
    const username = String(data.get('username') ?? '');
    const password = String(data.get('password') ?? '');

    submit.disabled = true;
    submit.textContent = 'جارٍ التحقق…';
    try {
      await login(username, password);
      // The hash change drives the router; going home lands on the folders.
      // Dispatch only when the hash did NOT move (already '#/'), otherwise the
      // natural event plus a manual one would render the folders twice.
      const previous = location.hash;
      location.hash = '#/';
      if (previous === location.hash) {
        window.dispatchEvent(new HashChangeEvent('hashchange'));
      }
    } catch (error) {
      errorBox.textContent =
        error instanceof AuthError || error instanceof Error
          ? error.message
          : 'تعذّر تسجيل الدخول.';
      errorBox.hidden = false;
      submit.disabled = false;
      submit.textContent = 'تسجيل الدخول';
    }
  });

  // Shown under the form so the reader knows which address their username
  // maps to — the derivation is the one piece of login that surprises people.
  try {
    const hint = document.createElement('p');
    hint.className = 'login-hint login-hint-quiet';
    const sample = await emailForUsername('student');
    hint.textContent = `يُحوَّل اسم المستخدم إلى عنوان داخلي على النطاق: ${sample.split('@')[1]}`;
    form.append(hint);
  } catch {
    // Hint only — never block login on it.
  }
}
