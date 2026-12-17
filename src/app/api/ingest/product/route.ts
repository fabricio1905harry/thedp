import { NextResponse } from "next/server";
import { createServiceRoleClient } from "@/lib/supabase/server";
import { applyLocks, type SyncableField } from "@/lib/product-sync";
import { isApiBlocked } from "@/lib/app-target";
import { timingSafeEqual } from "node:crypto";
import { buildTdpTitles, IMPORT_DEFAULT_STOCK, looksLikeComposition, sentenceCase } from "@/lib/import-normalize";

/** Constant-time comparison of two keys (no early exit that would leak how much of the key matched). */
function safeEqual(a: string, b: string): boolean {
  const x = Buffer.from(a);
  const y = Buffer.from(b);
  return x.length === y.length && timingSafeEqual(x, y);
}

function parseList(input: unknown): string[] {
  if (!input) return [];
  if (Array.isArray(input)) {
    return input
      .map((item) => {
        if (!item) return "";
        if (typeof item === "string") return item.trim();
        if (typeof item === "object") {
          const obj = item as Record<string, unknown>;
          const val =
            obj.url ?? obj.src ?? obj.link ?? obj.storage_path ?? obj.image ?? obj.foto ?? obj.path ?? obj.href;
          return val ? String(val).trim() : "";
        }
        return String(item).trim();
      })
      .filter(Boolean);
  }
  if (typeof input === "string") {
    const trimmed = input.trim();
    if (trimmed.startsWith("[") && trimmed.endsWith("]")) {
      try {
        const parsed = JSON.parse(trimmed);
        if (Array.isArray(parsed)) return parseList(parsed);
      } catch {
        // Fallthrough to comma split
      }
    }
    return trimmed.split(",").map((item) => item.trim()).filter(Boolean);
  }
  return [];
}

function firstDefined(body: Record<string, unknown>, keys: string[]): unknown {
  for (const key of keys) {
    if (body[key] !== undefined && body[key] !== null) return body[key];
  }
  return undefined;
}

function toNumber(value: unknown): number | undefined {
  if (value === undefined || value === null || value === "") return undefined;
  const n = Number(value);
  return Number.isFinite(n) ? n : undefined;
}

interface SourceVariantStock {
  size: string;
  color: string | null;
  stock: number;
}

function parseVariantStock(input: unknown): SourceVariantStock[] {
  if (!Array.isArray(input)) return [];
  return input
    .map((row) => {
      const r = (row ?? {}) as Record<string, unknown>;
      const size = String(r.size ?? r.tamanho ?? "").trim();
      const colorRaw = r.color ?? r.cor;
      const stock = toNumber(r.stock ?? r.estoque ?? r.qty);
      if (!size || stock === undefined) return null;
      return { size, color: colorRaw ? String(colorRaw).trim() : null, stock: Math.max(0, Math.floor(stock)) };
    })
    .filter((v): v is SourceVariantStock => v !== null);
}

/**
 * n8n automated ingestion endpoint (supplier sync).
 *
 * Sync rules:
 * - Only fields present in the payload are written, and never the ones the
 *   TDP edited by hand (products.locked_fields). The full supplier payload
 *   is kept in products.source_snapshot for "Reset to source".
 * - New products always land as DRAFT (Products to Review); an existing
 *   product's status is never changed by a sync.
 * - Images are only appended to products.images; the DB trigger adds new
 *   photos as PENDING REVIEW and never deletes, re-imports rejected ones or
 *   touches the approved gallery/cover (migration 0024).
 * - Per-variant supplier stock (payload `variants: [{size,color,stock}]`)
 *   goes to variants.source_stock; a manual override keeps winning until
 *   "Reset to Source Stock". Stock coming back on a variant with lost sales
 *   raises a Restock Opportunity (migration 0026).
 */
export async function POST(request: Request) {
  if (isApiBlocked("/api/ingest")) return new NextResponse("Not found", { status: 404 });
  // item 2: every call is counted in the supplier's sync run (Admin › Automação → Sincronizações)
  let syncConnector: string | null = null;
  let syncRef: string | null = null;
  let syncFinish = false;
  let syncTracked = false;
  const track = async (outcome: "created" | "updated" | "protected" | "failed", error?: string) => {
    if (syncTracked) return;
    syncTracked = true;
    try {
      await createServiceRoleClient().rpc("sync_run_touch", {
        p_connector: syncConnector,
        p_outcome: outcome,
        p_error: error ?? null,
        p_ref: syncRef,
        p_finish: syncFinish,
      });
    } catch {
      // the log never blocks the import (e.g. before migration 0110)
    }
  };
  const fail = async (message: string, status: number) => {
    await track("failed", message);
    return NextResponse.json({ error: message }, { status });
  };
  try {
    const authHeader = request.headers.get("authorization");
    const apiKey = request.headers.get("x-api-key");
    const serviceKey = process.env.SUPABASE_SERVICE_ROLE_KEY;

    // Service key or bearer authorization check. No dev-mode bypass: `next
    // dev` binds to the LAN (see the "Network:" URL it prints), so an
    // env-based bypass would let anyone on that network write products
    // with zero credentials. Local test scripts already send the header
    // (see scripts/test-ingest-product-endpoint.mjs) so this doesn't
    // change the local testing workflow.
    // Accepted keys: INGEST_API_KEY (a key only for this import — the one n8n should use) or the Supabase
    // service-role key. Sent as `x-api-key: <key>` or `Authorization: Bearer <key>`.
    const ingestKey = process.env.INGEST_API_KEY;
    const provided = [apiKey, authHeader?.replace(/^Bearer\s+/i, "")].filter((v): v is string => Boolean(v && v.trim()));
    const accepted = [ingestKey, serviceKey].filter((v): v is string => Boolean(v && v.length >= 16));
    const isAuthorized = provided.some((p) => accepted.some((k) => safeEqual(p.trim(), k)));

    if (!isAuthorized) {
      return NextResponse.json({ error: "Unauthorized ingestion call" }, { status: 401 });
    }

    const rawBody = await request.json();
    const body = (rawBody.data ??
      rawBody.json ??
      rawBody.product ??
      rawBody.payload ??
      rawBody.fields ??
      rawBody.record ??
      rawBody.body ??
      rawBody) as Record<string, unknown>;

    syncFinish = body.sync_finished === true || body.sync_finished === "true";
    syncRef = typeof body.slug === "string" ? body.slug : typeof body.title === "string" ? body.title.slice(0, 120) : null;
    const rawTitle = typeof body.title === "string" ? body.title : undefined;
    // P42: titles arrive as "VESTIDO CAPA"; the catalog uses sentence case
    const title = rawTitle !== undefined ? sentenceCase(rawTitle) : undefined;
    const slug =
      (typeof body.slug === "string" && body.slug) ||
      rawTitle?.toLowerCase().replace(/[^a-z0-9]+/g, "-").replace(/(^-|-$)/g, "");
    if (!slug) {
      return fail("Product slug or title is required", 400);
    }

    const supabase = createServiceRoleClient();

    // ---- supplier values (only what the payload actually carries) ----
    const sourceValues: Partial<Record<SyncableField, unknown>> = {};
    if (title !== undefined) sourceValues.title = title;
    // P41: the category is never taken from the supplier: the TDP chooses it (it defines NCM, weight and
    // dimensions, see Admin → Categorias). The supplier's category is only kept in the snapshot.
    for (const key of ["title_en", "title_es", "description", "brand", "hs_code"] as const) {
      if (typeof body[key] === "string") sourceValues[key] = body[key];
    }
    // P44: the composition goes to "Material / composição" (used by the NCM rule), never to the description
    const compositionRaw = firstDefined(body, ["composition", "composicao", "composição", "material"]);
    let composition = typeof compositionRaw === "string" && compositionRaw.trim() ? compositionRaw.trim().slice(0, 300) : undefined;
    if (typeof sourceValues.description === "string" && looksLikeComposition(sourceValues.description)) {
      composition ??= sourceValues.description.trim();
      delete sourceValues.description;
    }
    // item 12: translated descriptions (EN/ES) sent by the import fill only empty fields — the TDP's edits win
    const descTr: Record<string, string> = {};
    for (const key of ["description_en", "description_es"] as const) {
      const v = body[key];
      if (typeof v === "string" && v.trim() && !looksLikeComposition(v)) descTr[key] = v.trim().slice(0, 5000);
    }
    const originalPrice = toNumber(firstDefined(body, ["original_price", "valor", "price"]));
    if (originalPrice !== undefined) sourceValues.original_price = originalPrice;
    const markup = toNumber(body.markup);
    if (markup !== undefined) sourceValues.markup = markup;
    const weight = toNumber(body.weight_g);
    if (weight !== undefined) sourceValues.weight_g = Math.round(weight);
    if (body.dims_cm && typeof body.dims_cm === "object") sourceValues.dims_cm = body.dims_cm;
    const sizesRaw = firstDefined(body, ["sizes", "tamanhos", "tamanho"]);
    if (sizesRaw !== undefined) sourceValues.sizes = parseList(sizesRaw);
    const colorsRaw = firstDefined(body, ["colors", "cores", "cor"]);
    if (colorsRaw !== undefined) sourceValues.colors = parseList(colorsRaw);

    const imageList = parseList(
      firstDefined(body, [
        "images", "image", "image_url", "image_urls", "fotos", "foto", "foto_url", "foto_urls",
        "imagem", "imagens", "photo", "photos", "picture", "pictures", "storage_path",
        "source_url", "url", "urls", "link", "links",
      ])
    );
    const variantStock = parseVariantStock(firstDefined(body, ["variants", "variantes", "stock_by_variant"]));

    // ---- suppliers ----
    const supplierInput = parseList(
      firstDefined(body, ["suppliers", "supplier", "fornecedor", "fornecedores", "supplier_name"])
    );
    let primaryConnectorId: string | null = typeof body.connector_id === "string" ? body.connector_id : null;
    const connectorIdsToLink: string[] = [];
    if (supplierInput.length > 0) {
      const { data: matchedConnectors } = await supabase
        .from("connectors")
        .select("id, supplier_name")
        .in("supplier_name", supplierInput);
      for (const c of matchedConnectors ?? []) {
        primaryConnectorId ??= c.id;
        connectorIdsToLink.push(c.id);
      }
    }
    syncConnector = primaryConnectorId;


    // Product page at the supplier (n8n: source_url = $('Split Out').item.json.links). Kept in source_url and
    // also in `url`, a column added by hand to products (NOT NULL in some databases).
    const rawSourceUrl = typeof body.source_url === "string" ? body.source_url : typeof body.url === "string" ? body.url : "";
    const sourceUrl = /^https?:\/\//i.test(rawSourceUrl.trim()) ? rawSourceUrl.trim().slice(0, 2000) : null;
    const urlFields = sourceUrl ? { source_url: sourceUrl, url: sourceUrl } : {};
    // the `url` column does not exist everywhere: if the database refuses it, write again without it
    const missingUrlColumn = (message: string) => /column "?url"? .*does not exist|Could not find the 'url' column/i.test(message);
    const withoutUrl = <T extends Record<string, unknown>>(row: T) => {
      const copy: Record<string, unknown> = { ...row };
      delete copy.url;
      return copy;
    };

    // Which product is this? 1) same slug; 2) same supplier link (source_url / url). The supplier link is the
    // stable identity: a flow that generates a new slug on every run (e.g. "vestido-longo-<random uuid>") then
    // updates the product instead of trying to create it again. The existing product keeps its own slug.
    const PRODUCT_COLS = "id, slug, status, images, locked_fields, source_snapshot, composition, tdp_ref, description_en, description_es";
    type ExistingProduct = { id: string; slug: string; status?: string | null; images: unknown; locked_fields: string[] | null; source_snapshot: unknown; composition: string | null; tdp_ref?: string | null; description_en?: string | null; description_es?: string | null };
    let existing: ExistingProduct | null = null;
    {
      const { data } = await supabase.from("products").select(PRODUCT_COLS).eq("slug", slug).maybeSingle();
      existing = (data as ExistingProduct | null) ?? null;
    }
    if (!existing && sourceUrl) {
      const bySource = await supabase.from("products").select(PRODUCT_COLS).eq("source_url", sourceUrl).limit(1);
      existing = ((bySource.data ?? [])[0] as ExistingProduct | undefined) ?? null;
      if (!existing) {
        const byUrl = await supabase.from("products").select(PRODUCT_COLS).eq("url", sourceUrl).limit(1);
        if (!byUrl.error) existing = ((byUrl.data ?? [])[0] as ExistingProduct | undefined) ?? null; // no `url` column: ignore
      }
    }

    // item 42: an existing product already has its TDP code — standard titles go through the normal sync (locks apply)
    // item 2: an APPROVED (published) product is not overwritten by the supplier sync — only its cost (so the
    // margin alert can fire), stock per variant and new photos (pending review) come in; the rest stays as approved.
    const isApproved = existing?.status === "published";
    if (rawTitle && existing?.tdp_ref && !isApproved) Object.assign(sourceValues, buildTdpTitles(rawTitle, existing.tdp_ref));

    const now = new Date().toISOString();
    const snapshot = {
      ...((existing?.source_snapshot as Record<string, unknown> | null) ?? {}),
      ...sourceValues,
      ...(typeof body.category === "string" ? { supplier_category: body.category } : {}),
      ...(composition ? { composition } : {}),
      ...(imageList.length > 0 ? { images: imageList } : {}),
    };

    let productId: string;
    let skippedLockedFields: string[] = [];

    if (existing) {
      const APPROVED_SYNC_FIELDS = new Set(["original_price", "markup"]);
      const locked = [
        ...((existing.locked_fields as string[] | null) ?? []),
        ...(isApproved ? Object.keys(sourceValues).filter((f) => !APPROVED_SYNC_FIELDS.has(f)) : []),
      ];
      const writable = applyLocks(sourceValues, locked);
      skippedLockedFields = Object.keys(sourceValues).filter((f) => !(f in writable));

      // Append-only image list: previously known URLs stay in the array so
      // the trigger never sees them as missing (it never deletes anyway).
      const knownImages = parseList(existing.images);
      const mergedImages = [...knownImages, ...imageList.filter((u) => !knownImages.includes(u))];

      const patch: Record<string, unknown> = {
        ...writable,
        ...(primaryConnectorId ? { connector_id: primaryConnectorId } : {}),
        ...(imageList.length > 0 ? { images: mergedImages } : {}),
        // a composition the TDP already filled in is never replaced
        ...(!isApproved && composition && !String(existing.composition ?? "").trim() ? { composition } : {}),
        ...(!isApproved && descTr.description_en && !String(existing.description_en ?? "").trim() ? { description_en: descTr.description_en } : {}),
        ...(!isApproved && descTr.description_es && !String(existing.description_es ?? "").trim() ? { description_es: descTr.description_es } : {}),
        ...(isApproved ? {} : urlFields),
        source_snapshot: snapshot,
        last_synced_at: now,
        updated_at: now,
      };
      let { error } = await supabase.from("products").update(patch).eq("id", existing.id);
      if (error && missingUrlColumn(error.message)) ({ error } = await supabase.from("products").update(withoutUrl(patch)).eq("id", existing.id));
      if (error) return fail(error.message, 500);
      productId = existing.id;
    } else {
      // P45: imported products belong to the brand "The Dressing Project"
      const { data: tdpBrand } = await supabase
        .from("brands")
        .select("id, slug")
        .ilike("name", "the dressing project")
        .order("created_at")
        .limit(5);
      const brandId = (tdpBrand ?? []).sort((a, b) => Number(b.slug === "the-dressing-project") - Number(a.slug === "the-dressing-project"))[0]?.id ?? null;

      // item 42: the category is filled in on import — the supplier's category when it matches a
      // TDP category (PT/EN/ES name), otherwise "Vestidos" (NCM, weight and box come from it)
      let category: string | null = null;
      {
        const { data: cats } = await supabase.from("category_shipping_defaults").select("category, name_en, name_es, active");
        const list = (cats ?? []).filter((c) => c.active !== false);
        const wanted = typeof body.category === "string" ? body.category.trim().toLowerCase() : "";
        const hit = wanted
          ? list.find((c) => [c.category, c.name_en, c.name_es].some((n) => (n ?? "").trim().toLowerCase() === wanted))
          : undefined;
        category = hit?.category ?? list.find((c) => c.category.trim().toLowerCase() === "vestidos")?.category ?? null;
      }

      const newRow: Record<string, unknown> = {
        slug,
        ...(category ? { category } : {}),
        ...descTr,
        title: title || slug,
        ...sourceValues,
        ...(composition ? { composition } : {}),
        brand_id: brandId,
        connector_id: primaryConnectorId,
        // P43: every new size × color combination starts with 500 (the TDP can change it per product)
        default_stock: IMPORT_DEFAULT_STOCK,
        // New supplier products always go to review first: publishing
        // needs at least one APPROVED image + cover (migration 0024).
        status: "draft",
        images: imageList,
        source_url: sourceUrl,
        ...(sourceUrl ? { url: sourceUrl } : {}),
        source_snapshot: snapshot,
        last_synced_at: now,
        updated_at: now,
      };
      let insert = await supabase.from("products").insert(newRow).select("id").single();
      if (insert.error && missingUrlColumn(insert.error.message)) insert = await supabase.from("products").insert(withoutUrl(newRow)).select("id").single();
      const { data: created, error } = insert;
      if (error || !created) {
        return fail(error?.message ?? "Insert failed", 500);
      }
      productId = created.id;
    }

    if (connectorIdsToLink.length > 0) {
      await supabase.from("product_connectors").upsert(
        connectorIdsToLink.map((cid) => ({ product_id: productId, connector_id: cid })),
        { onConflict: "product_id,connector_id" }
      );
    }

    // Supplier stock per color + size → source_stock (override still wins).
    let variantsUpdated = 0;
    for (const v of variantStock) {
      let query = supabase
        .from("variants")
        .update({ source_stock: v.stock })
        .eq("product_id", productId)
        .eq("size", v.size);
      query = v.color ? query.eq("color", v.color) : query.is("color", null);
      const { data } = await query.select("id");
      variantsUpdated += data?.length ?? 0;
    }

    // item 42: standard titles "Dress TDP + code" (with the detail: cape, bow, ruffles…) in PT/EN/ES,
    // never the supplier's name. A title the TDP locked in the Admin is kept.
    if (rawTitle && !isApproved) {
      const { data: refRow } = await supabase.from("products").select("tdp_ref, locked_fields, title, title_en, title_es").eq("id", productId).maybeSingle();
      if (refRow?.tdp_ref) {
        const built = buildTdpTitles(rawTitle, refRow.tdp_ref);
        const locked = new Set((refRow.locked_fields as string[] | null) ?? []);
        const titlePatch: Record<string, string> = {};
        for (const key of ["title", "title_en", "title_es"] as const) {
          if (!locked.has(key) && refRow[key] !== built[key]) titlePatch[key] = built[key];
        }
        if (Object.keys(titlePatch).length > 0) await supabase.from("products").update(titlePatch).eq("id", productId);
      }
    }

    const { data: product } = await supabase
      .from("products")
      .select("id, slug, title, status, connector_id, original_price, markup, price_brl, price_usd, price_eur, sizes, colors, locked_fields")
      .eq("id", productId)
      .single();

    const { count: pendingImages } = await supabase
      .from("product_images")
      .select("id", { count: "exact", head: true })
      .eq("product_id", productId)
      .eq("review_status", "pending_review");

    await track(!existing ? "created" : isApproved ? "protected" : "updated");
    return NextResponse.json({
      success: true,
      created: !existing,
      approvedProtected: isApproved,
      product,
      linkedConnectors: connectorIdsToLink,
      skippedLockedFields,
      variantsStockUpdated: variantsUpdated,
      imagesPendingReview: pendingImages ?? 0,
    });
  } catch (err: unknown) {
    const message = err instanceof Error ? err.message : "Internal server error";
    return fail(message, 500);
  }
}
