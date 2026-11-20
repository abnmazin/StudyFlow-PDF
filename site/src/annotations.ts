// The app's notes and drawings, shown as an overlay on the PDF.
//
// Where they live (confirmed in code, not guessed):
// - `sync_sessions/{code}/annotations/{fileHash}` — one document whose `data`
//   list mixes Highlight.toJson and PdfComment.toJson items (SyncService's
//   transactional push, lib/services/sync_service.dart:906-946).
// - A session's doc id is its 6-char code, and each session document carries
//   the `fileHash` it belongs to — so the site finds a file's sessions with
//   one equality query instead of asking the reader for a code.
// - Coordinates are in PDF points: the overlay paints with
//   `scale = pageRect.width / page.width` and stores `localPosition / scale`
//   (lib/widgets/pdf_viewer_widget_overlay.dart:170,221), and a PDF page's
//   width in points is exactly pdf.js's viewport at scale 1. The SVG
//   viewBox is therefore `0 0 ptW ptH` and no per-zoom maths is needed.
//
// Read-only: this site renders what the app wrote; it never writes back.

import { getDocument, runQuery } from './firestore';

export interface AnnotationPoint {
  dx: number;
  dy: number;
}

export interface AnnotationRect {
  L: number;
  T: number;
  R: number;
  B: number;
}

/// The subset of Highlight/PdfComment toJson this viewer draws. Fields the
/// app supports but the overlay ignores (latex, attached media) stay optional
/// and simply do not render.
export interface AnnotationItem {
  id: string;
  kind: 'highlight' | 'comment';
  page: number;
  type?: string; // HighlightType.<name>, e.g. "HighlightType.pen"
  path?: AnnotationPoint[];
  rects?: AnnotationRect[];
  color?: number; // Flutter ARGB as int
  backgroundColor?: number;
  strokeWidth?: number;
  dx?: number; // comment position (PdfComment.toJson is flat)
  dy?: number;
  content?: string;
  fontSize?: number;
  isBold?: boolean;
  showBorder?: boolean;
  borderColor?: number;
  bgColor?: number;
  createdBy?: string;
  updatedAt?: number;
}

/// All annotation items any session holds for this file, merged by id —
/// the newest `updatedAt` wins, mirroring how the app resolves the same
/// item arriving from two devices.
export async function loadAnnotationsForFile(fileHash: string): Promise<AnnotationItem[]> {
  if (!fileHash) return [];

  const sessions = await runQuery('sync_sessions', [
    { field: 'fileHash', value: fileHash },
  ]);
  if (sessions.length === 0) return [];

  const docs = await Promise.all(
    sessions.map((session) =>
      getDocument(`sync_sessions/${session.id}/annotations`, fileHash),
    ),
  );

  const byId = new Map<string, AnnotationItem>();
  for (const doc of docs) {
    const data = doc?.data;
    if (!Array.isArray(data)) continue;
    for (const raw of data) {
      if (!raw || typeof raw !== 'object') continue;
      const item = raw as unknown as AnnotationItem;
      if (!item.id || (item.kind !== 'highlight' && item.kind !== 'comment')) continue;
      const existing = byId.get(item.id);
      if (!existing || (item.updatedAt ?? 0) >= (existing.updatedAt ?? 0)) {
        byId.set(item.id, item);
      }
    }
  }
  return [...byId.values()];
}

/// Groups items by page index — the app's `page` field is the 0-based index
/// pdfrx uses, so an index past the document's end is a stale item and is
/// dropped rather than drawn on the last page.
export function groupByPage(
  items: AnnotationItem[],
  totalPages: number,
): Map<number, AnnotationItem[]> {
  const out = new Map<number, AnnotationItem[]>();
  for (const item of items) {
    if (!Number.isInteger(item.page) || item.page < 0 || item.page >= totalPages) continue;
    const bucket = out.get(item.page);
    if (bucket) bucket.push(item);
    else out.set(item.page, [item]);
  }
  return out;
}

/// Builds the overlay for one page: an SVG whose viewBox is the page in
/// PDF points, so an item stored at (300, 400) lands where the app drew it
/// at any zoom — the SVG stretches with the page box.
///
/// Style notes: colours come from the item itself (Flutter ARGB ints); the
/// alpha choices for fills and freehand highlights approximate the app's
/// look and are the part to tune by eye afterwards. Everything is
/// non-interactive (`pointer-events: none`) — the site shows notes, it does
/// not edit them.
export function buildOverlaySvg(
  items: AnnotationItem[],
  pointWidth: number,
  pointHeight: number,
): SVGSVGElement {
  const svg = document.createElementNS(SVG_NS, 'svg');
  svg.setAttribute('class', 'anno-layer');
  svg.setAttribute('viewBox', `0 0 ${pointWidth} ${pointHeight}`);
  svg.setAttribute('preserveAspectRatio', 'none');

  for (const item of items) {
    if (item.kind === 'comment') {
      const comment = buildComment(item);
      if (comment) svg.append(comment);
    } else {
      const shape = buildHighlight(item);
      if (shape) svg.append(shape);
    }
  }
  return svg;
}

function buildHighlight(item: AnnotationItem): SVGElement | null {
  const stroke = rgba(item.color ?? 0xff16a34a);
  const width = Math.max(Number(item.strokeWidth) || 2, 0.5);
  const tool = (item.type ?? '').split('.').pop() ?? 'highlight';
  const filled =
    item.backgroundColor != null ? rgba(item.backgroundColor, 0.55) : rgba(item.color ?? 0xff16a34a, 0.25);

  const nodes: SVGElement[] = [];

  // Text-selection highlights carry rectangles; the app paints those first.
  for (const rect of item.rects ?? []) {
    const node = el('rect', {
      x: String(rect.L),
      y: String(rect.T),
      width: String(Math.max(rect.R - rect.L, 0)),
      height: String(Math.max(rect.B - rect.T, 0)),
      fill: rgba(item.color ?? 0xffeab308, 0.3),
      stroke: rgba(item.color ?? 0xffeab308, 0.9),
      'stroke-width': String(Math.max(width * 0.4, 1)),
    });
    nodes.push(node);
  }

  const path = item.path ?? [];
  if (path.length === 1) {
    nodes.push(
      el('circle', {
        cx: String(path[0].dx),
        cy: String(path[0].dy),
        r: String(width / 2),
        fill: stroke,
      }),
    );
  } else if (path.length > 1) {
    const points = path.map((p) => `${p.dx},${p.dy}`).join(' ');

    if (tool === 'rectangle') {
      nodes.push(
        el('polygon', {
          points: firstFourClosed(path),
          fill: filled,
          stroke,
          'stroke-width': String(width),
          'stroke-linejoin': 'round',
        }),
      );
    } else if (tool === 'circle') {
      const box = bbox(path);
      nodes.push(
        el('ellipse', {
          cx: String(box.cx),
          cy: String(box.cy),
          rx: String(box.rx),
          ry: String(box.ry),
          fill: filled,
          stroke,
          'stroke-width': String(width),
        }),
      );
    } else if (tool === 'arrow') {
      const last = path[path.length - 1];
      const prev = path[path.length - 2];
      nodes.push(
        el('polyline', {
          points,
          fill: 'none',
          stroke,
          'stroke-width': String(width),
          'stroke-linecap': 'round',
        }),
        arrowHead(prev, last, Math.max(width * 3, 9), stroke),
      );
    } else {
      // pen: solid stroke; highlighter: translucent so the text under it
      // stays readable — the one place an alpha is chosen rather than read.
      nodes.push(
        el('polyline', {
          points,
          fill: 'none',
          stroke,
          'stroke-opacity': tool === 'highlight' ? '0.45' : '1',
          'stroke-width': String(width),
          'stroke-linecap': 'round',
          'stroke-linejoin': 'round',
        }),
      );
    }
  }

  if (nodes.length === 0) return null;
  const group = el('g', {});
  group.append(...nodes);
  return group;
}

function buildComment(item: AnnotationItem): SVGElement | null {
  const content = (item.content ?? '').trim();
  const x = Number(item.dx);
  const y = Number(item.dy);
  if (!content || !Number.isFinite(x) || !Number.isFinite(y)) return null;

  // foreignObject children are HTML, sized in viewBox units — so fontSize
  // (points, which is what the app stores) scales with the page for free.
  const fo = el('foreignObject', {
    x: String(x),
    y: String(y),
    width: '150',
    height: '240',
  });
  const box = document.createElement('div');
  box.className = 'anno-comment';
  box.style.background = rgba(item.bgColor ?? 0xfffef3c7, 1);
  box.style.color = rgba(item.color ?? 0xff000000, 1);
  box.style.borderColor = rgba(item.borderColor ?? 0xff000000, 1);
  box.style.borderWidth = item.showBorder === false ? '0' : '1px';
  box.style.fontSize = `${item.fontSize && item.fontSize > 0 ? item.fontSize : 14}px`;
  box.style.fontWeight = item.isBold ? '700' : '400';
  if (item.createdBy) box.title = item.createdBy;
  // esc(): this is HTML inside SVG — a note containing markup is text.
  box.innerHTML = escapeText(content);
  fo.append(box);
  return fo;
}

const SVG_NS = 'http://www.w3.org/2000/svg';

function el(tag: string, attrs: Record<string, string>): SVGElement {
  const node = document.createElementNS(SVG_NS, tag);
  for (const [key, value] of Object.entries(attrs)) node.setAttribute(key, value);
  return node;
}

/// Flutter colours arrive as unsigned ARGB (0xFFRRGGBB ≈ 4.29e9). Bitwise
/// ops coerce through int32, which is exactly why the shifts read correctly
/// for values above 2^31; an alpha byte of 0 is treated as opaque because a
/// colour serialized without alpha should not vanish from the page.
function rgba(value: number, defaultAlpha = 1): string {
  const v = value | 0;
  const alphaByte = (v >>> 24) & 0xff;
  const alpha = alphaByte === 0 ? defaultAlpha : alphaByte / 255;
  return `rgba(${(v >>> 16) & 0xff}, ${(v >>> 8) & 0xff}, ${v & 0xff}, ${alpha})`;
}

function bbox(points: AnnotationPoint[]): {
  cx: number;
  cy: number;
  rx: number;
  ry: number;
} {
  const xs = points.map((p) => p.dx);
  const ys = points.map((p) => p.dy);
  const minX = Math.min(...xs);
  const maxX = Math.max(...xs);
  const minY = Math.min(...ys);
  const maxY = Math.max(...ys);
  return {
    cx: (minX + maxX) / 2,
    cy: (minY + maxY) / 2,
    rx: (maxX - minX) / 2,
    ry: (maxY - minY) / 2,
  };
}

function firstFourClosed(points: AnnotationPoint[]): string {
  const picked = points.slice(0, 4);
  const all = [...picked, picked[0]];
  return all.map((p) => `${p.dx},${p.dy}`).join(' ');
}

/// A filled triangle at the arrow's tip, sized from the stroke width —
/// the app draws its head in the overlay painter; this is the same idea
/// in SVG primitives.
function arrowHead(
  from: AnnotationPoint,
  to: AnnotationPoint,
  size: number,
  fill: string,
): SVGElement {
  const angle = Math.atan2(to.dy - from.dy, to.dx - from.dx);
  const spread = Math.PI / 7;
  const p1 = {
    x: to.dx - size * Math.cos(angle - spread),
    y: to.dy - size * Math.sin(angle - spread),
  };
  const p2 = {
    x: to.dx - size * Math.cos(angle + spread),
    y: to.dy - size * Math.sin(angle + spread),
  };
  return el('polygon', {
    points: `${to.dx},${to.dy} ${p1.x},${p1.y} ${p2.x},${p2.y}`,
    fill,
  });
}

function escapeText(value: string): string {
  return value
    .replace(/&/g, '&amp;')
    .replace(/</g, '&lt;')
    .replace(/>/g, '&gt;');
}
