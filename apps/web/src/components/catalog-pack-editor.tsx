"use client";

import type { SupabaseClient } from "@supabase/supabase-js";
import { formatPrice, type Language } from "@zooget/core";
import { useEffect, useRef, useState, type FormEvent } from "react";
import { adminCopy } from "./admin-copy";
import { maxCatalogValue, paiseFromRupees } from "./admin-model";

export const catalogPackCopy = {
  en: {
    button: "Pack details",
    intro: "Copy the printed price and approved label details for this exact pack. Shoppers can see the pack details. The evidence reference is for staff.",
    mrp: "Printed MRP (₹)", english: "English label details", tamil: "Tamil label details", evidence: "Pack evidence reference",
    evidenceHelp: "Use an internal code for the verified package label or supplier record.",
    save: "Save verified pack details", saved: "Pack details saved.",
    invalid: "Enter a printed MRP or label details in both languages. Use up to 1,000 characters per label and include an evidence reference.",
    conflict: "This MRP is below the listed price, an active approved item price with tax, or a price held for checkout.",
    required: "Enter the corrected printed MRP to update a pack with an existing MRP.",
    stale: "This listing changed while you were editing. Reload the current pack details before saving.",
    reload: "Reload pack details", loadError: "Pack details could not be loaded.",
    saveError: "The save could not be confirmed. Try saving the same pack details again."
  },
  ta: {
    button: "பொதியின் விவரங்கள்",
    intro: "இந்தப் பொதியில் அச்சிடப்பட்ட அதிகபட்ச விலையையும் சரிபார்த்த விவரங்களையும் சேர்க்கவும். பொதி விவரங்களை வாடிக்கையாளர்கள் பார்க்கலாம். ஆதாரக் குறியீடு பணியாளர்களுக்கு மட்டும்.",
    mrp: "அச்சிடப்பட்ட அதிகபட்ச விலை (₹)", english: "ஆங்கிலப் பொதி விவரங்கள்", tamil: "தமிழ்ப் பொதி விவரங்கள்", evidence: "பொதி ஆதாரக் குறியீடு",
    evidenceHelp: "சரிபார்த்த பொதி அல்லது வழங்குநர் பதிவின் உள் குறியீட்டைப் பயன்படுத்தவும்.",
    save: "சரிபார்த்த பொதி விவரங்களைச் சேமிக்கவும்", saved: "பொதி விவரங்கள் சேமிக்கப்பட்டன.",
    invalid: "அச்சிடப்பட்ட விலை அல்லது இரு மொழிகளிலும் பொதி விவரங்களை உள்ளிடவும். மொழிக்கு 1,000 எழுத்துகள் வரை உள்ளிடலாம். ஆதாரக் குறியீட்டையும் சேர்க்கவும்.",
    conflict: "இந்த அதிகபட்ச விலை பட்டியல் விலை, வரியுடன் கூடிய அங்கீகரிக்கப்பட்ட விலை அல்லது கூடையில் ஒதுக்கிய விலையை விடக் குறைவாக உள்ளது.",
    required: "ஏற்கெனவே விலை உள்ள பொதிக்குத் திருத்தப்பட்ட அச்சு விலையை உள்ளிடவும்.",
    stale: "திருத்தும்போது பட்டியல் மாறிவிட்டது. சேமிப்பதற்கு முன் தற்போதைய பொதி விவரங்களை ஏற்றவும்.",
    reload: "பொதி விவரங்களை ஏற்றவும்", loadError: "பொதி விவரங்களை ஏற்ற முடியவில்லை.",
    saveError: "சேமிப்பை உறுதிப்படுத்த முடியவில்லை. அதே விவரங்களை மீண்டும் சேமிக்கவும்."
  }
};

type PackFields = { printed_mrp_paise: number | null; label_en: string | null; label_ta: string | null; evidence_reference: string | null };
type PackSnapshot = PackFields & { price_paise: number; revision: string; verified_at: string | null };
type PackLoad = { kind: "loading" | "error" | "forbidden" } | { kind: "ready"; data: PackSnapshot };
type PackFailure = "invalid" | "conflict" | "required" | "stale" | "forbidden" | "saveError";

const evidenceCode = /^[A-Za-z0-9][A-Za-z0-9 ./_-]{0,119}$/;
const labelControls = /[\u0000-\u0008\u000b-\u001f\u007f-\u009f\p{Cs}]/u;

function validLabel(value: unknown): value is string | null {
  return value === null || (typeof value === "string" && value.length > 0 && [...value].length <= 1000
    && !labelControls.test(value) && value === value.trim().normalize("NFC"));
}

function validPrice(value: unknown): value is number {
  return typeof value === "number" && Number.isInteger(value) && value >= 1 && value <= maxCatalogValue;
}

function parsePackSnapshot(value: unknown): PackSnapshot | undefined {
  if (!value || typeof value !== "object") return;
  const { printed_mrp_paise: mrp, label_en: en, label_ta: ta, evidence_reference: evidence,
    price_paise: price, revision, verified_at: verified } = value as Partial<PackSnapshot>;
  if (!validPrice(price) || (mrp !== null && (!validPrice(mrp) || mrp < price))
    || !validLabel(en) || !validLabel(ta) || (en === null) !== (ta === null)
    || typeof revision !== "string" || !/^[a-f\d]{8}(?:-[a-f\d]{4}){3}-[a-f\d]{12}$/i.test(revision)) return;
  if (mrp === null && en === null) {
    if (evidence !== null || verified !== null) return;
  } else if (typeof evidence !== "string" || !evidenceCode.test(evidence) || evidence !== evidence.trim()
    || typeof verified !== "string" || !Number.isFinite(Date.parse(verified))) return;
  return { printed_mrp_paise: mrp, label_en: en, label_ta: ta, evidence_reference: evidence,
    price_paise: price, revision, verified_at: verified };
}

type Props = {
  client: SupabaseClient;
  hubSlug: string;
  language: Language;
  productId: string;
  productName: string;
  packSize: string;
  close: () => void;
  onSaved: () => void;
};

export function CatalogPackEditor({ client, hubSlug, language, productId, productName, packSize, close, onSaved }: Props) {
  const labels = adminCopy[language];
  const copy = catalogPackCopy[language];
  const dialog = useRef<HTMLDialogElement>(null);
  const writing = useRef(false);
  const [result, setResult] = useState<PackLoad>({ kind: "loading" });
  const [loadVersion, setLoadVersion] = useState(0);
  const [saving, setSaving] = useState(false);
  const [failure, setFailure] = useState<PackFailure>();

  useEffect(() => {
    if (dialog.current && !dialog.current.open) dialog.current.showModal();
  }, []);

  useEffect(() => {
    const controller = new AbortController();
    async function load() {
      try {
        const { data, error } = await client.rpc("admin_catalog_pack_v1", { p_hub_slug: hubSlug, p_product_id: productId })
          .abortSignal(AbortSignal.any([controller.signal, AbortSignal.timeout(20_000)]));
        if (controller.signal.aborted) return;
        const snapshot = error ? undefined : parsePackSnapshot(data);
        if (snapshot) setResult({ kind: "ready", data: snapshot });
        else setResult({ kind: error?.message === "forbidden" ? "forbidden" : "error" });
      } catch {
        if (!controller.signal.aborted) setResult({ kind: "error" });
      }
    }
    void load();
    return () => controller.abort();
  }, [client, hubSlug, productId, loadVersion]);

  function reload() {
    setResult({ kind: "loading" });
    setFailure(undefined);
    setLoadVersion((current) => current + 1);
  }

  async function save(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    if (result.kind !== "ready" || writing.current || failure === "stale" || failure === "forbidden") return;
    const fields = new FormData(event.currentTarget);
    const mrpText = String(fields.get("printed_mrp") ?? "").trim();
    const mrp = mrpText ? paiseFromRupees(mrpText) : null;
    const readLabel = (name: string) => String(fields.get(name) ?? "").replace(/\r\n/g, "\n").trim().normalize("NFC") || null;
    const en = readLabel("label_en");
    const ta = readLabel("label_ta");
    const evidence = String(fields.get("evidence_reference") ?? "").trim();
    if ((mrpText && mrp === null) || !validLabel(en) || !validLabel(ta) || (en === null) !== (ta === null)
      || (!mrp && !en) || !evidenceCode.test(evidence)) {
      setFailure("invalid");
      return;
    }
    if (mrp === null && result.data.printed_mrp_paise !== null) {
      setFailure("required");
      return;
    }
    if (mrp !== null && mrp < result.data.price_paise) {
      setFailure("conflict");
      return;
    }

    writing.current = true;
    setSaving(true);
    setFailure(undefined);
    try {
      const { data, error } = await client.rpc("admin_save_catalog_pack_v1", {
        p_hub_slug: hubSlug, p_product_id: productId, p_expected_revision: result.data.revision,
        p_printed_mrp_paise: mrp, p_label_en: en, p_label_ta: ta, p_evidence_reference: evidence
      }).abortSignal(AbortSignal.timeout(20_000));
      const snapshot = error ? undefined : parsePackSnapshot(data);
      if (snapshot && snapshot.printed_mrp_paise === mrp && snapshot.label_en === en && snapshot.label_ta === ta
        && snapshot.evidence_reference === evidence) onSaved();
      else if (error?.message === "stale_product") setFailure("stale");
      else if (error?.message === "printed_price_conflict") setFailure("conflict");
      else if (error?.message === "printed_price_required") setFailure("required");
      else if (error?.message === "invalid_catalog_pack" || error?.message === "invalid_printed_price") setFailure("invalid");
      else if (error?.message === "forbidden" || error?.message === "mfa_required") setFailure("forbidden");
      else setFailure("saveError");
    } catch {
      setFailure("saveError");
    } finally {
      writing.current = false;
      setSaving(false);
    }
  }

  return <dialog ref={dialog} className="admin-product-dialog" aria-labelledby="catalog-pack-heading"
    onClose={close} onCancel={(event) => { if (writing.current) event.preventDefault(); }}>
    <div className="dialog-head">
      <h2 id="catalog-pack-heading">{copy.button}</h2>
      <button type="button" className="quiet" disabled={saving} onClick={() => dialog.current?.close()}>{labels.close}</button>
    </div>
    <p><strong>{productName} · {packSize}</strong></p>
    {result.kind === "loading" && <p role="status">{labels.loading}</p>}
    {result.kind === "forbidden" && <p role="alert" className="error">{labels.errors.forbidden}</p>}
    {result.kind === "error" && <>
      <p role="alert" className="error">{copy.loadError}</p>
      <button type="button" className="quiet" onClick={reload}>{labels.retry}</button>
    </>}
    {result.kind === "ready" && <form className="admin-form" onSubmit={save}>
      <p className="admin-help">{copy.intro}</p>
      <label className="admin-field">{copy.mrp}
        <input name="printed_mrp" inputMode="decimal" maxLength={11} disabled={saving}
          defaultValue={result.data.printed_mrp_paise === null ? "" : (result.data.printed_mrp_paise / 100).toFixed(2)} />
        <span className="admin-help">{labels.price} · {formatPrice(result.data.price_paise, language)}</span>
      </label>
      <div className="admin-fields">
        <label className="admin-field">{copy.english}
          <textarea name="label_en" lang="en" rows={4} maxLength={2000} disabled={saving} defaultValue={result.data.label_en ?? ""} />
        </label>
        <label className="admin-field">{copy.tamil}
          <textarea name="label_ta" lang="ta" rows={4} maxLength={2000} disabled={saving} defaultValue={result.data.label_ta ?? ""} />
        </label>
      </div>
      <label className="admin-field">{copy.evidence}
        <input name="evidence_reference" maxLength={120} disabled={saving} required defaultValue={result.data.evidence_reference ?? ""} />
        <span className="admin-help">{copy.evidenceHelp}</span>
      </label>
      {failure && <p role="alert" className="admin-notice error">
        {failure === "forbidden" ? labels.errors.forbidden : copy[failure]}
      </p>}
      <div className="admin-save-row">
        {failure === "stale" ? <button type="button" className="quiet" onClick={reload}>{copy.reload}</button>
          : <button type="submit" className="primary" disabled={saving || failure === "forbidden"}>{saving ? labels.saving : copy.save}</button>}
      </div>
    </form>}
  </dialog>;
}
