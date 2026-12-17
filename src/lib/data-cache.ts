import { unstable_cache } from "next/cache";
import { getAppTarget } from "@/lib/app-target";

/**
 * Item 19: data that is the same for every visitor (CMS blocks, settings,
 * colors, size chart, categories, the public product list, catalog facets)
 * is cached across requests on the STOREFRONT deployment, so public pages
 * open fast. Admin edits show on the site within SITE_REVALIDATE seconds
 * (the admin is a separate deployment, so its revalidateTag can't reach the
 * site's cache). The admin deployment and local dev never use this cache.
 * Prices stay per buyer: they are never cached here.
 */
export const SITE_REVALIDATE = 60;

class CacheMiss extends Error {}

export function siteCached<A extends unknown[], R>(
  fn: (...args: A) => Promise<R>,
  key: string,
  revalidate = SITE_REVALIDATE
): (...args: A) => Promise<R> {
  // a failed read throws inside the cache so it is NOT stored; the caller gets the direct read
  const cached = unstable_cache(fn, ["tdp-data", key], { revalidate, tags: [`tdp:${key}`] });
  return async (...args: A) => {
    if (getAppTarget() !== "site") return fn(...args);
    try {
      return await cached(...args);
    } catch {
      // a failed read is not cached: answer with a direct read
      return fn(...args);
    }
  };
}

/** Throw from a cached reader when the database answered with an error (nothing is cached). */
export function failRead(message: string): never {
  throw new CacheMiss(message);
}
