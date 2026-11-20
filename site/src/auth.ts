// Authentication against Firebase Auth over plain REST — no firebase JS SDK.
//
// Why REST: the whole point of this site is staying light. The Auth REST
// endpoints do exactly what `signInWithEmailAndPassword` does
// (lib/services/auth_service.dart:175) for a few KB of fetch code.
//
// Security scope, stated once: this site only READS `users/{uid}` (which
// firestore.rules section 1 grants to the owner). It never writes the profile.
// In particular it never touches `primaryDeviceFingerprint` — the desktop app
// bans on fingerprint mismatch (lib/services/auth_service.dart:146), and a
// browser cannot reproduce the machine's fingerprint anyway. A web session is
// therefore invisible to the app's account-sharing detector.

import { AUTH_EMAIL_DOMAIN, FIREBASE_API_KEY, FIREBASE_PROJECT_ID } from './config';
import { decodeFields } from './firestore-values';

const IDP_URL = `https://identitytoolkit.googleapis.com/v1/accounts:signInWithPassword?key=${FIREBASE_API_KEY}`;
const REFRESH_URL = `https://securetoken.googleapis.com/v1/token?key=${FIREBASE_API_KEY}`;
const USERS_URL = `https://firestore.googleapis.com/v1/projects/${FIREBASE_PROJECT_ID}/databases/(default)/documents/users`;

const SESSION_KEY = 'studyflow_web_session_v1';

/// Refresh this many ms before the token actually expires, so a request that
/// starts with a valid-looking token cannot race it into expiry.
const REFRESH_MARGIN_MS = 60_000;

export interface Session {
  idToken: string;
  refreshToken: string;
  expiresAt: number;
  uid: string;
  username: string;
  displayName: string;
  universityId: string;
}

export class AuthError extends Error {}

let current: Session | null = loadSession();

function loadSession(): Session | null {
  try {
    const raw = localStorage.getItem(SESSION_KEY);
    if (!raw) return null;
    const parsed = JSON.parse(raw) as Session;
    return parsed.uid && parsed.refreshToken ? parsed : null;
  } catch {
    return null;
  }
}

function saveSession(session: Session): void {
  current = session;
  localStorage.setItem(SESSION_KEY, JSON.stringify(session));
}

export function session(): Session | null {
  return current;
}

export function logout(): void {
  current = null;
  localStorage.removeItem(SESSION_KEY);
}

/// Firebase Auth address for a username — MUST stay identical to
/// `AuthService.emailForUsername` (lib/services/auth_service.dart:41): the
/// address is derived offline on both sides, so any divergence here signs in
/// against an account that does not exist. Arabic usernames hash through
/// SHA-256; Web Crypto's digest is async, hence the Promise.
export async function emailForUsername(username: string): Promise<string> {
  const lower = username.trim().toLowerCase();
  let ascii = lower.replace(/[^a-z0-9._-]/g, '');
  ascii = ascii.replace(/^[._-]+/, '').replace(/[._-]+$/, '');
  ascii = ascii.replace(/\.{2,}/g, '.');
  if (ascii.length < 2) {
    const digest = await sha256Hex(lower);
    return `u${digest.slice(0, 12)}@${AUTH_EMAIL_DOMAIN}`;
  }
  return `${ascii}@${AUTH_EMAIL_DOMAIN}`;
}

async function sha256Hex(text: string): Promise<string> {
  const data = new TextEncoder().encode(text);
  const buffer = await crypto.subtle.digest('SHA-256', data);
  return Array.from(new Uint8Array(buffer))
    .map((b) => b.toString(16).padStart(2, '0'))
    .join('');
}

interface TokenResponse {
  idToken?: string;
  access_token?: string;
  refreshToken?: string;
  refresh_token?: string;
  expires_in?: string | number;
}

/// Full login: credentials → Auth token → own users document.
/// The profile read mirrors steps 3–4 of `secureLogin`, minus everything
/// device-related (fingerprint, blacklist, binding — none apply to a browser).
export async function login(username: string, password: string): Promise<Session> {
  const trimmed = username.trim();
  if (!trimmed) throw new AuthError('اسم المستخدم مطلوب');
  if (!password) throw new AuthError('كلمة المرور مطلوبة');

  const email = await emailForUsername(trimmed);
  const res = await fetch(IDP_URL, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({ email, password, returnSecureToken: true }),
  });
  const body = (await res.json().catch(() => ({}))) as {
    error?: { code?: string; message?: string };
  } & TokenResponse;

  if (!res.ok) throw new AuthError(signInMessage(body.error?.code, body.error?.message));

  const idToken = body.idToken;
  const refreshToken = body.refreshToken;
  if (!idToken || !refreshToken) {
    throw new AuthError('تعذّر تسجيل الدخول: استجابة غير متوقعة من خادم المصادقة.');
  }

  const profile = await fetchProfile(idToken);

  const sessionValue: Session = {
    idToken,
    refreshToken,
    expiresAt: Date.now() + Number(body.expires_in ?? 3600) * 1000,
    uid: profile.uid,
    username: profile.username,
    displayName: profile.displayName,
    universityId: profile.universityId,
  };
  saveSession(sessionValue);
  return sessionValue;
}

function signInMessage(code?: string, detail?: string): string {
  switch (code) {
    case 'INVALID_EMAIL':
    case 'EMAIL_NOT_FOUND':
    case 'INVALID_PASSWORD':
    case 'INVALID_LOGIN_CREDENTIALS':
      return 'اسم المستخدم أو كلمة المرور غير صحيحة.';
    case 'USER_DISABLED':
      return 'هذا الحساب معطّل. راجع مدير النظام.';
    case 'TOO_MANY_ATTEMPTS_TRY_LATER':
      return 'محاولات كثيرة متتالية. انتظر قليلاً ثم حاول مجدداً.';
    default:
      return detail
        ? `تعذّر تسجيل الدخول: ${detail}`
        : 'تعذّر الاتصال بخادم المصادقة. تحقق من الاتصال.';
  }
}

interface Profile {
  uid: string;
  username: string;
  displayName: string;
  universityId: string;
}

/// Reads own users/{uid} — granted by firestore.rules section 1 (read your own
/// document). Mirrors the app's ban and provision checks: an Auth account with
/// no profile, or a banned one, stops here with the app's own wording.
async function fetchProfile(idToken: string): Promise<Profile> {
  const uid = decodeUid(idToken);
  const res = await fetch(`${USERS_URL}/${uid}`, {
    headers: { Authorization: `Bearer ${idToken}` },
  });

  if (res.status === 404) {
    throw new AuthError('هذا الحساب غير مسجل، يرجى مراجعة المطور');
  }
  if (!res.ok) {
    throw new AuthError('تعذّر قراءة ملف المستخدم. حاول مجدداً لاحقاً.');
  }

  const doc = (await res.json()) as {
    fields?: Record<string, Record<string, unknown>>;
  };
  const fields = decodeFields(doc.fields ?? {});

  if (fields.isBanned === true) {
    const reason =
      typeof fields.banReason === 'string' && fields.banReason
        ? fields.banReason
        : 'مشاركة الحساب مع جهاز آخر';
    throw new AuthError(`تم حظر حسابك بسبب: ${reason}`);
  }

  const universityId = String(fields.universityId ?? '');
  if (!universityId) {
    throw new AuthError('حسابك غير مرتبط بأي جامعة — لا يمكن فتح المكتبة.');
  }

  return {
    uid,
    username: String(fields.username ?? ''),
    displayName: String(fields.displayName ?? fields.username ?? ''),
    universityId,
  };
}

/// The uid is a claim inside the signed ID token — reading it there instead
/// of trusting a response field is the web analogue of taking it "from the
/// verified credential rather than from what was typed"
/// (lib/services/auth_service.dart:97).
function decodeUid(idToken: string): string {
  try {
    const payload = idToken.split('.')[1] ?? '';
    const json = atob(payload.replace(/-/g, '+').replace(/_/g, '/'));
    const claims = JSON.parse(json) as { user_id?: string; sub?: string };
    const uid = claims.user_id ?? claims.sub ?? '';
    if (!uid) throw new Error('missing uid');
    return uid;
  } catch {
    throw new AuthError('تعذّر تحديد هوية الحساب من رمز الجلسة.');
  }
}

let refreshInFlight: Promise<string | null> | null = null;

/// A valid ID token, refreshing shortly before expiry. Null means the session
/// is gone and the caller should send the user to login.
export async function ensureFreshToken(): Promise<string | null> {
  const active = current;
  if (!active) return null;
  if (active.expiresAt - Date.now() > REFRESH_MARGIN_MS) {
    return active.idToken;
  }
  refreshInFlight ??= refreshSession().finally(() => {
    refreshInFlight = null;
  });
  return refreshInFlight;
}

async function refreshSession(): Promise<string | null> {
  const active = current;
  if (!active) return null;

  const res = await fetch(REFRESH_URL, {
    method: 'POST',
    headers: { 'Content-Type': 'application/x-www-form-urlencoded' },
    body: new URLSearchParams({
      grant_type: 'refresh_token',
      refresh_token: active.refreshToken,
    }),
  }).catch(() => null);

  const body = (await res?.json().catch(() => null)) as
    | (TokenResponse & { error?: { message?: string } })
    | null;

  const idToken = body?.idToken ?? body?.access_token;
  const refreshToken = body?.refreshToken ?? body?.refresh_token;
  if (!res?.ok || !idToken || !refreshToken) {
    // Refresh refused (revoked/disabled) — the session is over; do not loop.
    logout();
    return null;
  }

  saveSession({
    ...active,
    idToken,
    refreshToken,
    expiresAt: Date.now() + Number(body?.expires_in ?? 3600) * 1000,
  });
  return idToken;
}
