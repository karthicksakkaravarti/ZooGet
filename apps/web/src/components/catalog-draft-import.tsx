"use client";

import type { PostgrestError, SupabaseClient } from "@supabase/supabase-js";
import { formatPrice, type Language } from "@zooget/core";
import { useEffect, useId, useRef, useState, type ChangeEvent } from "react";
import { adminCopy } from "./admin-copy";
import {
  catalogDraftCsvHeader, maxCatalogDraftCsvBytes, maxCatalogDraftCsvRows, parseCatalogDraftCsv,
  type CatalogDraftCsvError, type CatalogDraftCsvRow
} from "./catalog-draft-csv";
import "./catalog-draft-import.css";

type FileError = CatalogDraftCsvError | "unreadable_file" | "invalid_utf8";
type ImportError = "forbidden" | "mfa_required" | "catalog_import_conflict" | "invalid_catalog_import" | "unknown";
type ImportResult = { created: number; preserved: number };

export const catalogDraftImportCopy = {
  en: {
    open: "Import catalog drafts", close: "Close", file: "Catalog CSV file", template: "Download CSV template",
    intro: "Import hidden products with zero stock. An existing draft with the same details stays as it is.",
    limits: (count: number, mib: number) => `Use a UTF-8 CSV with up to ${count} products and a file size of ${mib} MiB. Photo links are optional.`,
    reading: "Validating the CSV…",
    preview: "Preview catalog drafts", photo: "Photo URL",
    line: (line: number) => `Line ${line}`,
    range: (start: number, end: number, count: number) => `Showing ${start}–${end} of ${count} drafts`,
    previous: "Previous rows", next: "Next rows", import: "Import hidden drafts", saving: "Importing drafts…",
    retry: "Retry same import",
    fileErrors: {
      file_too_large: "Choose a smaller CSV file.",
      invalid_header: "Use the columns and column order in the CSV template.",
      invalid_csv: "Check the commas and quotes on this line.",
      empty_catalog: "Add at least one product below the header.",
      too_many_rows: "Split the products into smaller CSV files.",
      invalid_product: "Check the product code, both names, pack size, category and a positive rupee price with up to two decimal places.",
      duplicate_slug: "Give each product a unique code in the file.",
      invalid_product_image: "Use a direct public HTTPS photo URL without a query or fragment, or leave it blank.",
      unreadable_file: "The file could not be read. Choose it again.",
      invalid_utf8: "Save the file as UTF-8 CSV and choose it again."
    } satisfies Record<FileError, string>,
    importErrors: {
      forbidden: "An active hub admin can import catalog drafts.",
      mfa_required: "Verify your staff sign-in before importing catalog drafts.",
      catalog_import_conflict: "A product code already has different details, is in use, or belongs to another hub. Review the code in Catalog and choose a corrected CSV.",
      invalid_catalog_import: "The hub could not accept this CSV. Check the product details and choose a corrected file.",
      unknown: "ZooGet could not confirm the import. Retry this same file to check which drafts are already present."
    } satisfies Record<ImportError, string>
  },
  ta: {
    open: "வரைவுப் பொருட்களை இறக்குமதி செய்", close: "மூடு", file: "பொருள் பட்டியல் CSV கோப்பு", template: "CSV மாதிரியைப் பதிவிறக்கு",
    intro: "பொருட்கள் இருப்பு இல்லாத மறைக்கப்பட்ட வரைவுகளாகச் சேர்க்கப்படும். அதே விவரங்களுடன் ஏற்கெனவே உள்ள வரைவுகள் மாறாது.",
    limits: (count: number, mib: number) => `${count} பொருட்கள் மற்றும் ${mib} MiB வரை உள்ள UTF-8 CSV கோப்பைப் பயன்படுத்தவும். பட இணைப்புகள் விருப்பத்திற்குரியவை.`,
    reading: "CSV கோப்பு சரிபார்க்கப்படுகிறது…",
    preview: "வரைவுப் பொருட்களின் முன்னோட்டம்", photo: "பட இணைப்பு",
    line: (line: number) => `வரி ${line}`,
    range: (start: number, end: number, count: number) => `${count} வரைவுகளில் ${start}–${end} காட்டப்படுகின்றன`,
    previous: "முந்தைய வரிசைகள்", next: "அடுத்த வரிசைகள்", import: "மறைக்கப்பட்ட வரைவுகளை இறக்குமதி செய்",
    saving: "வரைவுகள் இறக்குமதி செய்யப்படுகின்றன…", retry: "அதே இறக்குமதியை மீண்டும் முயல்",
    fileErrors: {
      file_too_large: "சிறிய CSV கோப்பைத் தேர்ந்தெடுக்கவும்.",
      invalid_header: "CSV மாதிரியில் உள்ள நெடுவரிசைகளையும் அவற்றின் வரிசையையும் பயன்படுத்தவும்.",
      invalid_csv: "இந்த வரியில் உள்ள காற்புள்ளிகளையும் மேற்கோள் குறிகளையும் சரிபார்க்கவும்.",
      empty_catalog: "தலைப்பு வரிக்குக் கீழே குறைந்தது ஒரு பொருளைச் சேர்க்கவும்.",
      too_many_rows: "பொருட்களைச் சிறிய CSV கோப்புகளாகப் பிரிக்கவும்.",
      invalid_product: "பொருள் குறியீடு, இரு மொழிப் பெயர்கள், பொதி அளவு, வகை மற்றும் இரண்டு தசம இடங்கள் வரை உள்ள நேர்மறை ரூபாய் விலையைச் சரிபார்க்கவும்.",
      duplicate_slug: "கோப்பில் ஒவ்வொரு பொருளுக்கும் தனித்த குறியீட்டைப் பயன்படுத்தவும்.",
      invalid_product_image: "கேள்வி அல்லது துண்டுப் பகுதி இல்லாத நேரடி பொது HTTPS பட இணைப்பை உள்ளிடவும் அல்லது காலியாக விடவும்.",
      unreadable_file: "கோப்பைப் படிக்க முடியவில்லை. அதை மீண்டும் தேர்ந்தெடுக்கவும்.",
      invalid_utf8: "கோப்பை UTF-8 CSV ஆகச் சேமித்து மீண்டும் தேர்ந்தெடுக்கவும்."
    } satisfies Record<FileError, string>,
    importErrors: {
      forbidden: "செயலில் உள்ள மைய நிர்வாகி வரைவுப் பொருட்களை இறக்குமதி செய்யலாம்.",
      mfa_required: "வரைவுப் பொருட்களை இறக்குமதி செய்யும் முன் ஊழியர் உள்நுழைவை உறுதிசெய்யுங்கள்.",
      catalog_import_conflict: "பொருள் குறியீட்டில் வேறு விவரங்கள் உள்ளன, அது பயன்பாட்டில் உள்ளது அல்லது வேறு மையத்தைச் சேர்ந்தது. பட்டியலில் குறியீட்டைச் சரிபார்த்து, திருத்திய CSV கோப்பைத் தேர்ந்தெடுக்கவும்.",
      invalid_catalog_import: "இந்த CSV கோப்பை மையம் ஏற்க முடியவில்லை. பொருள் விவரங்களைச் சரிபார்த்து, திருத்திய கோப்பைத் தேர்ந்தெடுக்கவும்.",
      unknown: "இறக்குமதியை ZooGet உறுதிசெய்ய முடியவில்லை. எந்த வரைவுகள் உள்ளன என்பதைச் சரிபார்க்க அதே கோப்பை மீண்டும் முயலவும்."
    } satisfies Record<ImportError, string>
  }
};

type FileSelection = { name: string } & (
  { state: "reading" } | { state: "invalid"; code: FileError; line?: number } |
  { state: "ready"; rows: CatalogDraftCsvRow[] }
);
type ImportFailure = { code: ImportError; slug?: string };
type ImportRequest = { p_hub_slug: string; p_products: CatalogDraftCsvRow[] };

const previewPageSize = 8;
const template = `data:text/csv;charset=utf-8,${encodeURIComponent(`${catalogDraftCsvHeader}\r\n`)}`;

function parseImportResult(value: unknown, rowCount: number): ImportResult | null {
  if (typeof value !== "object" || value === null) return null;
  const { created, preserved } = value as Record<string, unknown>;
  return typeof created === "number" && typeof preserved === "number" &&
    Number.isSafeInteger(created) && created >= 0 && Number.isSafeInteger(preserved) && preserved >= 0 &&
    created + preserved === rowCount ? { created, preserved } : null;
}

function importError(error: PostgrestError, status: number, rows: CatalogDraftCsvRow[]): ImportFailure {
  if (error.message === "mfa_required") return { code: "mfa_required" };
  if (error.message === "forbidden" || error.code === "42501" || status === 403 || status === 401) return { code: "forbidden" };
  if (error.code === "P0001" && (error.message === "catalog_import_conflict" || error.message === "invalid_catalog_import")) {
    return { code: error.message, slug: rows.find(row => row.slug === error.details)?.slug };
  }
  return { code: "unknown" };
}

export function CatalogDraftImport({ client, hubSlug, language, close, onImported }: {
  client: SupabaseClient;
  hubSlug: string;
  language: Language;
  close: () => void;
  onImported: (counts: ImportResult) => void;
}) {
  const labels = catalogDraftImportCopy[language];
  const catalog = adminCopy[language];
  const headingId = useId();
  const fileHelpId = useId();
  const previewHeadingId = useId();
  const dialog = useRef<HTMLDialogElement>(null);
  const [selection, setSelection] = useState<FileSelection>();
  const [page, setPage] = useState(0);
  const [saving, setSaving] = useState(false);
  const [failure, setFailure] = useState<ImportFailure>();
  const active = useRef(false);
  const reading = useRef(0);
  const importing = useRef(false);
  const pending = useRef<ImportRequest | undefined>(undefined);

  useEffect(() => {
    active.current = true;
    if (dialog.current && !dialog.current.open) dialog.current.showModal();
    return () => {
      active.current = false;
      ++reading.current;
    };
  }, []);

  async function selectFile(event: ChangeEvent<HTMLInputElement>) {
    if (importing.current || pending.current) return;
    const file = event.target.files?.[0];
    if (!file) return;
    // Let the operator choose a corrected local file under the same name.
    event.target.value = "";
    setFailure(undefined);
    setPage(0);
    const request = ++reading.current;
    setSelection({ state: "reading", name: file.name });
    if (file.size > maxCatalogDraftCsvBytes) {
      setSelection({ state: "invalid", name: file.name, code: "file_too_large" });
      return;
    }

    let bytes: ArrayBuffer;
    try {
      bytes = await file.arrayBuffer();
    } catch {
      if (active.current && reading.current === request) setSelection({ state: "invalid", name: file.name, code: "unreadable_file" });
      return;
    }
    if (!active.current || reading.current !== request) return;
    try {
      const parsed = parseCatalogDraftCsv(new TextDecoder("utf-8", { fatal: true }).decode(bytes));
      setSelection("error" in parsed ? { state: "invalid", name: file.name, code: parsed.error, line: parsed.line }
        : { state: "ready", name: file.name, rows: parsed.rows });
    } catch {
      setSelection({ state: "invalid", name: file.name, code: "invalid_utf8" });
    }
  }

  async function submit() {
    if (selection?.state !== "ready" || importing.current) return;
    const request = pending.current ?? { p_hub_slug: hubSlug, p_products: selection.rows };
    pending.current = request;
    importing.current = true;
    setSaving(true);
    setFailure(undefined);
    let counts: ImportResult | null = null;
    try {
      const { data, error, status } = await client.rpc("admin_import_catalog_drafts_v1", request)
        .abortSignal(AbortSignal.timeout(20_000));
      if (error) {
        const failed = importError(error, status, request.p_products);
        if (failed.code !== "unknown") pending.current = undefined;
        if (active.current) setFailure(failed);
      } else {
        counts = parseImportResult(data, request.p_products.length);
        if (counts) pending.current = undefined;
        else if (active.current) setFailure({ code: "unknown" });
      }
    } catch {
      if (active.current) setFailure({ code: "unknown" });
    } finally {
      importing.current = false;
      if (active.current) setSaving(false);
    }
    if (active.current && counts) onImported(counts);
  }

  const rows = selection?.state === "ready" ? selection.rows : [];
  const start = page * previewPageSize;
  const end = Math.min(start + previewPageSize, rows.length);
  const unsure = failure?.code === "unknown";
  const rejected = failure && !unsure;

  return <dialog ref={dialog} className="admin-product-dialog catalog-draft-import" aria-labelledby={headingId}
    onClose={close} onCancel={event => { if (importing.current) event.preventDefault(); }}>
    <header className="dialog-head">
      <h2 id={headingId}>{labels.open}</h2>
      <button type="button" className="quiet" disabled={saving} onClick={() => dialog.current?.close()}>{labels.close}</button>
    </header>
    <div className="admin-form">
      <p>{labels.intro}</p>
      <a className="catalog-draft-template" href={template} download="zooget-catalog-drafts.csv">{labels.template}</a>
      <label className="admin-field">{labels.file}
        <input type="file" accept=".csv,text/csv" aria-describedby={fileHelpId} onChange={selectFile} disabled={saving || unsure} />
      </label>
      <p id={fileHelpId} className="admin-help">{labels.limits(maxCatalogDraftCsvRows, maxCatalogDraftCsvBytes / (1024 * 1024))}</p>
      {selection && <p className="catalog-draft-name">{selection.name}</p>}
      {selection?.state === "reading" && <p role="status">{labels.reading}</p>}
      {selection?.state === "invalid" && <p role="alert" className="admin-notice error">
        {selection.line !== undefined && <><strong>{labels.line(selection.line)}</strong>{" · "}</>}{labels.fileErrors[selection.code]}
      </p>}
      {rows.length > 0 && <section className="catalog-draft-preview" aria-labelledby={previewHeadingId}>
        <h3 id={previewHeadingId}>{labels.preview}</h3>
        <p className="admin-help" role="status">{labels.range(start + 1, end, rows.length)}</p>
        <table className="catalog-draft-preview-table" aria-labelledby={previewHeadingId}>
          <thead><tr><th scope="col">{catalog.product}</th><th scope="col">{catalog.price}</th></tr></thead>
          <tbody>{rows.slice(start, end).map(row => <tr key={row.slug}>
            <td>
              <strong lang={language}>{language === "ta" ? row.name_ta : row.name_en}</strong>
              <span lang={language === "ta" ? "en" : "ta"}>{language === "ta" ? row.name_en : row.name_ta}</span>
              <code>{row.slug}</code>
              <span>{row.pack_size} · {catalog.categories[row.category]}</span>
              {row.image_url && <details><summary>{labels.photo}</summary><span>{row.image_url}</span></details>}
            </td>
            <td>{formatPrice(row.price_paise, language)}</td>
          </tr>)}</tbody>
        </table>
        {rows.length > previewPageSize && <div className="admin-button-group">
          <button type="button" className="quiet" disabled={page === 0} onClick={() => setPage(page - 1)}>{labels.previous}</button>
          <button type="button" className="quiet" disabled={end === rows.length} onClick={() => setPage(page + 1)}>{labels.next}</button>
        </div>}
      </section>}
      {failure && <p role="alert" className="admin-notice error">
        {failure.slug && <><strong>{failure.slug}</strong>{" · "}</>}{labels.importErrors[failure.code]}
      </p>}
      {rows.length > 0 && <div className="admin-save-row">
        {saving && <p role="status">{labels.saving}</p>}
        <button type="button" className="primary" disabled={saving || Boolean(rejected)} onClick={() => void submit()}>
          {unsure ? labels.retry : labels.import}
        </button>
      </div>}
    </div>
  </dialog>;
}
