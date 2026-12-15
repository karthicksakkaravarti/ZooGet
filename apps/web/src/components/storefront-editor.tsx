"use client";

import type { SupabaseClient } from "@supabase/supabase-js";
import { readStoreCatalog, type Language, type CatalogProduct } from "@zooget/core";
import { isStoreDesign, readStorePublication, type StoreDesign, type StorePublication } from "@zooget/core/store-design";
import { useEffect, useRef, useState } from "react";
import { adminCopy } from "./admin-copy";
import type { AdminProduct } from "./admin-model";
import { DesignTools } from "./design-tools";
import { addBlock, palette, place } from "./design-tools-model";
import { DraftMedia } from "./storefront-media";
import { storefrontEditorCopy } from "./storefront-editor-copy";
import { homeError, readAdminProducts } from "./storefront-editor-model";
import { PhonePreview } from "./storefront-phone-preview";
import "./admin.css";
import "./storefront-editor.css";

type EditorState = {
  snapshot: StorePublication; draft: StoreDesign; catalog: AdminProduct[]; products: CatalogProduct[];
  previous: StoreDesign[]; next: StoreDesign[];
};
type Review = "publish" | "undo" | "refresh" | "discard" | "review";
type Issue = "loadError" | "uploadError" | "fileError" | ReturnType<typeof homeError>;

// jsonb changes key order. Preserve array order, which carries the merchandising decisions.
function canonical(layout: StoreDesign) {
  return JSON.stringify(layout, (_, item) => item && typeof item === "object" && !Array.isArray(item)
    ? Object.fromEntries(Object.keys(item).sort().map(k => [k, item[k]])) : item);
}

export function StorefrontEditor({ client, hubSlug, language, onEditing }: {
  client: SupabaseClient; hubSlug: string; language: Language; onEditing: (dirty: boolean) => void;
}) {
  const t = storefrontEditorCopy[language];
  const [editor, renderEditor] = useState<EditorState>();
  // Several image decodes can finish before React renders. Each must extend the latest history.
  const latest = useRef<EditorState | undefined>(undefined);
  function setEditor(next: EditorState | undefined) {
    latest.current = next;
    renderEditor(next);
  }
  const [refresh, setRefresh] = useState(0);
  const [issue, setIssue] = useState<Issue>();
  const [notice, setNotice] = useState<"published" | "restored">();
  const [review, setReview] = useState<Review>();
  const [decoding, setDecoding] = useState(0);
  const [saving, setSaving] = useState(false);
  const [selected, setSelected] = useState("");
  const [tab, setTab] = useState("");
  const [media] = useState(() => new DraftMedia());
  const controller = useRef<AbortController | null>(null);
  const writing = useRef(false);
  const dirty = !!editor && canonical(editor.snapshot.layout) !== canonical(editor.draft);
  const blocked = saving || issue === "stale" || issue === "unknown";
  const valid = editor && isStoreDesign(editor.draft);
  const tabId = editor?.draft.tabs.find(item => item.id === tab)?.id || editor?.draft.defaultTabId || "";

  useEffect(() => {
    if (!dirty && !decoding) return;
    const warn = (event: BeforeUnloadEvent) => { event.preventDefault(); event.returnValue = true; };
    onEditing(true);
    window.addEventListener("beforeunload", warn);
    return () => {
      onEditing(false);
      window.removeEventListener("beforeunload", warn);
    };
  }, [dirty, decoding, onEditing]);

  useEffect(() => {
    const current = new AbortController();
    controller.current = current;
    const signal = AbortSignal.any([current.signal, AbortSignal.timeout(20_000)]);
    void (async () => {
      try {
        const args = { p_hub_slug: hubSlug };
        const [home, listings, available] = await Promise.all([
          client.rpc("admin_home_v2", args).abortSignal(signal),
          client.rpc("admin_catalog_v1", args).abortSignal(signal),
          client.rpc("storefront_catalog_v5", args).abortSignal(signal)
        ]);
        if (current.signal.aborted) return;
        if ([home.error, listings.error].some(error => error && homeError(error) === "forbidden"))
          return setIssue("forbidden");
        const snapshot = !home.error && readStorePublication(home.data);
        const catalog = !listings.error && readAdminProducts(listings.data);
        if (!snapshot || !catalog || available.error) return setIssue("loadError");
        const products = readStoreCatalog(available.data);
        setEditor({ snapshot, draft: snapshot.layout, catalog, products, previous: [], next: [] });
      } catch {
        if (!current.signal.aborted) setIssue("loadError");
      }
    })();
    return () => { current.abort(); media.prune([]); };
  }, [client, hubSlug, refresh, media]);

  function reset() {
    setIssue(undefined);
    setNotice(undefined);
    setReview(undefined);
    setSelected("");
    setTab("");
    media.prune([]);
  }

  function reload() {
    reset();
    setEditor(undefined);
    setRefresh(value => value + 1);
  }

  function change(draft: StoreDesign, direction?: "previous" | "next") {
    const editor = latest.current;
    if (!editor || blocked || writing.current || draft === editor.draft) return;
    setIssue(undefined);
    setNotice(undefined);
    const previous = direction === "previous" ? editor.previous.slice(0, -1) : [...editor.previous.slice(-49), editor.draft];
    const next = direction === "previous" ? [...editor.next, editor.draft] :
      direction === "next" ? editor.next.slice(0, -1) : [];
    media.prune([draft, ...previous, ...next]);
    setEditor({ ...editor, draft, previous, next });
  }

  function insert(id: string, gap: number, fromPalette: boolean) {
    if (!editor || blocked) return;
    const { draft } = editor;
    if (fromPalette) {
      const kind = palette.find(item => item === id);
      if (!kind) return;
      const key = crypto.randomUUID();
      const next = addBlock(draft, kind, key, gap);
      if (next === draft) return;
      change(next);
      setSelected(key);
    } else {
      const block = draft.blocks.find(item => item.id === id);
      if (!block) return;
      change({ ...draft, blocks: place(draft.blocks, block, gap) });
      setSelected(id);
    }
  }

  async function confirm() {
    const current = controller.current;
    if (!editor || !review || !current || current.signal.aborted || writing.current) return;
    if (review === "refresh") return reload();
    const { snapshot, draft } = editor;
    if (review === "discard") {
      reset();
      setEditor({ ...editor, draft: snapshot.layout, previous: [], next: [] });
      return;
    }
    if (review === "review" || blocked || (review === "publish" ? !dirty || !valid : !snapshot.canUndo)) return;
    writing.current = true;
    setSaving(true);
    setNotice(undefined);
    setIssue(undefined);
    try {
      if (review === "publish") {
        try {
          await media.publish(client, draft, current.signal);
        } catch {
          if (!current.signal.aborted) setIssue("uploadError");
          return;
        }
      }
      if (current.signal.aborted) return;
      const args = { p_hub_slug: hubSlug, p_expected_revision: snapshot.revision };
      const request = review === "publish"
        ? client.rpc("admin_publish_home_v2", { ...args, p_layout: draft })
        : client.rpc("admin_undo_home_v2", args);
      const { data, error } = await request.abortSignal(AbortSignal.any([current.signal, AbortSignal.timeout(20_000)]));
      if (current.signal.aborted) return;
      if (error) {
        const problem = homeError(error);
        if (problem === "forbidden") { reset(); setEditor(undefined); }
        setIssue(problem);
        return;
      }
      const next = readStorePublication(data);
      if (!next || next.revision !== snapshot.revision + 1 ||
          (review === "publish" && (!next.canUndo || canonical(next.layout) !== canonical(draft))))
        return setIssue("unknown");
      reset();
      setEditor({ ...editor, snapshot: next, draft: next.layout, previous: [], next: [] });
      setNotice(review === "publish" ? "published" : "restored");
    } catch {
      if (!current.signal.aborted) setIssue("unknown");
    } finally {
      writing.current = false;
      if (!current.signal.aborted) {
        setReview(undefined);
        setSaving(false);
      }
    }
  }

  const preview = editor && { language, layout: editor.draft, products: editor.products, media: media.url };
  return <section className="admin-workspace home-editor" aria-labelledby="storefront-title">
    <header className="admin-section-heading">
      <div><h2 id="storefront-title">{t.title}</h2><p className="admin-help">{t.intro}</p></div>
      <div className="admin-button-group">
        {(editor || issue) && <button className="quiet" type="button" disabled={saving}
          onClick={() => dirty || decoding > 0 ? setReview("refresh") : reload()}>{t.refresh}</button>}
        {editor && <><button className="quiet" type="button" disabled={decoding > 0} onClick={() => setReview("review")}>{t.review}</button>
          <button className="primary" type="button" disabled={!dirty || !valid || blocked || decoding > 0}
            onClick={() => setReview("publish")}>{t.publish}</button></>}
      </div>
    </header>
    {!editor && !issue && <p role="status">{adminCopy[language].loading}</p>}
    {issue && <p className="admin-notice error" role="alert">{t[issue]}</p>}
    {notice && <p className="admin-notice" role="status">{t[notice]}</p>}
    {editor && preview && <>
      <div className="home-publish">
        <div className="admin-button-group">
          <span className="admin-listing admin-listing-on">{t.revision} {editor.snapshot.revision}</span>
          {dirty && <span className="admin-listing">{t.draft}</span>}
        </div>
        <div className="admin-button-group">
          {(["previous","next"] as const).map(direction => <button key={direction} type="button" className="quiet"
            disabled={!editor[direction].length || blocked} title={t[direction]} aria-label={t[direction]}
            onClick={() => change(editor[direction].at(-1)!, direction)}>{direction === "previous" ? "↶" : "↷"}</button>)}
          {dirty && !blocked && <button className="quiet" type="button" onClick={() => setReview("discard")}>{t.discard}</button>}
          <button className="quiet" type="button" disabled={!editor.snapshot.canUndo || blocked || decoding > 0}
            onClick={() => setReview("undo")}>{t.undo}</button>
        </div>
      </div>
      {!valid && <p className="admin-notice error" role="alert">{t.invalid}</p>}
      <div className="studio-layout">
        <fieldset className="home-controls" disabled={blocked}>
          <DesignTools design={editor.draft} language={language} catalog={editor.catalog} onChange={change}
            tabId={tabId} onTab={setTab} selected={selected} onSelect={setSelected} media={media.url}
            loading={media.loading} upload={async (file, target) => {
              setDecoding(count => count + 1);
              try { await media.add(file, target, () => latest.current?.draft, change); }
              catch { setIssue("fileError"); throw new Error(t.fileError); }
              finally { setDecoding(count => count - 1); }
            }} />
        </fieldset>
        <PhonePreview {...preview} tabId={tabId} onTab={setTab} selected={selected} insert={insert}
          onSelect={id => {
            if (id === selected) { setSelected(""); requestAnimationFrame(() => setSelected(id)); }
            else setSelected(id);
          }} />
      </div>
      {review && <ReviewDialog action={review} editor={editor} language={language} saving={saving}
        media={media.url} cancel={() => setReview(undefined)} confirm={confirm} />}
    </>}
  </section>;
}

function ReviewDialog({ action, editor, language, saving, confirm, cancel, media }: {
  action: Review; editor: EditorState; language: Language; saving: boolean; confirm: () => void; cancel: () => void;
  media: (name: string) => string;
}) {
  const dialog = useRef<HTMLDialogElement>(null);
  useEffect(() => { dialog.current?.showModal(); }, []);
  const { snapshot, draft } = editor;
  const [tabId, setTab] = useState(draft.defaultTabId);
  const t = storefrontEditorCopy[language];
  const preview = action === "publish" || action === "review";
  return <dialog className="home-confirm" ref={dialog} aria-labelledby="home-confirm-title" data-preview={preview}
    onCancel={event => { event.preventDefault(); if (!saving) cancel(); }}>
    <div className="home-confirm-info">
      <h2 id="home-confirm-title">{action === "review" ? t.review : action === "publish" ?
        t.publishConfirm : action === "undo" ? t.undoConfirm : t.discardConfirm}</h2>
      <p>{t.revision} {snapshot.revision}</p>
      {preview && <div className="admin-notice">
        <strong>{draft.themes.find(item => item.id === draft.themeId)?.name}</strong>
        <p>{draft.tabs.map(tab => tab[language]).join(" · ")}</p>
      </div>}
      {action === "undo" && <p>{t.undoHelp}</p>}
      <p>{action === "review" ? t.previewNote : action === "publish" || action === "undo" ? t.audience : t.discardHelp}</p>
      {action === "publish" && [...draft.tabs,...draft.blocks].some(row => row.image) && <p>{t.imageNotice}</p>}
    </div>
    {preview && <PhonePreview language={language} layout={draft} products={editor.products} media={media}
      tabId={tabId} onTab={setTab} />}
    <div className="admin-save-row">
      <button type="button" className="quiet" disabled={saving} onClick={cancel}>{t.cancel}</button>
      {action !== "review" && <button type="button" className="primary" disabled={saving} onClick={confirm}>
        {saving ? t.publishing : action === "refresh" ? t.confirmRefresh : t[action]}
      </button>}
    </div>
  </dialog>;
}
