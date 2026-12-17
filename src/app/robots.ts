import type { MetadataRoute } from "next";
import { headers } from "next/headers";

/**
 * Item 20: the test address (*.vercel.app) and, while SITE_NOINDEX=1, the official
 * domain too, stay out of search engines. The Admin is never indexed.
 */
export default async function robots(): Promise<MetadataRoute.Robots> {
  const host = ((await headers()).get("host") ?? "").split(":")[0];
  if (host.endsWith(".vercel.app") || process.env.SITE_NOINDEX === "1") {
    return { rules: { userAgent: "*", disallow: "/" } };
  }
  return { rules: { userAgent: "*", allow: "/", disallow: ["/admin", "/api"] } };
}
