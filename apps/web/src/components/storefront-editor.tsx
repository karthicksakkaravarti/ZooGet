"use client";

import type { SupabaseClient } from "@supabase/supabase-js";
import { formatPrice, type Language } from "@zooget/core";
import { useEffect, useRef, useState } from "react";
import { adminCopy } from "./admin-copy";
import type { AdminProduct } from "./admin-model";
import { storefrontEditorCopy } from "./storefront-editor-copy";
import {
  bannerLimit, homeError, homeSections, homeThemes, maxPicks, move, readAdminProducts, readHome,
  readWriteResult, sameLayout, toggleSection, validBanner, validLayout, type HomeLayout, type HomeSnapshot
} from "./storefront-editor-model";
import { PhonePreview, ProductImage } from "./storefront-phone-preview";
import "./admin.css";
import "./storefront-editor.css";

type EditorState = { snapshot: HomeSnapshot; draft: HomeLayout; catalog: AdminProduct[] };
type Review = "publish" | "undo" | "refresh" | "discard";
type Issue = "loadError" | ReturnType<typeof homeError>;
type Labels = typeof storefrontEditorCopy.en;

export function StorefrontEditor({ client, hubSlug, language, onEditing }: {
  client: SupabaseClient; hubSlug: string; language: Language; onEditing: (dirty: boolean) => void;
}) {
  const t = storefrontEditorCopy[language];
  const [editor, setEditor] = useState<EditorState>();
  const [refresh, setRefresh] = useState(0);
  const [issue, setIssue] = useState<Issue>();
  const [notice, setNotice] = useState<"published" | "restored">();
  const [review, setReview] = useState<Review>();
  const [saving, setSaving] = useState(false);
  const controller = useRef<AbortController | null>(null);
  const writing = useRef(false);
  const dirty = !!editor && !sameLayout(editor.snapshot.layout, editor.draft);
  const blocked = saving || issue === "stale" || issue === "unknown";
  const canPublish = editor && dirty && validLayout(editor.draft) &&
    editor.draft.featuredIds.every(id => editor.catalog.some(row => row.id === id));

  useEffect(() => {
    if (!dirty) return;
    const warn = (event: BeforeUnloadEvent) => { event.preventDefault(); event.returnValue = true; };
    onEditing(true);
    window.addEventListener("beforeunload", warn);
    return () => {
      onEditing(false);
      window.removeEventListener("beforeunload", warn);
    };
  }, [dirty, onEditing]);

  useEffect(() => {
    const current = new AbortController();
    controller.current = current;
    const signal = AbortSignal.any([current.signal, AbortSignal.timeout(20_000)]);
    void (async () => {
      try {
        const args = { p_hub_slug: hubSlug };
        const [home, products] = await Promise.all([
          client.rpc("admin_home_v1", args).abortSignal(signal),
          client.rpc("admin_catalog_v1", args).abortSignal(signal)
        ]);
        if (current.signal.aborted) return;
        if ([home.error, products.error].some(error => error && homeError(error) === "forbidden")) {
          setIssue("forbidden");
          return;
        }
        const snapshot = !home.error && readHome(home.data);
        const catalog = !products.error && readAdminProducts(products.data);
        if (!snapshot || !catalog) return setIssue("loadError");
        setEditor({ snapshot, draft: snapshot.layout, catalog });
      } catch {
        if (!current.signal.aborted) setIssue("loadError");
      }
    })();
    return () => current.abort();
  }, [client, hubSlug, refresh]);

  function reload() {
    setEditor(undefined);
    setIssue(undefined);
    setNotice(undefined);
    setReview(undefined);
    setRefresh(value => value + 1);
  }

  function change(patch: Partial<HomeLayout>) {
    if (!editor || blocked) return;
    setIssue(undefined);
    setNotice(undefined);
    setEditor({ ...editor, draft: { ...editor.draft, ...patch } });
  }

  async function confirm() {
    const current = controller.current;
    if (!editor || !review || !current || current.signal.aborted || writing.current) return;
    if (review === "refresh") return reload();
    const { snapshot, draft, catalog } = editor;
    if (review === "discard") {
      change(snapshot.layout);
      setReview(undefined);
      return;
    }
    if (blocked || (review === "publish" ? !canPublish : !snapshot.canUndo)) return;
    writing.current = true;
    setSaving(true);
    setNotice(undefined);
    setIssue(undefined);
    try {
      const args = { p_hub_slug: hubSlug, p_expected_revision: snapshot.revision };
      const request = review === "publish"
        ? client.rpc("admin_publish_home_v1", { ...args, p_layout: draft })
        : client.rpc("admin_undo_home_v1", args);
      const { data, error } = await request.abortSignal(AbortSignal.any([current.signal, AbortSignal.timeout(20_000)]));
      if (current.signal.aborted) return;
      if (error) {
        const problem = homeError(error);
        if (problem === "forbidden") setEditor(undefined);
        setIssue(problem);
        return;
      }
      const next = readWriteResult(data, snapshot, review === "publish" ? draft : undefined);
      if (!next) return setIssue("unknown");
      setEditor({ snapshot: next, draft: next.layout, catalog });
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

  return <section className="admin-workspace home-editor" aria-labelledby="storefront-title">
    <header className="admin-section-heading">
      <div><h2 id="storefront-title">{t.title}</h2><p className="admin-help">{t.intro}</p></div>
      {(editor || issue) && <button className="quiet" type="button" disabled={saving}
        onClick={() => dirty ? setReview("refresh") : reload()}>{t.refresh}</button>}
    </header>
    {!editor && !issue && <p role="status">{adminCopy[language].loading}</p>}
    {issue && <p className="admin-notice error" role="alert">{t[issue]}</p>}
    {notice && <p className="admin-notice" role="status">{t[notice]}</p>}
    {editor && <>
      <div className="home-publish">
        <div className="admin-button-group">
          <span className="admin-listing admin-listing-on">{t.revision} {editor.snapshot.revision}</span>
          {dirty && <span className="admin-listing">{t.draft}</span>}
        </div>
        <div className="admin-button-group">
          {dirty && !blocked && <button className="quiet" type="button" onClick={() => setReview("discard")}>{t.discard}</button>}
          <button className="quiet" type="button" disabled={!editor.snapshot.canUndo || blocked}
            onClick={() => setReview("undo")}>{t.undo}</button>
          <button className="primary" type="button" disabled={!canPublish || blocked}
            onClick={() => setReview("publish")}>{t.publish}</button>
        </div>
      </div>
      <div className="home-studio">
        <fieldset className="home-controls" disabled={blocked}>
          <div className="admin-panel">
            <h3 id="home-theme">{t.theme}</h3>
            <div className="home-themes" role="group" aria-labelledby="home-theme">
              {homeThemes.map(theme => <button className="quiet" data-theme={theme} key={theme} type="button"
                aria-pressed={editor.draft.theme === theme} onClick={() => change({ theme })}>
                <span aria-hidden="true" />{t.themes[theme]}
              </button>)}
            </div>
            {(["bannerEn", "bannerTa"] as const).map(key => <label className="admin-field" key={key}>
              <span className="home-pair">{t[key]}<small>{Array.from(editor.draft[key]).length}/{bannerLimit}</small></span>
              <input lang={key === "bannerTa" ? "ta" : "en"} required value={editor.draft[key]}
                aria-invalid={!validBanner(editor.draft[key])}
                aria-describedby={!validBanner(editor.draft[key]) ? "banner-error" : undefined}
                onChange={event => change({ [key]: event.target.value })} />
            </label>)}
            {(!validBanner(editor.draft.bannerEn) || !validBanner(editor.draft.bannerTa)) &&
              <p id="banner-error" className="error" role="alert">{t.bannerError}</p>}
          </div>
          <div className="admin-panel">
            <h3>{t.order}</h3>
            <p className="admin-help">{t.fixed}</p>
            <ol className="home-rows">
              {[...editor.draft.sections, ...homeSections.filter(key => !editor.draft.sections.includes(key))].map((key, index) => {
                const enabled = editor.draft.sections.includes(key);
                return <li key={key} className="home-row">
                  <label className="admin-checkbox">
                    <input type="checkbox" checked={enabled} disabled={key === "products"}
                      onChange={() => change({ sections: toggleSection(editor.draft.sections, key) })} />
                    {t.sections[key]}
                  </label>
                  {key === "products" && <small className="admin-listing">{t.required}</small>}
                  {enabled && <OrderButtons labels={t} name={t.sections[key]} index={index}
                    total={editor.draft.sections.length} shift={step => change({ sections: move(editor.draft.sections, index, step) })} />}
                </li>;
              })}
            </ol>
          </div>
          <ProductPicker language={language} catalog={editor.catalog} picks={editor.draft.featuredIds}
            select={featuredIds => change({ featuredIds })} />
        </fieldset>
        <PhonePreview language={language} catalog={editor.catalog} layout={editor.draft} />
      </div>
      {review && <ReviewDialog action={review} labels={t} editor={editor} saving={saving}
        cancel={() => setReview(undefined)} confirm={confirm} />}
    </>}
  </section>;
}

function OrderButtons({ labels, name, index, total, shift }: {
  labels: Labels; name: string; index: number; total: number; shift: (step: -1 | 1) => void;
}) {
  return <div className="home-order">
    <button type="button" className="quiet" disabled={index === 0} aria-label={`${labels.up} · ${name}`}
      title={labels.up} onClick={() => shift(-1)}>↑</button>
    <button type="button" className="quiet" disabled={index === total - 1} aria-label={`${labels.down} · ${name}`}
      title={labels.down} onClick={() => shift(1)}>↓</button>
  </div>;
}

function ProductPicker({ catalog, language, picks, select }: {
  catalog: AdminProduct[]; language: Language; picks: string[]; select: (ids: string[]) => void;
}) {
  const [search, setSearch] = useState("");
  const [count, setCount] = useState(8);
  const t = storefrontEditorCopy[language];
  const labels = adminCopy[language];
  const needle = search.trim().toLowerCase();
  const listed = catalog.filter(item => item.enabled);
  const matches = listed.filter(item => !picks.includes(item.id) &&
    [item.name_en, item.name_ta, item.slug, item.pack_size].some(value => value.toLowerCase().includes(needle)));
  const name = (item?: AdminProduct) => item ? language === "ta" ? item.name_ta : item.name_en : t.unavailable;
  function product(item?: AdminProduct) {
    if (!item) return <strong className="error">{t.unavailable}</strong>;
    return <>
      <ProductImage product={item} />
      <div className="home-product-label"><strong>{name(item)}</strong>
        <small>{item.pack_size} · {formatPrice(item.price_paise, language)} · {item.slug}</small>
        {(!item.enabled || !item.available_units) && <small>{item.enabled ? t.noStock : labels.hidden}</small>}
      </div>
    </>;
  }

  return <div className="admin-panel">
    <div className="home-pair"><h3>{t.picks}</h3><span className="admin-listing">{picks.length}/{maxPicks}</span></div>
    <p className="admin-help">{t.picksHelp}</p>
    {!picks.some(id => listed.some(row => row.id === id && row.available_units > 0)) && <p className="admin-help">{t.noPicks}</p>}
    {picks.length > 0 && <ol className="home-rows home-chosen" aria-label={t.picks}>
      {picks.map((id, index) => {
        const item = catalog.find(row => row.id === id);
        return <li key={id} className="home-row">
          <span className="home-index">{index + 1}</span>
          {product(item)}
          <div className="home-commands">
            <OrderButtons labels={t} name={name(item)} index={index} total={picks.length} shift={step => select(move(picks, index, step))} />
            <button type="button" className="quiet" aria-label={`${t.remove} · ${name(item)}`}
              onClick={() => select(picks.filter(key => key !== id))}>{t.remove}</button>
          </div>
        </li>;
      })}
    </ol>}
    <input type="search" aria-label={labels.search} placeholder={labels.search} value={search}
      onChange={event => { setSearch(event.target.value); setCount(8); }} />
    {matches.length === 0 ? <p className="admin-help">{listed.length ? labels.noMatches : t.noListings}</p> :
      <ul className="home-rows home-matches" aria-label={labels.catalog}>
        {matches.slice(0, count).map(item => <li className="home-row" key={item.id}>
          {product(item)}
          <button type="button" className="quiet" disabled={picks.length >= maxPicks}
            aria-label={`${t.add} · ${name(item)} · ${item.pack_size}`} onClick={() => select([...picks, item.id])}>+ {t.add}</button>
        </li>)}
      </ul>}
    {matches.length > count && <button type="button" className="quiet" onClick={() => setCount(count + 8)}>{t.more}</button>}
  </div>;
}

function ReviewDialog({ action, editor, labels: t, saving, confirm, cancel }: {
  action: Review; editor: EditorState; labels: Labels; saving: boolean; confirm: () => void; cancel: () => void;
}) {
  const dialog = useRef<HTMLDialogElement>(null);
  useEffect(() => { dialog.current?.showModal(); }, []);
  const { snapshot, draft } = editor;
  return <dialog className="home-confirm" ref={dialog} aria-labelledby="home-confirm-title" onCancel={event => {
    event.preventDefault();
    if (!saving) cancel();
  }}>
    <h2 id="home-confirm-title">{action === "publish" ? t.publishConfirm : action === "undo" ? t.undoConfirm : t.discardConfirm}</h2>
    <p>{t.revision} {snapshot.revision}</p>
    {action === "publish" && <div className="admin-notice">
      <strong>{t.themes[draft.theme]}</strong>
      {draft.sections.includes("campaign") && <><p lang="en">{draft.bannerEn}</p><p lang="ta">{draft.bannerTa}</p></>}
      <p>{draft.sections.map(key => t.sections[key]).join(" → ")}</p>
      <p>{t.picks} · {draft.featuredIds.length}</p>
    </div>}
    {action === "undo" && <p>{t.undoHelp}</p>}
    <p>{action === "publish" || action === "undo" ? t.audience : t.discardHelp}</p>
    <div className="admin-save-row">
      <button type="button" className="quiet" disabled={saving} onClick={cancel}>{t.cancel}</button>
      <button type="button" className="primary" disabled={saving} onClick={confirm}>
        {saving ? t.publishing : action === "refresh" ? t.confirmRefresh : t[action]}
      </button>
    </div>
  </dialog>;
}
