import { createClient, createServiceRoleClient } from "@/lib/supabase/server";
import { currentOperation, visibleIn } from "@/lib/operation";
import type { ProductPricing, Variant } from "@/lib/types";
import { parseCrop, type ImageCrop } from "@/lib/image-crop";
import { colorKey, getColorResolver } from "@/lib/colors";
import { localizedTitle } from "@/lib/product-title";
import { localizedComposition } from "@/lib/product-language";
import { createContentReader } from "@/lib/supabase/public";
import { failRead, siteCached } from "@/lib/data-cache";
import { matchSize, toSizeInfo, type SizeChartRow, type SizeInfo } from "@/lib/size-format";

export interface CatalogProduct {
  id: string;
  slug: string;
  title: string;
  titleEn: string | null;
  titleEs: string | null;
  category: string | null;
  isFeatured: boolean;
  createdAt: string;
  pricing: ProductPricing | null;
  imageUrl: string | null;
  imageCrop: ImageCrop | null;
}

const hasDb = () => Boolean(process.env.NEXT_PUBLIC_SUPABASE_URL && process.env.NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY);

async function getPublicProducts(limit = 50) {
  if (!hasDb()) return [];
  const op = await currentOperation();
  return readPublicProducts(op, limit);
}

// item 19: the public product list is the same for every visitor of an operation — cached on the storefront
const readPublicProducts = siteCached(async (op: string, limit: number) => {
  const { client: supabase } = await createContentReader();
  const build = (withOps: boolean) => {
    let q = supabase
      .from("products_public")
      .select(`
      id, slug, title, title_en, title_es, category, is_featured, created_at,
      product_images ( storage_path, position, is_cover, crop )
    `)
      .eq("product_images.review_status", "approved");
    // visible_ops comes with migration 0084: until it is applied the catalog must still load
    if (withOps) q = q.contains("visible_ops", [op]);
    return q.order("created_at", { ascending: false }).limit(limit);
  };
  let res = await build(true);
  if (res.error) res = await build(false);
  if (res.error) failRead(res.error.message);
  return res.data ?? [];
}, "public-products");

interface PricedCatalogRow {
  id: string;
  price_brl: number | null;
  price_usd: number | null;
  price_eur: number | null;
}

async function getPricingMap(approved: boolean) {
  const map = new Map<string, ProductPricing>();
  if (!approved || !hasDb()) return map;

  const supabase = await createClient();
  const { data } = await supabase.rpc("get_priced_catalog");
  for (const row of (data ?? []) as PricedCatalogRow[]) {
    map.set(row.id, { priceBrl: row.price_brl, priceUsd: row.price_usd, priceEur: row.price_eur });
  }
  return map;
}

function toCatalogProduct(
  row: Awaited<ReturnType<typeof getPublicProducts>>[number],
  pricingMap: Map<string, ProductPricing>
): CatalogProduct {
  // Buyers only see APPROVED images; the MAIN IMAGE/COVER leads.
  const sortedImages = Array.isArray(row.product_images)
    ? [...row.product_images].sort(
        (a, b) => Number(b.is_cover) - Number(a.is_cover) || (a.position ?? 0) - (b.position ?? 0)
      )
    : [];
  const primaryImage = sortedImages[0]?.storage_path ?? null;

  return {
    id: row.id,
    slug: row.slug,
    title: row.title,
    titleEn: row.title_en,
    titleEs: row.title_es,
    category: row.category,
    isFeatured: row.is_featured,
    createdAt: row.created_at,
    pricing: pricingMap.get(row.id) ?? null,
    imageUrl: primaryImage,
    imageCrop: parseCrop(sortedImages[0]?.crop),
  };
}

export async function getPublicProductsList(
  approved: boolean,
  limit = 50
): Promise<CatalogProduct[]> {
  const [publicProducts, pricingMap] = await Promise.all([
    getPublicProducts(limit),
    getPricingMap(approved),
  ]);
  return publicProducts.map((row) => toCatalogProduct(row, pricingMap));
}

export async function getHomeCatalogSections(
  approved: boolean
): Promise<{ key: string; products: CatalogProduct[] }[]> {
  const merged = await getPublicProductsList(approved, 50);

  return [
    { key: "novidades", products: merged.slice(0, 8) },
    { key: "destaques", products: merged.filter((p) => p.isFeatured).slice(0, 8) },
  ];
}

export async function getCategoryProducts(
  category: string,
  approved: boolean
): Promise<CatalogProduct[]> {
  const supabase = await createClient();
  const op = await currentOperation();
  const build = (withOps: boolean) => {
    let q = supabase
      .from("products_public")
      .select(`
        id, slug, title, title_en, title_es, category, is_featured, created_at,
        product_images ( storage_path, position, is_cover, crop )
      `)
      .eq("product_images.review_status", "approved");
    if (withOps) q = q.contains("visible_ops", [op]);
    return q.ilike("category", category).order("created_at", { ascending: false });
  };
  const [first, pricingMap] = await Promise.all([build(true), getPricingMap(approved)]);
  const data = first.error ? (await build(false)).data : first.data;
  return (data ?? []).map((row) => toCatalogProduct(row, pricingMap));
}

export function getAllCategories(): Promise<string[]> {
  if (!hasDb()) return Promise.resolve([]);
  return createClient().then(async (supabase) => {
    const { data } = await supabase.from("products_public").select("category");
    const set = new Set((data ?? []).map((r) => r.category).filter(Boolean) as string[]);
    return Array.from(set);
  });
}

export interface ProductDetail {
  id: string;
  slug: string;
  title: string;
  description: string | null;
  composition: string | null;
  /** ISO 3166-1 alpha-2 */
  originCountry: string;
  category: string | null;
  pricing: ProductPricing | null;
  imageUrl: string | null;
  images: string[];
  imageCrops: (ImageCrop | null)[];
  /** Buyer-facing color label each photo belongs to (null = every color), aligned with `images`. */
  imageColors: (string | null)[];
  /** Buyer-facing reference: TDP + supplier reference (never the supplier name). */
  reference: string | null;
  sizes: string[];
  /** Buyer-facing color names (TDP name in the buyer's language). */
  colors: string[];
  /** Swatch hex by buyer-facing color name (normalized colors only). */
  colorHex: Record<string, string>;
  /** Size chart match (BR/US/EU/letter) by size as listed in `sizes`. */
  sizeInfo: Record<string, SizeInfo>;
  variants: Variant[];
}

/**
 * Sizes/colors/pricing only come back for approved customers
 * (get_priced_product is SECURITY DEFINER and checks that itself);
 * variants and product_images are fetched separately.
 */
export async function getProductDetail(
  slug: string,
  approved: boolean,
  locale = "en",
  sizeChart: SizeChartRow[] = []
): Promise<ProductDetail | null> {
  const supabase = await createClient();
  const operation = await currentOperation();

  let pubRes = await supabase.from("products_public").select("id, slug, title, title_en, title_es, category, visible_ops").eq("slug", slug).maybeSingle();
  if (pubRes.error) {
    // before migration 0084 the view has no visible_ops
    pubRes = (await supabase.from("products_public").select("id, slug, title, title_en, title_es, category").eq("slug", slug).maybeSingle()) as unknown as typeof pubRes;
  }
  const pub = pubRes.data as { id: string; slug: string; title: string; title_en?: string | null; title_es?: string | null; category: string | null; visible_ops?: string[] | null } | null;
  if (!pub || !visibleIn(pub.visible_ops, operation)) return null;

  const serviceClient = createServiceRoleClient();

  const imageQuery = (columns: string) =>
    serviceClient
      .from("product_images")
      .select(columns)
      .eq("product_id", pub.id)
      .eq("review_status", "approved")
      .order("is_cover", { ascending: false })
      .order("position", { ascending: true });
  type FullRow = {
    description: string | null;
    description_en?: string | null;
    description_es?: string | null;
    composition?: string | null;
    origin_country?: string | null;
    tdp_ref?: string | null;
    source_id: string | null;
  };
  type ImageRowData = { storage_path: string; crop: unknown; color_key?: string | null };
  // P16: `products` is staff-only under RLS, so the buyer's own client returned nothing here (no description,
  // composition, origin or TDP reference on the product page). Only these public fields are read, server side.
  let [fullRes, imagesRes] = await Promise.all([
    serviceClient
      .from("products")
      .select("description, description_en, description_es, composition, origin_country, tdp_ref, source_id")
      .eq("id", pub.id)
      .maybeSingle(),
    imageQuery("storage_path, position, is_cover, crop, color_key"),
  ]);
  // before migrations 0084 the new columns do not exist: read what is there
  if (fullRes.error) fullRes = (await serviceClient.from("products").select("description, source_id").eq("id", pub.id).maybeSingle()) as unknown as typeof fullRes;
  if (imagesRes.error) imagesRes = (await imageQuery("storage_path, position, is_cover, crop")) as unknown as typeof imagesRes;
  const full = fullRes.data as unknown as FullRow | null;
  const imageRows = imagesRes.data as unknown as ImageRowData[] | null;

  const images = (imageRows ?? []).map((img) => img.storage_path);
  const imageCrops = (imageRows ?? []).map((img) => parseCrop(img.crop));
  const imageColorKeys = (imageRows ?? []).map((img) => (img.color_key as string | null) ?? null);
  const primaryImage = images[0] ?? null;
  // items 12/53: the EN/ES site never shows the Portuguese description (ES falls back to EN)
  const rawDescription =
    (locale === "es"
      ? full?.description_es || full?.description_en
      : locale === "en"
        ? full?.description_en
        : full?.description || full?.description_en) || null;
  const reference = full?.tdp_ref || (full?.source_id ? `TDP${full.source_id}` : null);
  const composition = localizedComposition(full?.composition ?? null, locale);
  // item 45: composition and the TDP code have their own lines on the page — not repeated in the text
  const description = cleanDescription(rawDescription, [full?.composition ?? null, composition, reference]);
  const originCountry = full?.origin_country ?? "BR";

  if (!approved) {
    return {
      id: pub.id,
      slug: pub.slug,
      title: localizedTitle({ title: pub.title, titleEn: pub.title_en, titleEs: pub.title_es }, locale),
      description,
      composition,
      originCountry,
      category: pub.category,
      pricing: null,
      imageUrl: primaryImage,
      images,
      imageCrops,
      imageColors: imageColorKeys.map(() => null),
      reference,
      sizes: [],
      colors: [],
      colorHex: {},
      sizeInfo: {},
      variants: [],
    };
  }

  interface PricedProductRow {
    price_brl: number | null;
    price_usd: number | null;
    price_eur: number | null;
    sizes: string[];
    colors: string[];
  }

  const [{ data: priced }, { data: variantRows }] = await Promise.all([
    supabase
      .rpc("get_priced_product", { product_slug: slug })
      .maybeSingle<PricedProductRow>(),
    serviceClient.from("variants").select("id, size, size_br, size_us, size_eu, color, sku, stock, visible_ops").eq("product_id", pub.id),
  ]);

  // Supplier color text stays internal: buyers get the TDP name in their language.
  const resolver = await getColorResolver(locale);
  const rawColors = [
    ...new Set<string>([...(priced?.colors ?? []), ...(variantRows ?? []).map((v) => v.color as string).filter(Boolean)]),
  ];
  const labelByRaw = new Map<string, string>();
  // P31: photo colors are matched by the normalized key too (case / spacing / "-1" suffix of the supplier text)
  const labelByKey = new Map<string, string>();
  const taken = new Map<string, number>();
  const colorHex: Record<string, string> = {};
  for (const raw of rawColors) {
    let label = resolver.label(raw);
    const n = (taken.get(label) ?? 0) + 1;
    taken.set(label, n);
    // two supplier colors of one style that normalize to the same TDP color stay distinguishable
    if (n > 1) label = `${label} (${n})`;
    labelByRaw.set(raw, label);
    labelByKey.set(colorKey(raw), label);
    const hex = resolver.hex(raw);
    if (hex) colorHex[label] = hex;
  }
  // item 48d: a size the chart cannot map is "SIZE MAPPING REVIEW REQUIRED" (Admin › Tamanhos)
  // and stays hidden from buyers until someone maps it
  const sizeMapped = (sz: string | null | undefined) => !sz || sizeChart.length === 0 || matchSize(sizeChart, sz) !== null;
  const sizes = (priced?.sizes ?? []).filter((sz) => sizeMapped(sz));
  const sizeInfo: Record<string, SizeInfo> = {};
  for (const sz of sizes) {
    const row = matchSize(sizeChart, sz);
    if (row) sizeInfo[sz] = toSizeInfo(row);
  }

  return {
    id: pub.id,
    slug: pub.slug,
    title: localizedTitle({ title: pub.title, titleEn: pub.title_en, titleEs: pub.title_es }, locale),
    description,
    composition,
    originCountry,
    category: pub.category,
    pricing: priced
      ? { priceBrl: priced.price_brl, priceUsd: priced.price_usd, priceEur: priced.price_eur }
      : null,
    imageUrl: primaryImage,
    images,
    imageCrops,
    imageColors: imageColorKeys.map((k) => (k ? (labelByRaw.get(k) ?? labelByKey.get(colorKey(k)) ?? null) : null)),
    reference,
    sizes,
    colors: (priced?.colors ?? []).map((c) => labelByRaw.get(c) ?? c),
    colorHex,
    sizeInfo,
    variants: (variantRows ?? []).filter((v) => visibleIn(v.visible_ops, operation) && sizeMapped(v.size as string | null)).map((v) => ({
      id: v.id,
      size: v.size,
      sizeBr: v.size_br,
      sizeUs: v.size_us,
      sizeEu: v.size_eu,
      color: labelByRaw.get(v.color as string) ?? v.color,
      sku: v.sku,
      // availability flag only (1 = can be requested) — real quantities never reach the buyer
      stock: Number(v.stock) > 0 ? 1 : 0,
    })),
  };
}


// ---------------------------------------------------------------------
// Shop / Home modules
// ---------------------------------------------------------------------

export interface ShopProduct extends CatalogProduct {
  /** Sizes / colors that still have stock (never the quantities). */
  sizes: string[];
  colors: string[];
  soldOut: boolean;
  /** All-time units sold (paid orders) — drives Best Sellers. */
  sales: number;
}

const SOLD_STATUSES = ["reserved", "paid", "processing", "shipped", "delivered"];

/**
 * Published catalog with the facets the Shop filters need and the sales
 * ranking behind Best Sellers. Supplier stock numbers are only used to
 * decide availability here — they are never sent to the buyer.
 */
// item 19: variants (sizes/colors in stock) and sales ranking, aggregated and cached on the storefront
const readCatalogFacets = siteCached(async (ids: string[]) => {
  const service = createServiceRoleClient();
  const [v, sold] = await Promise.all([
    service.from("variants").select("product_id, size, color, stock").in("product_id", ids),
    service
      .from("order_items")
      .select("product_id, qty, item_status, orders!inner ( status )")
      .in("orders.status", SOLD_STATUSES)
      .in("item_status", ["available", "requested"])
      .limit(20000),
  ]);
  if (v.error || sold.error) failRead(v.error?.message ?? sold.error?.message ?? "facets");
  const salesById: Record<string, number> = {};
  for (const row of sold.data ?? []) {
    if (row.product_id) salesById[row.product_id] = (salesById[row.product_id] ?? 0) + Number(row.qty);
  }
  return {
    variants: (v.data ?? []) as { product_id: string; size: string | null; color: string | null; stock: number }[],
    salesById,
  };
}, "catalog-facets");

export async function getShopCatalog(approved: boolean): Promise<ShopProduct[]> {
  const [publicProducts, pricingMap] = await Promise.all([getPublicProducts(500), getPricingMap(approved)]);
  const base = publicProducts.map((row) => toCatalogProduct(row, pricingMap));
  if (base.length === 0) return [];
  const colorResolver = await getColorResolver("en");

  const ids = base.map((p) => p.id);
  const sizes = new Map<string, Set<string>>();
  const colors = new Map<string, Set<string>>();
  const inStock = new Set<string>();
  const sales = new Map<string, number>();

  try {
    const { variants, salesById } = await readCatalogFacets(ids);
    for (const v of variants) {
      if (Number(v.stock) <= 0) continue;
      inStock.add(v.product_id);
      if (v.size) (sizes.get(v.product_id) ?? sizes.set(v.product_id, new Set()).get(v.product_id)!).add(v.size);
      // filter facet = normalized TDP color id; unmapped supplier colors stay out until reviewed
      const colorId = colorResolver.id(v.color);
      if (colorId) (colors.get(v.product_id) ?? colors.set(v.product_id, new Set()).get(v.product_id)!).add(colorId);
    }
    for (const [id, qty] of Object.entries(salesById)) sales.set(id, qty);
  } catch {
    // facets/ranking are best-effort; the catalog still renders
  }

  return base.map((p) => ({
    ...p,
    sizes: [...(sizes.get(p.id) ?? [])],
    colors: [...(colors.get(p.id) ?? [])],
    soldOut: !inStock.has(p.id),
    sales: sales.get(p.id) ?? 0,
  }));
}

/** Best Sellers, automatic: all-time sales among products with stock now; fills with newest. */
export function pickBestSellers(catalog: ShopProduct[], count: number): ShopProduct[] {
  const available = catalog.filter((p) => !p.soldOut);
  const ranked = [...available].filter((p) => p.sales > 0).sort((a, b) => b.sales - a.sales);
  const rest = available
    .filter((p) => p.sales === 0)
    .sort((a, b) => new Date(b.createdAt).getTime() - new Date(a.createdAt).getTime());
  return [...ranked, ...rest].slice(0, count);
}

/** Removes "Composição: …"/"Composition: …" lines and repeated composition/code text from a description. */
export function cleanDescription(text: string | null, repeated: (string | null)[]): string | null {
  if (!text) return null;
  let out = text
    .split(/\r?\n/)
    .filter((line) => !/^\s*(composi[çc][ãa]o|composition|composici[óo]n|material|tecido|fabric|tejido|ref\.?|refer[êe]ncia|reference|referencia)\s*:/i.test(line))
    .join("\n");
  for (const r of repeated) {
    const v = r?.trim();
    if (v && v.length >= 4) out = out.split(v).join("");
  }
  out = out.replace(/[ \t]+([.,;])/g, "$1").replace(/[ \t]{2,}/g, " ").replace(/\n{3,}/g, "\n\n").trim();
  return out || null;
}

/**
 * Manual module selection: keeps the given order, skips unknown/unavailable products.
 * Each entry may be the product slug, the product address (full URL or /product/<slug>) or the
 * TDP code (TDP00012) — item 39c: the team pasted addresses/codes and the module came out empty.
 */
export function pickBySlugs(catalog: ShopProduct[], slugs: string[], count: number): ShopProduct[] {
  const bySlug = new Map(catalog.map((p) => [p.slug.toLowerCase(), p]));
  const seen = new Set<string>();
  const out: ShopProduct[] = [];
  for (const raw of slugs) {
    const entry = String(raw ?? "").trim();
    if (!entry) continue;
    const last = entry.split(/[?#]/)[0].replace(/\/+$/, "").split("/").pop()?.toLowerCase() ?? "";
    let product = bySlug.get(last);
    const code = /^tdp\s*0*(\d+)$/i.exec(last.replace(/[-_]/g, ""));
    if (!product && code) {
      const re = new RegExp(`\\bTDP\\s*0*${code[1]}\\b`, "i");
      product = catalog.find((p) => re.test(p.title) || re.test(p.titleEn ?? "") || re.test(p.slug.replace(/-/g, " ")));
    }
    if (!product || product.soldOut || seen.has(product.id)) continue;
    seen.add(product.id);
    out.push(product);
    if (out.length >= count) break;
  }
  return out;
}

/**
 * "Produtos em destaque" (item 39c): the products listed in the module; when none is listed (or none
 * of them is available) → products marked "Destaque" in Admin › Produtos; and when there are none
 * either → the newest available products, so a module that is ON never disappears silently.
 */
export function pickFeatured(catalog: ShopProduct[], slugs: string[], count: number): ShopProduct[] {
  const manual = slugs.length > 0 ? pickBySlugs(catalog, slugs, count) : [];
  if (manual.length > 0) return manual;
  const available = catalog.filter((p) => !p.soldOut);
  const flagged = available.filter((p) => p.isFeatured);
  if (flagged.length > 0) return flagged.slice(0, count);
  return [...available].sort((a, b) => new Date(b.createdAt).getTime() - new Date(a.createdAt).getTime()).slice(0, count);
}
