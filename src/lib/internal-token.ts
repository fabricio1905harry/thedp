import { createHmac, timingSafeEqual } from "node:crypto";

/**
 * Token the Admin deployment sends to internal routes of the site deployment
 * (e.g. /api/stripe/status). Both deployments share SUPABASE_SERVICE_ROLE_KEY,
 * so the token is derived from it; the key itself never travels.
 */
export function internalToken(purpose: string): string | null {
  const key = process.env.SUPABASE_SERVICE_ROLE_KEY;
  if (!key) return null;
  return createHmac("sha256", key).update(`tdp-internal:${purpose}`).digest("hex");
}

export function isInternalRequest(request: Request, purpose: string): boolean {
  const expected = internalToken(purpose);
  const got = request.headers.get("x-tdp-internal") ?? "";
  if (!expected || got.length !== expected.length) return false;
  return timingSafeEqual(Buffer.from(got), Buffer.from(expected));
}
