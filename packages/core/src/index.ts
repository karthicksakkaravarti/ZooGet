export const cityCenterHubSlug = "ramanathapuram-city-center";

export type Language = "en" | "ta";
export type CatalogProduct = {
  id: string;
  slug: string;
  nameEn: string;
  nameTa: string;
  packSize: string;
  pricePaise: number;
  category: "pantry" | "produce" | "household";
};

export const sampleCatalog: readonly CatalogProduct[] = [
  { id: "ponni-rice", slug: "ponni-rice", nameEn: "Ponni rice", nameTa: "பொன்னி அரிசி", packSize: "1 kg", pricePaise: 7900, category: "pantry" },
  { id: "toor-dal", slug: "toor-dal", nameEn: "Toor dal", nameTa: "துவரம் பருப்பு", packSize: "500 g", pricePaise: 8900, category: "pantry" },
  { id: "tomatoes", slug: "tomatoes", nameEn: "Tomatoes", nameTa: "தக்காளி", packSize: "500 g", pricePaise: 2800, category: "produce" },
  { id: "bananas", slug: "bananas", nameEn: "Robusta bananas", nameTa: "பச்சை வாழைப்பழம்", packSize: "6 pcs", pricePaise: 4800, category: "produce" },
  { id: "dishwashing-bar", slug: "dishwashing-bar", nameEn: "Dishwashing bar", nameTa: "பாத்திரம் தேய்க்கும் சோப்பு", packSize: "200 g", pricePaise: 2500, category: "household" },
  { id: "handwash", slug: "handwash", nameEn: "Handwash refill", nameTa: "கை கழுவும் திரவம்", packSize: "200 mL", pricePaise: 4900, category: "household" }
];

const currencyFormats = {
  en: new Intl.NumberFormat("en-IN", { style: "currency", currency: "INR", minimumFractionDigits: 0 }),
  ta: new Intl.NumberFormat("ta-IN", { style: "currency", currency: "INR", minimumFractionDigits: 0 })
};

export function formatPrice(pricePaise: number, language: Language = "en") {
  return currencyFormats[language].format(pricePaise / 100);
}

function isRecord(input: unknown): input is Record<string, unknown> {
  return typeof input === "object" && input !== null && !Array.isArray(input);
}

function parseProduct(row: unknown): CatalogProduct {
  if (!isRecord(row)) throw new Error("Invalid catalog response");

  const { id, slug, name_en, name_ta, pack_size, price_paise, category } = row;
  if (
    typeof id !== "string" || typeof slug !== "string" ||
    typeof name_en !== "string" || typeof name_ta !== "string" ||
    typeof pack_size !== "string" || typeof price_paise !== "number" ||
    !Number.isSafeInteger(price_paise) || price_paise <= 0 ||
    (category !== "pantry" && category !== "produce" && category !== "household")
  ) {
    throw new Error("Invalid catalog response");
  }

  return { id, slug, nameEn: name_en, nameTa: name_ta, packSize: pack_size, pricePaise: price_paise, category };
}

export function createStorefrontClient({ url, publishableKey }: { url: string; publishableKey: string }) {
  const base = url.replace(/\/+$/, "");

  async function rpc(name: string, params: Record<string, string | number>): Promise<unknown> {
    const controller = new AbortController();
    const timeout = setTimeout(() => controller.abort(), 8_000);
    try {
      const response = await fetch(`${base}/rest/v1/rpc/${name}`, {
        method: "POST",
        headers: { apikey: publishableKey, "Content-Type": "application/json" },
        body: JSON.stringify(params),
        signal: controller.signal
      });
      if (!response.ok) throw new Error("ZooGet storefront request failed");
      return await response.json();
    } finally {
      clearTimeout(timeout);
    }
  }

  return {
    async getCatalog() {
      const rows = await rpc("storefront_catalog_v1", { p_hub_slug: cityCenterHubSlug });
      if (!Array.isArray(rows)) throw new Error("Invalid catalog response");
      return rows.map(parseProduct);
    },

    async checkServiceability(latitude: number, longitude: number) {
      if (!Number.isFinite(latitude) || Math.abs(latitude) > 90 ||
          !Number.isFinite(longitude) || Math.abs(longitude) > 180) return false;

      const rows = await rpc("check_serviceability_v1", { p_latitude: latitude, p_longitude: longitude });
      if (!Array.isArray(rows) || rows.length !== 1 || !isRecord(rows[0]) || typeof rows[0].serviceable !== "boolean") {
        throw new Error("Invalid delivery coverage response");
      }
      return rows[0].serviceable;
    }
  };
}
