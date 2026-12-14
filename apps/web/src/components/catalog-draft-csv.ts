import { isProductImageUrl } from "@zooget/core";
import { adminCategories, paiseFromRupees, type AdminCategory } from "./admin-model";

export const catalogDraftCsvHeader = "slug,name_en,name_ta,pack_size,category,price_rupees,image_url";
export const maxCatalogDraftCsvBytes = 1_048_576;
export const maxCatalogDraftCsvRows = 500;

export type CatalogDraftCsvRow = {
  slug: string;
  name_en: string;
  name_ta: string;
  pack_size: string;
  category: AdminCategory;
  price_paise: number;
  image_url: string | null;
};

export type CatalogDraftCsvError =
  | "file_too_large" | "invalid_header" | "invalid_csv" | "empty_catalog"
  | "too_many_rows" | "invalid_product" | "duplicate_slug" | "invalid_product_image";

type CsvFailure = { error: CatalogDraftCsvError; line: number };
type CsvRecord = { fields: string[]; line: number };

const headerFields = catalogDraftCsvHeader.split(",");

function* readCsvRecords(source: string): Generator<CsvRecord | CsvFailure> {
  let fields: string[] = [];
  let field = "";
  let state: "unquoted" | "quoted" | "closed" = "unquoted";
  let line = 1;
  let rowLine = line;

  for (let index = 0; index < source.length; index++) {
    const character = source[index];
    const newline = character === "\n" || character === "\r";
    const crlf = character === "\r" && source[index + 1] === "\n";

    if (state === "quoted") {
      if (character === '"') {
        if (source[index + 1] === '"') {
          field += '"';
          index++;
        } else {
          state = "closed";
        }
      } else {
        field += crlf ? "\r\n" : character;
        if (crlf) index++;
        if (newline) line++;
      }
      continue;
    }

    if (character === "," || newline) {
      fields.push(field);
      field = "";
      state = "unquoted";
      if (newline) {
        yield { fields, line: rowLine };
        fields = [];
        rowLine = ++line;
        if (crlf) index++;
      } else if (fields.length >= headerFields.length) {
        yield { error: rowLine === 1 ? "invalid_header" : "invalid_csv", line: rowLine };
        return;
      }
    } else if (state === "closed" || (character === '"' && field !== "")) {
      yield { error: "invalid_csv", line: rowLine };
      return;
    } else if (character === '"') {
      state = "quoted";
    } else {
      field += character;
    }
  }

  if (state === "quoted") {
    yield { error: "invalid_csv", line: rowLine };
  } else if (fields.length || field !== "" || state === "closed") {
    yield { fields: [...fields, field], line: rowLine };
  }
}

function isProductText(value: string, maxLength: number) {
  const length = [...value].length;
  return length > 0 && length <= maxLength && !/[\p{Cs}\u0000-\u0008\u000b\u000c\u000e-\u001f\u007f-\u009f]/u.test(value);
}

export function parseCatalogDraftCsv(source: string): { rows: CatalogDraftCsvRow[] } | CsvFailure {
  if (source.length > maxCatalogDraftCsvBytes || new TextEncoder().encode(source).length > maxCatalogDraftCsvBytes) {
    return { error: "file_too_large", line: 1 };
  }

  const records = readCsvRecords(source.replace(/^\uFEFF/, ""));
  const header = records.next();
  if (header.done) return { error: "invalid_header", line: 1 };
  if ("error" in header.value) return header.value;
  const headerValues = header.value.fields;
  if (headerValues.length !== headerFields.length ||
      headerFields.some((field, index) => field !== headerValues[index])) {
    return { error: "invalid_header", line: 1 };
  }

  const rows: CatalogDraftCsvRow[] = [];
  const slugs = new Set<string>();
  for (const record of records) {
    if ("error" in record) return record;
    const { fields, line } = record;
    if (fields.length === 1 && fields[0].trim() === "") continue;
    if (fields.length < headerFields.length - 1 || fields.length > headerFields.length) {
      return { error: "invalid_csv", line };
    }
    if (rows.length >= maxCatalogDraftCsvRows) return { error: "too_many_rows", line };

    const [slug, name_en, name_ta, pack_size, categoryField, price, image = ""] = fields.map(field => field.trim());
    const category = adminCategories.find(value => value === categoryField);
    const price_paise = paiseFromRupees(price);
    if (slug.length > 80 || !/^[a-z0-9]+(-[a-z0-9]+)*$/.test(slug) ||
        !isProductText(name_en, 120) || !isProductText(name_ta, 120) || !isProductText(pack_size, 60) ||
        !category || price_paise === null) {
      return { error: "invalid_product", line };
    }
    if (image && !isProductImageUrl(image)) return { error: "invalid_product_image", line };
    if (slugs.has(slug)) return { error: "duplicate_slug", line };

    slugs.add(slug);
    rows.push({ slug, name_en, name_ta, pack_size, category, price_paise, image_url: image || null });
  }

  return rows.length ? { rows } : { error: "empty_catalog", line: 2 };
}
