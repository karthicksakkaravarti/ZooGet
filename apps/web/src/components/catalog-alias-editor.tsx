"use client";

import type { SupabaseClient } from "@supabase/supabase-js";
import type { Language } from "@zooget/core";
import { useEffect, useRef, useState, type FormEvent } from "react";
import { adminCopy } from "./admin-copy";

export const catalogAliasCopy = {
  en: {
    button: "Search aliases",
    heading: "Product search aliases",
    intro: "Add alternate names customers use to find this product. Enter one name per line, up to eight per language.",
    english: "English aliases",
    tamil: "Tamil aliases",
    save: "Save search aliases",
    saved: "Search aliases saved.",
    invalid: "Use distinct names of up to 80 characters, with at most eight per language.",
    stale: "This product changed while you were editing. Reload its aliases before trying again.",
    reload: "Reload aliases",
    loadError: "Product search aliases could not be loaded.",
    saveError: "The save could not be confirmed. Try saving the same aliases again."
  },
  ta: {
    button: "மாற்றுத் தேடல் பெயர்கள்",
    heading: "பொருளின் மாற்றுத் தேடல் பெயர்கள்",
    intro: "வாடிக்கையாளர்கள் இந்தப் பொருளைத் தேடப் பயன்படுத்தும் பிற பெயர்களைச் சேர்க்கவும். ஒரு வரிக்கு ஒரு பெயர், மொழிக்கு அதிகபட்சம் எட்டு பெயர்கள்.",
    english: "ஆங்கில மாற்றுப் பெயர்கள்",
    tamil: "தமிழ் மாற்றுப் பெயர்கள்",
    save: "மாற்றுத் தேடல் பெயர்களைச் சேமிக்கவும்",
    saved: "மாற்றுத் தேடல் பெயர்கள் சேமிக்கப்பட்டன.",
    invalid: "மொழிக்கு எட்டு வெவ்வேறு பெயர்கள் வரை சேர்க்கலாம். ஒவ்வொரு பெயரும் அதிகபட்சம் 80 எழுத்துகள்.",
    stale: "திருத்தும்போது இந்தப் பொருள் மாறிவிட்டது. மீண்டும் முயலும் முன் பெயர்களைப் புதுப்பிக்கவும்.",
    reload: "பெயர்களைப் புதுப்பிக்கவும்",
    loadError: "மாற்றுத் தேடல் பெயர்களை ஏற்ற முடியவில்லை.",
    saveError: "சேமிப்பை உறுதிப்படுத்த முடியவில்லை. அதே பெயர்களை மீண்டும் சேமிக்கவும்."
  }
};

type AliasSnapshot = { aliases_en: string[]; aliases_ta: string[]; revision: string };
type AliasLoad = { kind: "loading" | "error" | "forbidden" } | { kind: "ready"; data: AliasSnapshot };
type AliasFailure = "invalid" | "stale" | "forbidden" | "saveError";

const controlCharacter = /[\u0000-\u001f\u007f-\u009f]/u;

function distinctAliases(aliases: string[]) {
  return aliases.length <= 8
    && aliases.every((alias) => !!alias && [...alias].length <= 80 && !controlCharacter.test(alias))
    && new Set(aliases.map((alias) => alias.toLowerCase().normalize("NFC"))).size === aliases.length;
}

function parseAliasSnapshot(value: unknown): AliasSnapshot | undefined {
  if (!value || typeof value !== "object") return;
  const snapshot = value as Partial<AliasSnapshot>;
  const validAliases = (aliases: unknown): aliases is string[] => Array.isArray(aliases)
    && aliases.every((alias) => typeof alias === "string" && alias === alias.trim().normalize("NFC")) && distinctAliases(aliases);
  if (typeof snapshot.revision !== "string" || !/^[a-f\d]{8}(?:-[a-f\d]{4}){3}-[a-f\d]{12}$/i.test(snapshot.revision)
    || !validAliases(snapshot.aliases_en) || !validAliases(snapshot.aliases_ta)) return;
  return { aliases_en: snapshot.aliases_en, aliases_ta: snapshot.aliases_ta, revision: snapshot.revision };
}

function parseAliasLines(text: string) {
  const lines = text.split(/\r?\n/);
  if (lines.some((line) => controlCharacter.test(line))) return;
  const aliases = lines.map((line) => line.trim().normalize("NFC")).filter(Boolean);
  return distinctAliases(aliases) ? aliases : undefined;
}

type Props = {
  client: SupabaseClient;
  hubSlug: string;
  language: Language;
  productId: string;
  productName: string;
  close: () => void;
  onSaved: () => void;
};

export function CatalogAliasEditor({ client, hubSlug, language, productId, productName, close, onSaved }: Props) {
  const copy = catalogAliasCopy[language];
  const labels = adminCopy[language];
  const dialog = useRef<HTMLDialogElement>(null);
  const writing = useRef(false);
  const [result, setResult] = useState<AliasLoad>({ kind: "loading" });
  const [reload, setReload] = useState(0);
  const [saving, setSaving] = useState(false);
  const [failure, setFailure] = useState<AliasFailure>();

  useEffect(() => {
    if (dialog.current && !dialog.current.open) dialog.current.showModal();
  }, []);

  useEffect(() => {
    const controller = new AbortController();
    async function load() {
      try {
        const { data, error } = await client.rpc("admin_catalog_aliases_v1", { p_hub_slug: hubSlug, p_product_id: productId })
          .abortSignal(AbortSignal.any([controller.signal, AbortSignal.timeout(20_000)]));
        if (controller.signal.aborted) return;
        const snapshot = error ? undefined : parseAliasSnapshot(data);
        if (snapshot) setResult({ kind: "ready", data: snapshot });
        else setResult({ kind: error?.message === "forbidden" ? "forbidden" : "error" });
      } catch {
        if (!controller.signal.aborted) setResult({ kind: "error" });
      }
    }
    void load();
    return () => controller.abort();
  }, [client, hubSlug, productId, reload]);

  function reloadAliases() {
    setFailure(undefined);
    setResult({ kind: "loading" });
    setReload((current) => current + 1);
  }

  async function save(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    if (result.kind !== "ready" || writing.current || failure === "stale") return;
    const fields = new FormData(event.currentTarget);
    const en = parseAliasLines(String(fields.get("aliases_en") ?? ""));
    const ta = parseAliasLines(String(fields.get("aliases_ta") ?? ""));
    if (!en || !ta) {
      setFailure("invalid");
      return;
    }

    writing.current = true;
    setSaving(true);
    setFailure(undefined);
    try {
      const { data, error } = await client.rpc("admin_save_catalog_aliases_v1", {
        p_hub_slug: hubSlug, p_product_id: productId, p_expected_revision: result.data.revision,
        p_aliases_en: en, p_aliases_ta: ta
      }).abortSignal(AbortSignal.timeout(20_000));
      const snapshot = error ? undefined : parseAliasSnapshot(data);
      if (snapshot && JSON.stringify(snapshot.aliases_en) === JSON.stringify(en)
        && JSON.stringify(snapshot.aliases_ta) === JSON.stringify(ta)) onSaved();
      else if (error?.message === "stale_product") setFailure("stale");
      else if (error?.message === "invalid_catalog_aliases") setFailure("invalid");
      else if (error?.message === "forbidden" || error?.message === "mfa_required") setFailure("forbidden");
      else setFailure("saveError");
    } catch {
      setFailure("saveError");
    } finally {
      writing.current = false;
      setSaving(false);
    }
  }

  return <dialog ref={dialog} className="admin-product-dialog" aria-labelledby="catalog-alias-heading"
    onClose={close} onCancel={(event) => { if (writing.current) event.preventDefault(); }}>
    <div className="dialog-head">
      <h2 id="catalog-alias-heading">{copy.heading}</h2>
      <button type="button" className="quiet" disabled={saving} onClick={() => dialog.current?.close()}>{labels.close}</button>
    </div>
    <p><strong>{productName}</strong></p>
    {result.kind === "loading" && <p role="status">{labels.loading}</p>}
    {result.kind === "forbidden" && <p role="alert" className="error">{labels.errors.forbidden}</p>}
    {result.kind === "error" && <>
      <p role="alert" className="error">{copy.loadError}</p>
      <button type="button" className="quiet" onClick={reloadAliases}>{labels.retry}</button>
    </>}
    {result.kind === "ready" && <form className="admin-form" onSubmit={save}>
      <p className="admin-help" id="catalog-alias-intro">{copy.intro}</p>
      <div className="admin-fields">
        <label className="admin-field">{copy.english}
          <textarea name="aliases_en" lang="en" rows={5} maxLength={1_300} disabled={saving}
            aria-describedby="catalog-alias-intro" defaultValue={result.data.aliases_en.join("\n")} />
        </label>
        <label className="admin-field">{copy.tamil}
          <textarea name="aliases_ta" lang="ta" rows={5} maxLength={1_300} disabled={saving}
            aria-describedby="catalog-alias-intro" defaultValue={result.data.aliases_ta.join("\n")} />
        </label>
      </div>
      {failure && <p role="alert" className="admin-notice error">
        {failure === "forbidden" ? labels.errors.forbidden : copy[failure]}
      </p>}
      <div className="admin-save-row">
        {failure === "stale"
          ? <button type="button" className="quiet" onClick={reloadAliases}>{copy.reload}</button>
          : <button type="submit" className="primary" disabled={saving || failure === "forbidden"}>
            {saving ? labels.saving : copy.save}
          </button>}
      </div>
    </form>}
  </dialog>;
}
