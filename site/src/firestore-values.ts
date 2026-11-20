// Decoding of Firestore REST `values` into plain JS.
//
// The REST API encodes every field as a tagged union object
// ({stringValue: 'x'}, {integerValue: '7'} — numbers arrive as strings),
// so this is the one place that translation happens.

export type FirestoreValue = Record<string, unknown>;

export function decodeValue(value: FirestoreValue): unknown {
  if ('stringValue' in value) return value.stringValue as string;
  if ('integerValue' in value) return Number(value.integerValue);
  if ('doubleValue' in value) return Number(value.doubleValue);
  if ('booleanValue' in value) return value.booleanValue as boolean;
  if ('nullValue' in value) return null;
  if ('timestampValue' in value) return new Date(value.timestampValue as string);
  if ('referenceValue' in value) return value.referenceValue as string;
  if ('mapValue' in value) {
    return decodeFields(
      (value.mapValue as { fields?: Record<string, FirestoreValue> }).fields ?? {},
    );
  }
  if ('arrayValue' in value) {
    const values = (value.arrayValue as { values?: FirestoreValue[] }).values ?? [];
    return values.map(decodeValue);
  }
  // bytesValue / geoPointValue / setType are not produced by this project's
  // schema; returning the raw object beats throwing mid-render.
  return value;
}

export function decodeFields(
  fields: Record<string, FirestoreValue>,
): Record<string, unknown> {
  const out: Record<string, unknown> = {};
  for (const [key, value] of Object.entries(fields)) out[key] = decodeValue(value);
  return out;
}
