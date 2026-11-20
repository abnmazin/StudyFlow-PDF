// Small rendering helpers shared by the views.

/// HTML-escapes data that came from Firestore before it touches innerHTML.
/// Folder and file names are admin-authored, but a name is still arbitrary
/// text and `<` in a filename would otherwise end up parsed as markup.
export function esc(value: string): string {
  return value
    .replace(/&/g, '&amp;')
    .replace(/</g, '&lt;')
    .replace(/>/g, '&gt;')
    .replace(/"/g, '&quot;')
    .replace(/'/g, '&#39;');
}

/// Byte size with Arabic unit words — the same idea as
/// UniversityService._formatBytes (lib/services/university_service.dart:780),
/// kept independent because that method is private to Dart.
export function formatBytes(bytes: number): string {
  if (!Number.isFinite(bytes) || bytes <= 0) return '0 ك.ب';
  const units = ['بايت', 'ك.ب', 'م.ب', 'ج.ب'];
  let value = bytes;
  let unit = 0;
  while (value >= 1024 && unit < units.length - 1) {
    value /= 1024;
    unit += 1;
  }
  const shown = value >= 10 || Number.isInteger(value) ? Math.round(value) : value.toFixed(1);
  return `${shown} ${units[unit]}`;
}

export function formatPages(totalPages: number | null): string {
  if (!totalPages || totalPages <= 0) return '';
  return totalPages === 1 ? 'صفحة واحدة' : `${totalPages} صفحة`;
}
