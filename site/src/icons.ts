// Inline SVG icons — no icon-font or sprite dependency, so the whole set
// costs the bytes of the paths themselves. All are `currentColor` so they
// inherit the text colour of their button or row.

const OPEN = `<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">`;

export const icons = {
  folder: `${OPEN}<path d="M20 20a2 2 0 0 0 2-2V8a2 2 0 0 0-2-2h-7.9a2 2 0 0 1-1.69-.9L9.6 3.9A2 2 0 0 0 7.93 3H4a2 2 0 0 0-2 2v13a2 2 0 0 0 2 2Z"/></svg>`,

  pdf: `${OPEN}<path d="M14 2H6a2 2 0 0 0-2 2v16a2 2 0 0 0 2 2h12a2 2 0 0 0 2-2V8Z"/><path d="M14 2v6h6"/><path d="M9 15h1.5a1.5 1.5 0 0 0 0-3H9v5"/><path d="M14 15v5h1a2 2 0 0 0 2-2v-1a2 2 0 0 0-2-2Z"/></svg>`,

  video: `${OPEN}<path d="m22 8-6 4 6 4V8Z"/><rect width="14" height="12" x="2" y="6" rx="2" ry="2"/></svg>`,

  play: `${OPEN}<polygon points="6 3 20 12 6 21 6 3"/></svg>`,

  download: `${OPEN}<path d="M21 15v4a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2v-4"/><polyline points="7 10 12 15 17 10"/><line x1="12" x2="12" y1="15" y2="3"/></svg>`,

  back: `${OPEN}<path d="m9 18 6-6-6-6"/></svg>`,

  logout: `${OPEN}<path d="M9 21H5a2 2 0 0 1-2-2V5a2 2 0 0 1 2-2h4"/><polyline points="16 17 21 12 16 7"/><line x1="21" x2="9" y1="12" y2="12"/></svg>`,

  chevronLeft: `${OPEN}<path d="m15 18-6-6 6-6"/></svg>`,

  chevronRight: `${OPEN}<path d="m9 18 6-6-6-6"/></svg>`,

  zoomIn: `${OPEN}<circle cx="11" cy="11" r="8"/><line x1="21" x2="16.65" y1="21" y2="16.65"/><line x1="11" x2="11" y1="8" y2="14"/><line x1="8" x2="14" y1="11" y2="11"/></svg>`,

  zoomOut: `${OPEN}<circle cx="11" cy="11" r="8"/><line x1="21" x2="16.65" y1="21" y2="16.65"/><line x1="8" x2="14" y1="11" y2="11"/></svg>`,

  alert: `${OPEN}<path d="m21.73 18-8-14a2 2 0 0 0-3.48 0l-8 14A2 2 0 0 0 4 21h16a2 2 0 0 0 1.73-3Z"/><line x1="12" x2="12" y1="9" y2="13"/><line x1="12" x2="12.01" y1="17" y2="17"/></svg>`,

  book: `${OPEN}<path d="M4 19.5v-15A2.5 2.5 0 0 1 6.5 2H20v20H6.5a2.5 2.5 0 0 1 0-5H20"/></svg>`,

  /// "Open in the browser's own viewer" — the monitor marks the native PDF
  /// engine (PDFium in Chrome/Edge), which is the fallback when pdf.js's
  /// rendering of a particular file is hard to read.
  monitor: `${OPEN}<rect width="20" height="14" x="2" y="3" rx="2"/><line x1="8" x2="16" y1="21" y2="21"/><line x1="12" x2="12" y1="17" y2="21"/></svg>`,
} as const;
