export const maxCatalogValue = 2_147_483_647;
export const maxBoundaryPoints = 100;
export const adminCategories = ["pantry", "produce", "household"] as const;

export type AdminCategory = typeof adminCategories[number];
export type Coordinates = [longitude: number, latitude: number];
export type DeliveryPolygon = { type: "Polygon"; coordinates: [Coordinates[]] };

export type AdminProduct = {
  id: string;
  slug: string;
  name_en: string;
  name_ta: string;
  pack_size: string;
  category: AdminCategory;
  image_url?: string | null;
  price_paise: number;
  available_units: number;
  enabled: boolean;
  revision: string;
};

export type AdminArea = {
  polygon: DeliveryPolygon | null;
  enabled: boolean;
  revision: string;
  legacy_active_zones: number;
};

export const adminErrorCodes = [
  "forbidden", "stale_product", "duplicate_slug", "invalid_product", "invalid_product_image", "insufficient_stock",
  "product_shared", "lot_not_eligible", "product_recall_hold", "printed_price_conflict", "stale_area", "invalid_polygon", "legacy_zones_active"
] as const;
export type AdminErrorCode = typeof adminErrorCodes[number] | "unknown";

export function adminError(message?: string): AdminErrorCode {
  return adminErrorCodes.find((code) => code === message) ?? "unknown";
}

export function paiseFromRupees(value: string): number | null {
  if (!/^\d{1,8}(\.\d{1,2})?$/.test(value)) return null;
  const [rupees, fraction = ""] = value.split(".");
  const paise = Number(rupees) * 100 + Number(fraction.padEnd(2, "0"));
  return paise >= 1 && paise <= maxCatalogValue ? paise : null;
}

export function stockFromInput(value: string): number | null {
  if (!/^\d{1,10}$/.test(value)) return null;
  const stock = Number(value);
  return stock <= maxCatalogValue ? stock : null;
}

export function productSlug(name: string) {
  return name.toLowerCase().normalize("NFKD").replace(/\p{M}/gu, "")
    .replace(/[^a-z0-9]+/g, "-").slice(0, 80).replace(/^-|-$/g, "");
}

export function coordinateFromInput(value: string, maximum: number): number | null {
  if (!/^-?\d+(\.\d+)?$/.test(value.trim())) return null;
  const result = Number(value);
  return Math.abs(result) <= maximum ? result : null;
}

export function polygonFromPoints(points: (Coordinates | null)[]): DeliveryPolygon | null {
  if (points.length < 3 || points.length > maxBoundaryPoints || !points.every((point) => point !== null) ||
      new Set(points.map(([longitude, latitude]) => `${longitude},${latitude}`)).size !== points.length) return null;
  return { type: "Polygon", coordinates: [[...points, points[0]]] };
}
