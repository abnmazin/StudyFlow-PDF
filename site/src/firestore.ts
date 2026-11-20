// Firestore over REST — the light half of the "no firebase SDK" decision.
//
// Every query here mirrors one in UniversityService so the site and the app
// see the same rows: same collections, same filters, same rules (which do the
// real access control — firestore.rules sections 3–5 require an authenticated
// user whose universityId matches the document's).

import { ensureFreshToken, logout } from './auth';
import { FIREBASE_PROJECT_ID } from './config';
import { decodeFields } from './firestore-values';
import type { Folder, LibraryFile, LibraryVideo } from './types';

const BASE = `https://firestore.googleapis.com/v1/projects/${FIREBASE_PROJECT_ID}/databases/(default)/documents`;

/// The session ended server-side (revoked token, expired beyond refresh).
/// Views catch this and send the user back to login instead of showing a
/// raw HTTP status.
export class AuthError extends Error {}

type FieldValue = Record<string, unknown>;

interface EqualFilter {
  field: string;
  value: string | boolean;
}

async function headers(): Promise<Record<string, string>> {
  const token = await ensureFreshToken();
  if (!token) throw new AuthError('انتهت الجلسة — سجّل الدخول من جديد.');
  return { Authorization: `Bearer ${token}` };
}

async function request(url: string, init?: RequestInit): Promise<unknown> {
  const auth = await headers();
  let res: Response;
  try {
    res = await fetch(url, {
      ...init,
      headers: { ...auth, 'Content-Type': 'application/json', ...init?.headers },
    });
  } catch {
    throw new Error('تعذّر الاتصال بالخادم. تحقق من اتصالك بالإنترنت.');
  }

  if (res.status === 401 || res.status === 403) {
    // The rules only refuse an authenticated read when the universityId does
    // not match — after a 401 the token itself is the likely problem.
    logout();
    throw new AuthError('انتهت الجلسة — سجّل الدخول من جديد.');
  }

  if (!res.ok) {
    throw new Error(await restErrorMessage(res));
  }
  return res.json();
}

/// Firestore's REST error body carries a human message; anything unrecognised
/// falls back to a sentence the reader can act on, never a raw status line.
async function restErrorMessage(res: Response): Promise<string> {
  const body = (await res.json().catch(() => null)) as {
    error?: { message?: string; status?: string };
  } | null;
  const message = body?.error?.message ?? '';
  if (message.includes('PERMISSION_DENIED') || body?.error?.status === 'PERMISSION_DENIED') {
    return 'صلاحيات القراءة مرفوضة لحسابك على هذا المحتوى.';
  }
  if (body?.error?.status === 'NOT_FOUND') {
    return 'المحتوى المطلوب غير موجود.';
  }
  return message
    ? `تعذّر قراءة البيانات: ${message}`
    : 'تعذّر قراءة البيانات من الخادم.';
}

/// Runs a filtered query via `:runQuery` and returns decoded documents.
///
/// Equality-only filters become a composite AND filter; the order is applied
/// server-side when requested. The Flutter equivalents live at
/// lib/services/university_service.dart:130 (folders), :415 (files).
///
/// Exported: the annotations reader needs the same `sync_sessions` query
/// (firestore.rules section 8 allows any signed-in user to read them).
export async function runQuery(
  collectionId: string,
  filters: EqualFilter[],
  orderBy?: { field: string; direction?: 'ASCENDING' | 'DESCENDING' },
): Promise<Array<{ id: string; fields: Record<string, unknown> }>> {
  const structuredQuery: Record<string, unknown> = {
    from: [{ collectionId }],
  };

  if (filters.length > 0) {
    structuredQuery.where =
      filters.length === 1
        ? fieldFilter(filters[0])
        : {
            compositeFilter: {
              op: 'AND',
              filters: filters.map(fieldFilter),
            },
          };
  }
  if (orderBy) {
    structuredQuery.orderBy = [
      {
        field: { fieldPath: orderBy.field },
        direction: orderBy.direction ?? 'ASCENDING',
      },
    ];
  }

  const rows = (await request(`${BASE}:runQuery`, {
    method: 'POST',
    body: JSON.stringify({ structuredQuery }),
  })) as Array<{ document?: { name: string; fields?: Record<string, FieldValue> } }>;

  const out: Array<{ id: string; fields: Record<string, unknown> }> = [];
  for (const row of rows) {
    if (!row.document) continue; // terminal readTime row
    out.push({
      id: row.document.name.split('/').pop() ?? '',
      fields: decodeFields(row.document.fields ?? {}),
    });
  }
  return out;
}

function fieldFilter(filter: EqualFilter): Record<string, unknown> {
  return {
    fieldFilter: {
      field: { fieldPath: filter.field },
      op: 'EQUAL',
      value:
        typeof filter.value === 'boolean'
          ? { booleanValue: filter.value }
          : { stringValue: filter.value },
    },
  };
}

/// Single document read; null when it does not exist.
///
/// `collectionId` may be a path (`sync_sessions/{code}/annotations`) — the
/// REST document URL is just this joined onto BASE, which is how the
/// annotations subcollection is addressed (firestore.rules section 9).
export async function getDocument(
  collectionId: string,
  documentId: string,
): Promise<Record<string, unknown> | null> {
  const auth = await headers();
  let res: Response;
  try {
    res = await fetch(`${BASE}/${collectionId}/${encodeURIComponent(documentId)}`, {
      headers: auth,
    });
  } catch {
    throw new Error('تعذّر الاتصال بالخادم. تحقق من اتصالك بالإنترنت.');
  }
  if (res.status === 404) return null;
  if (res.status === 401 || res.status === 403) {
    logout();
    throw new AuthError('انتهت الجلسة — سجّل الدخول من جديد.');
  }
  if (!res.ok) throw new Error(await restErrorMessage(res));
  const doc = (await res.json()) as { fields?: Record<string, FieldValue> };
  return decodeFields(doc.fields ?? {});
}

// ── Public queries, mapped onto the types the views render ──────────────────

/// lib/services/university_service.dart:130 — universityId + not deleted,
/// ordered by sortOrder.
export async function listFolders(universityId: string): Promise<Folder[]> {
  const rows = await runQuery(
    'university_folders',
    [
      { field: 'universityId', value: universityId },
      { field: 'isDeleted', value: false },
    ],
    { field: 'sortOrder' },
  );
  return rows.map((row) => ({
    id: row.id,
    name: String(row.fields.name ?? 'بدون اسم'),
    sortOrder: Number(row.fields.sortOrder ?? 0),
  }));
}

export async function getFolder(folderId: string): Promise<Folder | null> {
  const fields = await getDocument('university_folders', folderId);
  if (!fields) return null;
  return {
    id: folderId,
    name: String(fields.name ?? 'بدون اسم'),
    sortOrder: Number(fields.sortOrder ?? 0),
  };
}

/// lib/services/university_service.dart:415 — the query has no server-side
/// order; the app sorts client-side by sortOrder then upload time
/// (`_compareFiles`), so this does the same.
export async function listFiles(
  universityId: string,
  folderId: string,
): Promise<LibraryFile[]> {
  const rows = await runQuery('university_files', [
    { field: 'universityId', value: universityId },
    { field: 'folderId', value: folderId },
    { field: 'isDeleted', value: false },
  ]);
  return rows.map(toFile).sort(compareFiles);
}

export async function getFile(fileId: string): Promise<LibraryFile | null> {
  const fields = await getDocument('university_files', fileId);
  if (!fields) return null;
  return toFile({ id: fileId, fields });
}

export async function listVideos(
  universityId: string,
  folderId: string,
): Promise<LibraryVideo[]> {
  const rows = await runQuery('university_videos', [
    { field: 'universityId', value: universityId },
    { field: 'folderId', value: folderId },
    { field: 'isDeleted', value: false },
  ]);
  return rows
    .map((row) => ({
      id: row.id,
      title: String(row.fields.title ?? 'فيديو'),
      videoId: String(row.fields.videoId ?? ''),
      videoUrl: String(row.fields.videoUrl ?? ''),
      sortOrder: Number(row.fields.sortOrder ?? 0),
    }))
    .sort((a, b) => a.sortOrder - b.sortOrder);
}

function toFile(row: { id: string; fields: Record<string, unknown> }): LibraryFile {
  const uploaded = row.fields.uploadedAt;
  return {
    id: row.id,
    folderId: String(row.fields.folderId ?? ''),
    name: String(row.fields.name ?? 'ملف'),
    fileHash: String(row.fields.fileHash ?? ''),
    storagePath: String(row.fields.storagePath ?? ''),
    sizeBytes: Number(row.fields.sizeBytes ?? 0),
    totalPages: typeof row.fields.totalPages === 'number' ? row.fields.totalPages : null,
    sortOrder: Number(row.fields.sortOrder ?? 0),
    uploadedAt: uploaded instanceof Date ? uploaded : new Date(),
  };
}

/// UniversityService._compareFiles (lib/services/university_service.dart:434):
/// manual order first, upload time (oldest first) as the tiebreak so legacy
/// files that all carry sortOrder 0 keep their original display order.
function compareFiles(a: LibraryFile, b: LibraryFile): number {
  if (a.sortOrder !== b.sortOrder) return a.sortOrder - b.sortOrder;
  return a.uploadedAt.getTime() - b.uploadedAt.getTime();
}
