// Shared page chrome: the navbar every signed-in view wears, and the two
// blocks (error, empty) that stop a view from inventing its own wording.

import { session, logout } from '../auth';
import { esc } from '../format';
import { icons } from '../icons';

/// Mirrors kDashboardNavBarHeight (lib/widgets/dashboard/dashboard_palette.dart:120)
/// — the dashboard navbar, the sidebar header and the viewer toolbar all agree
/// on 64 there, so this site's navbar does too.
export const NAV_HEIGHT = 64;

export function navbar(): string {
  const active = session();
  const name = active ? (active.displayName || active.username) : '';
  return `
    <header class="navbar">
      <a class="brand" href="#/">
        <span class="brand-mark">${icons.book}</span>
        <span class="brand-text">StudyFlow <b>PDF</b></span>
      </a>
      <div class="nav-user">
        <span class="nav-name" title="${esc(name)}">${esc(name)}</span>
        <button class="btn btn-ghost" id="logout-btn" type="button">
          ${icons.logout}
          <span>خروج</span>
        </button>
      </div>
    </header>`;
}

/// Wires the navbar's logout button. Called by each view after it renders,
/// because views replace the whole #app content.
export function bindNavbar(root: ParentNode): void {
  root.querySelector('#logout-btn')?.addEventListener('click', () => {
    logout();
    location.hash = '#/login';
  });
}

export function errorBlock(message: string, retryLabel?: string): string {
  return `
    <div class="state-block" role="alert">
      <span class="state-icon danger">${icons.alert}</span>
      <p>${esc(message)}</p>
      ${retryLabel ? `<button class="btn btn-primary" data-retry type="button">${esc(retryLabel)}</button>` : ''}
    </div>`;
}

export function emptyBlock(message: string): string {
  return `
    <div class="state-block">
      <span class="state-icon">${icons.folder}</span>
      <p>${esc(message)}</p>
    </div>`;
}

export function skeletonRows(count: number): string {
  let out = '';
  for (let i = 0; i < count; i += 1) {
    out += '<div class="skeleton-row" aria-hidden="true"></div>';
  }
  return out;
}

export function skeletonCards(count: number): string {
  let out = '';
  for (let i = 0; i < count; i += 1) {
    out += '<div class="skeleton-card" aria-hidden="true"></div>';
  }
  return out;
}
