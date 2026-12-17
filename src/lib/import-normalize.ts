/** Normalization of supplier (Vesti) products on import. */

/** "VESTIDO CAPA" → "Vestido capa": only the first letter in upper case (P42). */
export function sentenceCase(text: string): string {
  const t = text.trim().replace(/\s+/g, " ");
  if (!t) return t;
  const lower = t.toLocaleLowerCase("pt-BR");
  return lower.charAt(0).toLocaleUpperCase("pt-BR") + lower.slice(1);
}

/** "96% poliéster 04% elastano" — a description that is only a fabric composition (P44). */
export function looksLikeComposition(text: string): boolean {
  const t = text.trim();
  return t.length > 0 && t.length <= 200 && /^\d{1,3}([.,]\d+)?\s*%\s*\p{L}/u.test(t) && !/[.!?]\s+\p{Lu}/u.test(t);
}

/** Default stock of each new size × color combination of an imported product (P43). */
export const IMPORT_DEFAULT_STOCK = 500;


type Phrase = { en: string; es: string; pt: string; length?: boolean };

/** whole-word match that also works with accented letters ("paetê", "laço") */
const w = (src: string) => new RegExp(`(?<![\\p{L}])(?:${src})(?![\\p{L}])`, "u");

/** Detail words of supplier titles (PT) that tell one dress from another (item 42). */
const DETAILS: [RegExp, Phrase][] = [
  [w("capa"), { en: "Cape", es: "con capa", pt: "com capa" }],
  [w("la[cç]o"), { en: "Bow", es: "con lazo", pt: "com laço" }],
  [w("babados?"), { en: "Ruffled", es: "con volantes", pt: "de babado" }],
  [w("fendas?"), { en: "Slit", es: "con abertura", pt: "com fenda" }],
  [w("franjas?"), { en: "Fringe", es: "con flecos", pt: "com franja" }],
  [w("plissad[oa]"), { en: "Pleated", es: "plisado", pt: "plissado" }],
  [w("tomara que caia"), { en: "Strapless", es: "strapless", pt: "tomara que caia" }],
  [w("(um ombro|ombro s[oó]|one shoulder)"), { en: "One-shoulder", es: "de un hombro", pt: "de um ombro" }],
  [w("transpassad[oa]"), { en: "Wrap", es: "cruzado", pt: "transpassado" }],
  [w("bordad[oa]"), { en: "Embroidered", es: "bordado", pt: "bordado" }],
  [w("renda"), { en: "Lace", es: "de encaje", pt: "de renda" }],
  [w("(tric[oô]|tricot)"), { en: "Knit", es: "de punto", pt: "de tricô" }],
  [w("cetim"), { en: "Satin", es: "de satén", pt: "de cetim" }],
  [w("pa[eê]t[eê]s?"), { en: "Sequin", es: "de lentejuelas", pt: "de paetê" }],
  [w("assim[eé]tric[oa]"), { en: "Asymmetric", es: "asimétrico", pt: "assimétrico" }],
  [w("drapead[oa]"), { en: "Draped", es: "drapeado", pt: "drapeado" }],
  [w("bufantes?"), { en: "Puff-sleeve", es: "con mangas abullonadas", pt: "de manga bufante" }],
  [w("(vazad[oa]|recortes?)"), { en: "Cut-out", es: "con aberturas", pt: "com recortes" }],
  [w("longo"), { en: "Maxi", length: true, es: "largo", pt: "longo" }],
  [w("midi"), { en: "Midi", length: true, es: "midi", pt: "midi" }],
  [w("(curto|mini)"), { en: "Short", length: true, es: "corto", pt: "curto" }],
];

const TYPES: [RegExp, Phrase][] = [
  [w("macac[aã]o"), { en: "Jumpsuit", es: "Mono", pt: "Macacão" }],
  [w("saia"), { en: "Skirt", es: "Falda", pt: "Saia" }],
  [w("conjunto"), { en: "Set", es: "Conjunto", pt: "Conjunto" }],
  [w("(blusa|top|cropped)"), { en: "Top", es: "Blusa", pt: "Blusa" }],
];
const DRESS: Phrase = { en: "Dress", es: "Vestido", pt: "Vestido" };

/**
 * Item 42: standard titles "Dress TDP + code", keeping the detail that tells the
 * piece apart, in the 3 languages and without the supplier's name:
 *   "VESTIDO CAPA MARCA X" + TDP00012 → en "Cape Dress TDP00012" ·
 *   es "Vestido con capa TDP00012" · pt "Vestido com capa TDP00012".
 */
export function buildTdpTitles(supplierTitle: string, ref: string): { title: string; title_en: string; title_es: string } {
  const t = (supplierTitle ?? "").toLocaleLowerCase("pt-BR");
  const type = TYPES.find(([re]) => re.test(t))?.[1] ?? DRESS;
  const found = DETAILS.filter(([re]) => re.test(t)).map(([, p]) => p);
  // one length (longo/midi/curto) + one detail at most; in PT/ES the length comes right after the type
  const length = found.find((d) => d.length);
  const detail = found.find((d) => !d.length);
  const details = [detail, length].filter(Boolean) as Phrase[];
  const latin = [length, detail].filter(Boolean) as Phrase[];
  const code = ref.trim();
  const join = (parts: string[]) => parts.filter(Boolean).join(" ").replace(/\s+/g, " ").trim();
  const en = join([...details.map((d) => d.en), type.en, code]);
  const es = join([type.es, ...latin.map((d) => d.es), code]);
  const pt = join([type.pt, ...latin.map((d) => d.pt), code]);
  return { title: pt, title_en: en, title_es: es };
}
