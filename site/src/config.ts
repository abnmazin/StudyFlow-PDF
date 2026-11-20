// Runtime configuration, read from site/.env (every key needs the VITE_
// prefix or Vite will not expose it to the client).
//
// The Firebase web API key is a public identifier by design — every Firebase
// web app ships it — but it stays out of git the same way the Flutter app's
// root .env does.

const env = import.meta.env;

function required(key: string): string {
  const value = (env[key] as string | undefined)?.trim();
  if (!value) {
    throw new Error(
      `متغير البيئة ${key} مفقود — انسخ site/.env.example إلى site/.env واملأه.`,
    );
  }
  return value;
}

export const FIREBASE_API_KEY = required('VITE_FIREBASE_API_KEY');
export const FIREBASE_PROJECT_ID = required('VITE_FIREBASE_PROJECT_ID');
export const SUPABASE_URL = required('VITE_SUPABASE_URL').replace(/\/+$/, '');
export const SUPABASE_BUCKET: string =
  (env.VITE_SUPABASE_BUCKET_NAME as string | undefined)?.trim() ||
  'university-pdfs';

/// Mirror of `AuthService.authEmailDomain` (lib/services/auth_service.dart:26).
/// The Flutter build reads it from a --dart-define with the same default; the
/// site hardcodes the default because there is no build pipeline to pass a
/// define through yet.
export const AUTH_EMAIL_DOMAIN = 'users.studyflow.app';

/// Public URL of a stored PDF — the exact URL the Supabase JS SDK's
/// `getPublicUrl()` produces, which is what UniversityService downloads with
/// (lib/services/university_service.dart:757). The bucket is public
/// (supabase_setup.sql:11), so no key or token is attached.
export function publicPdfUrl(storagePath: string): string {
  return `${SUPABASE_URL}/storage/v1/object/public/${SUPABASE_BUCKET}/${storagePath}`;
}
