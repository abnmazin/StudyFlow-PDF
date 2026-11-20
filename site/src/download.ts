// One download pipeline shared by the folder list and the viewer.
//
// The bucket is public (supabase_setup.sql:11), so a bare GET is the whole
// authorisation — the same way UniversityService downloads with getPublicUrl()
// (lib/services/university_service.dart:757).

import { publicPdfUrl } from './config';

export async function downloadStoredPdf(name: string, storagePath: string): Promise<void> {
  const url = publicPdfUrl(storagePath);
  try {
    const response = await fetch(url);
    if (!response.ok) throw new Error(String(response.status));
    const blob = await response.blob();
    const href = URL.createObjectURL(blob);
    const link = document.createElement('a');
    link.href = href;
    link.download = name.toLowerCase().endsWith('.pdf') ? name : `${name}.pdf`;
    link.click();
    URL.revokeObjectURL(href);
  } catch {
    // Cross-origin `download` is not honoured everywhere; opening the public
    // URL serves the same file the viewer renders.
    window.open(url, '_blank', 'noopener');
  }
}
