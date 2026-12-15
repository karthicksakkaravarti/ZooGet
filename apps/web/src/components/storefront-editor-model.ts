import type { AdminProduct } from "./admin-model";

export const homeThemes = ["winter", "sunrise", "leaf"] as const;
export const homeSections = ["campaign", "collections", "featured", "products"] as const;
export const maxPicks = 12;
export const bannerLimit = 60;
export type HomeSection = typeof homeSections[number];
export type HomeLayout = {
  schema: 1;
  theme: typeof homeThemes[number];
  bannerEn: string;
  bannerTa: string;
  sections: HomeSection[];
  featuredIds: string[];
};
export type HomeSnapshot = { revision: number; layout: HomeLayout; canUndo: boolean };

function fields(value: unknown, keys: string[]): value is Record<string, unknown> {
  return value !== null && typeof value === "object" && !Array.isArray(value) &&
    keys.length === Object.keys(value).length && keys.every(key => Object.hasOwn(value, key));
}

function uuid(id: unknown): id is string {
  return typeof id === "string" && /^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/i.test(id);
}

// Count Unicode code points as Postgres char_length does, including for non-BMP text.
export function validBanner(value: unknown): value is string {
  return typeof value === "string" && value.trim().length > 0 && Array.from(value).length <= bannerLimit &&
    !/[\p{Cc}\p{Cs}\u2028\u2029]/u.test(value);
}

export function validLayout(layout: unknown): layout is HomeLayout {
  if (!fields(layout, ["schema", "theme", "bannerEn", "bannerTa", "sections", "featuredIds"])) return false;
  const { schema, theme, bannerEn, bannerTa, sections, featuredIds } = layout;
  return schema === 1 && homeThemes.some(name => theme === name) && validBanner(bannerEn) && validBanner(bannerTa) &&
    Array.isArray(sections) && sections.includes("products") && sections.length <= homeSections.length &&
    sections.every(section => homeSections.includes(section)) && new Set(sections).size === sections.length &&
    Array.isArray(featuredIds) && featuredIds.length <= maxPicks && featuredIds.every(uuid) &&
    new Set(featuredIds.map(id => id.toLowerCase())).size === featuredIds.length;
}

export function readHome(value: unknown): HomeSnapshot | null {
  if (!fields(value, ["revision", "layout", "canUndo"])) return null;
  const { revision, layout, canUndo } = value;
  return typeof revision === "number" && Number.isSafeInteger(revision) && revision > 0 && revision <= 2_147_483_647 &&
    typeof canUndo === "boolean" && validLayout(layout) ?
    { revision, layout: { ...layout, featuredIds: layout.featuredIds.map(id => id.toLowerCase()) }, canUndo } : null;
}

export function readAdminProducts(value: unknown): AdminProduct[] | null {
  if (!Array.isArray(value) || !value.every(row => row && typeof row === "object" &&
    uuid(row.id) && ["produce", "pantry", "household"].includes(row.category) &&
    [row.name_en, row.name_ta, row.pack_size, row.slug, row.revision].every(v => typeof v === "string" && v.trim()) &&
    (row.image_url == null || typeof row.image_url === "string") && typeof row.enabled === "boolean" &&
    Number.isSafeInteger(row.available_units) && row.available_units >= 0 &&
    Number.isSafeInteger(row.price_paise) && row.price_paise > 0)) return null;
  const rows = value.map(product => ({ ...product, id: product.id.toLowerCase() }));
  return new Set(rows.map(product => product.id)).size === rows.length ? rows : null;
}

export function sameLayout(left: HomeLayout, right: HomeLayout) {
  return left.theme === right.theme && left.bannerEn === right.bannerEn && left.bannerTa === right.bannerTa &&
    left.sections.length === right.sections.length && left.sections.every((key, i) => right.sections[i] === key) &&
    left.featuredIds.length === right.featuredIds.length && left.featuredIds.every((id, i) => right.featuredIds[i] === id);
}

// Both publish and undo append exactly one version. Never treat an unverified write as successful.
export function readWriteResult(data: unknown, base: HomeSnapshot, published?: HomeLayout) {
  const result = readHome(data);
  if (!result || result.revision !== base.revision + 1) return null;
  if (published ? !result.canUndo || !sameLayout(published, result.layout) : !base.canUndo) return null;
  return result;
}

export function move<T>(items: T[], index: number, step: 1 | -1): T[] {
  const target = index + step;
  if (index < 0 || index >= items.length || target < 0 || target >= items.length) return items;
  const reordered = [...items];
  [reordered[index], reordered[target]] = [items[target], items[index]];
  return reordered;
}

export function toggleSection(sections: HomeSection[], key: HomeSection): HomeSection[] {
  if (key === "products") return sections;
  return sections.includes(key) ? sections.filter(k => k !== key) : [...sections, key];
}

export function previewProducts(catalog: AdminProduct[], picks: string[]) {
  const products = catalog.filter(row => row.enabled && row.available_units > 0);
  const byId = new Map(products.map(row => [row.id, row]));
  const featured = picks.flatMap(id => byId.get(id) ?? []);
  const groups = (["produce", "pantry", "household"] as const).filter(key => products.some(row => row.category === key));
  return { products, featured, groups, hero: featured[0] ?? products[0] };
}

export function homeError(error: { message: string; code: string }) {
  if (["42501", "PGRST301", "PGRST302", "PGRST303"].includes(error.code) ||
      ["forbidden", "mfa_required"].includes(error.message)) return "forbidden";
  if (error.message === "stale_revision" || error.message === "nothing_to_undo") return "stale";
  if (error.message === "invalid_home_layout") return "invalid";
  return "unknown";
}
