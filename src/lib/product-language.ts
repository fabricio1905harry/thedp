import { createServiceRoleClient } from "@/lib/supabase/server";
import { failRead, siteCached } from "@/lib/data-cache";

const readCategoryRows = siteCached(async () => {
  const supabase = createServiceRoleClient();
  const { data, error } = await supabase.from("category_shipping_defaults").select("category, name_en, name_es");
  if (error) failRead(error.message);
  return data ?? [];
}, "category-names");

/**
 * Items 12 / 53: category, composition and description in the site language.
 * Category names come from Admin › Categorias (PT name + EN/ES names).
 */
export async function getCategoryLabeler(locale: string): Promise<(category: string | null | undefined) => string> {
  const labels = new Map<string, string>();
  if (locale === "en" || locale === "es") {
    try {
      for (const row of await readCategoryRows()) {
        const label = (locale === "en" ? row.name_en : row.name_es) as string | null;
        if (row.category && label?.trim()) labels.set(String(row.category).trim().toLowerCase(), label.trim());
      }
    } catch {
      // labels are best-effort: the PT name still shows
    }
  }
  return (category) => {
    if (!category) return "";
    return labels.get(category.trim().toLowerCase()) ?? category;
  };
}

const FIBERS: [RegExp, { en: string; es: string }][] = [
  [/poli[eé]ster/giu, { en: "polyester", es: "poliéster" }],
  [/elastano/giu, { en: "elastane", es: "elastano" }],
  [/viscose/giu, { en: "viscose", es: "viscosa" }],
  [/algod[aã]o/giu, { en: "cotton", es: "algodón" }],
  [/linho/giu, { en: "linen", es: "lino" }],
  [/seda/giu, { en: "silk", es: "seda" }],
  [/poliamida/giu, { en: "polyamide", es: "poliamida" }],
  [/acr[ií]lico/giu, { en: "acrylic", es: "acrílico" }],
  [/(?<![\p{L}])l[aã](?![\p{L}])/giu, { en: "wool", es: "lana" }],
  [/liocel|lyocell/giu, { en: "lyocell", es: "lyocell" }],
  [/modal/giu, { en: "modal", es: "modal" }],
  [/couro/giu, { en: "leather", es: "cuero" }],
  [/metaliz(ado|ada)/giu, { en: "metallic", es: "metalizado" }],
  [/(?<![\p{L}])e(?![\p{L}])/gu, { en: "and", es: "y" }],
];

/** "96% poliéster 4% elastano" → "96% polyester 4% elastane" (EN) / "96% poliéster 4% elastano" (ES). */
export function localizedComposition(text: string | null | undefined, locale: string): string | null {
  if (!text) return null;
  if (locale !== "en" && locale !== "es") return text;
  let out = text;
  for (const [re, tr] of FIBERS) out = out.replace(re, tr[locale]);
  return out;
}
