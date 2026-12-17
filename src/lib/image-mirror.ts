import { createServiceRoleClient } from "@/lib/supabase/server";
import { normalizeImageUrl } from "@/lib/image-url";

const BUCKET = "tdp-images";
const MAX_BYTES = 15 * 1024 * 1024;
const EXT: Record<string, string> = { "image/jpeg": "jpg", "image/png": "png", "image/webp": "webp", "image/avif": "avif", "image/gif": "gif" };

/**
 * Item 15: approved product photos are copied from the supplier (Vesti) to the
 * TDP's own storage (public bucket "tdp-images"), so the site never depends on
 * the supplier's server. storage_path then points to the copy; the supplier
 * link stays in source_url. Runs right after approval and in the hourly job
 * (backlog). Never throws.
 */
export async function mirrorApprovedImages(opts: { imageIds?: string[]; limit?: number } = {}): Promise<{ copied: number; failed: number }> {
  let copied = 0;
  let failed = 0;
  try {
    const supabase = createServiceRoleClient();
    let query = supabase
      .from("product_images")
      .select("id, product_id, storage_path, source_url")
      .eq("review_status", "approved")
      .like("storage_path", "http%")
      .limit(opts.limit ?? 25);
    if (opts.imageIds && opts.imageIds.length > 0) query = query.in("id", opts.imageIds);
    const { data: rows } = await query;
    const ownHost = (process.env.NEXT_PUBLIC_SUPABASE_URL ?? "").replace(/^https?:\/\//, "");

    for (const row of rows ?? []) {
      const url = normalizeImageUrl(row.storage_path as string);
      if (!url || (ownHost && url.includes(ownHost))) continue;
      try {
        const res = await fetch(url, { signal: AbortSignal.timeout(20_000), redirect: "follow" });
        const type = (res.headers.get("content-type") ?? "").split(";")[0].trim().toLowerCase();
        if (!res.ok || !type.startsWith("image/")) throw new Error(`HTTP ${res.status} ${type}`);
        const bytes = new Uint8Array(await res.arrayBuffer());
        if (bytes.byteLength === 0 || bytes.byteLength > MAX_BYTES) throw new Error("size");
        const objectPath = `products/${row.product_id}/${row.id}.${EXT[type] ?? "jpg"}`;
        const { error: upError } = await supabase.storage.from(BUCKET).upload(objectPath, bytes, { contentType: type, upsert: true });
        if (upError) throw new Error(upError.message);
        const { error } = await supabase
          .from("product_images")
          .update({ storage_path: `${BUCKET}/${objectPath}`, source_url: row.source_url ?? row.storage_path })
          .eq("id", row.id)
          .eq("storage_path", row.storage_path);
        if (error) throw new Error(error.message);
        copied++;
      } catch {
        failed++;
      }
    }
  } catch {
    // best-effort: the supplier link keeps working until the next run
  }
  return { copied, failed };
}
