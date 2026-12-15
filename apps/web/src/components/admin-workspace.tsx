"use client";

import type { SupabaseClient } from "@supabase/supabase-js";
import { formatPrice, isProductImageUrl, maxProductImageUrlLength, type Language } from "@zooget/core";
import { useEffect, useRef, useState, type FormEvent } from "react";
import { AdminBoundaryMap } from "./admin-boundary-map";
import { adminCopy, type AdminLabels } from "./admin-copy";
import {
  adminCategories, adminError, coordinateFromInput, maxBoundaryPoints, paiseFromRupees,
  polygonFromPoints, productSlug, stockFromInput, type AdminArea, type AdminErrorCode,
  type AdminProduct, type Coordinates
} from "./admin-model";
import { CatalogAliasEditor, catalogAliasCopy } from "./catalog-alias-editor";
import { CatalogDraftImport, catalogDraftImportCopy } from "./catalog-draft-import";
import { CatalogPackEditor, catalogPackCopy } from "./catalog-pack-editor";
import { HubIcon } from "./hub-icon";
import { ProductImage } from "./storefront-phone-preview";
import "./admin.css";
import "./catalog-workspace.css";

type HubAdminProps = {
  client: SupabaseClient;
  language: Language;
  section: "catalog" | "delivery";
  hubSlug: string;
};
type SharedProps = Pick<HubAdminProps, "client" | "hubSlug"> & { labels: AdminLabels };
type LoadResult<T> = { state: "loading" | "error" | "forbidden" } | { state: "ready"; data: T };
type CatalogEditor = { kind: "product"; product: AdminProduct | null }
  | { kind: "aliases" | "pack"; product: AdminProduct } | { kind: "import" };
type CatalogSaved = "product" | "aliases" | "pack" | { created: number; preserved: number };

export function HubAdmin({ client, language, section, hubSlug }: HubAdminProps) {
  const props = { client, hubSlug, labels: adminCopy[language] };
  return section === "catalog" ? <CatalogWorkspace {...props} language={language} /> : <DeliveryWorkspace {...props} />;
}

function CatalogWorkspace({ client, hubSlug, labels, language }: SharedProps & { language: Language }) {
  const aliasCopy = catalogAliasCopy[language];
  const packCopy = catalogPackCopy[language];
  const [result, setResult] = useState<LoadResult<AdminProduct[]>>({ state: "loading" });
  const [refresh, setRefresh] = useState(0);
  const [search, setSearch] = useState("");
  const [listing, setListing] = useState<"allListings" | "enabled" | "hidden">("allListings");
  const [editor, setEditor] = useState<CatalogEditor>();
  const [saved, setSaved] = useState<CatalogSaved>();

  useEffect(() => {
    const controller = new AbortController();
    async function loadCatalog() {
      try {
        const { data, error } = await client.rpc("admin_catalog_v1", { p_hub_slug: hubSlug }).abortSignal(controller.signal);
        if (controller.signal.aborted) return;
        if (error?.message === "forbidden") setResult({ state: "forbidden" });
        else if (error || !Array.isArray(data)) setResult({ state: "error" });
        else setResult({ state: "ready", data: data as AdminProduct[] });
      } catch {
        if (!controller.signal.aborted) setResult({ state: "error" });
      }
    }
    void loadCatalog();
    return () => controller.abort();
  }, [client, hubSlug, refresh]);

  function reload() {
    setResult({ state: "loading" });
    setSaved(undefined);
    setRefresh((value) => value + 1);
  }

  function openEditor(product: AdminProduct | null) {
    setSaved(undefined);
    setEditor({ kind: "product", product });
  }

  function onSaved(product: AdminProduct) {
    setResult((current) => current.state === "ready" ? {
      state: "ready",
      data: [...current.data.filter((item) => item.id !== product.id), product]
        .sort((a, b) => a.name_en.localeCompare(b.name_en))
    } : current);
    if (editor?.kind === "product" && !editor.product) {
      setSearch("");
      setListing("allListings");
    }
    setEditor(undefined);
    setSaved("product");
  }

  function onImported(counts: { created: number; preserved: number }) {
    setEditor(undefined);
    setSearch("");
    setListing("allListings");
    reload();
    setSaved(counts);
  }

  function onDetailsSaved(kind: "aliases" | "pack") {
    setEditor(undefined);
    reload();
    setSaved(kind);
  }

  function openDetails(kind: "aliases" | "pack", product: AdminProduct) {
    setSaved(undefined);
    setEditor({ kind, product });
  }

  const needle = search.trim().toLowerCase();
  const items = result.state === "ready" ? result.data : [];
  const matches = items.filter(item => [item.name_en, item.name_ta, item.slug].some(part => part.toLowerCase().includes(needle)));
  const listed = matches.filter(item => item.enabled).length;
  const counts = { allListings: matches.length, enabled: listed, hidden: matches.length - listed };
  const filtered = listing === "allListings" ? matches : matches.filter(item => item.enabled === (listing === "enabled"));

  return <section className="admin-workspace catalog-workspace" aria-label={labels.catalog}>
    <header className="admin-section-heading">
      <div><h2>{labels.catalog}</h2><p className="admin-help">{labels.catalogIntro}</p></div>
      {result.state === "ready" && <div className="admin-button-group catalog-actions">
        <button type="button" className="quiet" aria-label={labels.refreshCatalog} title={labels.refreshCatalog} onClick={reload}>
          <HubIcon name="refresh" />
        </button>
        <button type="button" className="quiet" onClick={() => {
          setSaved(undefined);
          setEditor({ kind: "import" });
        }}><HubIcon name="upload" />{catalogDraftImportCopy[language].open}</button>
        <button type="button" className="primary" onClick={() => openEditor(null)}><HubIcon name="add" />{labels.addProduct}</button>
      </div>}
    </header>
    {saved && <p role="status" className="admin-notice">
      {typeof saved === "string"
        ? { product: labels.savedProduct, aliases: aliasCopy.saved, pack: packCopy.saved }[saved]
        : labels.importedDrafts(saved.created, saved.preserved)}
    </p>}
    {result.state === "loading" && <p role="status">{labels.loading}</p>}
    {result.state === "forbidden" && <p className="error" role="alert">{labels.errors.forbidden}</p>}
    {result.state === "error" && <div className="admin-panel">
      <p className="error" role="alert">{labels.catalogError}</p>
      <div><button type="button" className="quiet" onClick={reload}>{labels.retry}</button></div>
    </div>}
    {result.state === "ready" && (items.length === 0 ? <p className="catalog-empty"><HubIcon name="catalog" />{labels.emptyCatalog}</p> :
      <div className="catalog-panel">
        <div className="catalog-toolbar">
          <div className="catalog-filters" role="group" aria-label={labels.status}>
            {(["allListings", "enabled", "hidden"] as const).map(key => <button type="button" key={key}
              aria-pressed={listing === key} onClick={() => setListing(key)}>{labels[key]} <span>{counts[key]}</span></button>)}
          </div>
          <label className="catalog-search">
            <HubIcon name="search" />
            <input type="search" aria-label={labels.search} placeholder={labels.searchHint} value={search}
              onChange={event => setSearch(event.target.value)} />
          </label>
        </div>
        {filtered.length === 0 ? <div className="catalog-empty">
          <p role="status">{labels.noMatches}</p>
          <button type="button" className="quiet" onClick={() => { setSearch(""); setListing("allListings"); }}>{labels.clearSearch}</button>
        </div> :
          <table className="catalog-table" aria-label={labels.catalog}>
            <thead><tr><th scope="col">{labels.product}</th><th scope="col">{labels.category}</th>
              <th scope="col">{labels.price}</th><th scope="col">{labels.units}</th>
              <th scope="col">{labels.status}</th><th scope="col">{labels.actions}</th></tr></thead>
            <tbody>{filtered.map((item) => {
              const name = language === "ta" ? item.name_ta : item.name_en;
              return <tr key={item.id}>
                <td className="catalog-product">
                  <button type="button" onClick={() => openEditor(item)} aria-haspopup="dialog">
                    <ProductImage product={item} />
                    <span><strong>{name}</strong><small>{item.pack_size} · {item.slug}</small></span>
                  </button>
                </td>
                <td className="catalog-category">{labels.categories[item.category]}</td>
                <td className="catalog-number" data-mobile-label={labels.price}>{formatPrice(item.price_paise, language)}</td>
                <td className="catalog-number" data-mobile-label={labels.units}>
                  {item.available_units === 0 ? <span className="catalog-depleted">0 · {labels.outOfStock}</span> : item.available_units}
                </td>
                <td className="catalog-status"><span className={item.enabled ? "admin-listing admin-listing-on" : "admin-listing"}>
                  {item.enabled ? labels.enabled : labels.hidden}
                </span></td>
                <td className="catalog-manage"><div className="admin-button-group">
                  <button type="button" className="quiet" aria-label={`${labels.editProduct}: ${name}`} onClick={() => openEditor(item)}>
                    <HubIcon name="edit" />{labels.edit}
                  </button>
                  <button type="button" className="quiet" title={aliasCopy.button} aria-label={`${aliasCopy.button}: ${name}`} onClick={() => openDetails("aliases", item)}>
                    <HubIcon name="search" /><span>{aliasCopy.button}</span>
                  </button>
                  <button type="button" className="quiet" title={packCopy.button} aria-label={`${packCopy.button}: ${name}`} onClick={() => openDetails("pack", item)}>
                    <HubIcon name="catalog" /><span>{packCopy.button}</span>
                  </button>
                </div></td>
              </tr>;
            })}</tbody>
          </table>}
      </div>)}
    {editor?.kind === "product" && <ProductEditor client={client} hubSlug={hubSlug} labels={labels} language={language} product={editor.product}
      close={() => setEditor(undefined)} onSaved={onSaved} />}
    {editor?.kind === "aliases" && <CatalogAliasEditor client={client} hubSlug={hubSlug} language={language}
      productId={editor.product.id} productName={language === "ta" ? editor.product.name_ta : editor.product.name_en}
      close={() => setEditor(undefined)} onSaved={() => onDetailsSaved("aliases")} />}
    {editor?.kind === "pack" && <CatalogPackEditor client={client} hubSlug={hubSlug} language={language}
      productId={editor.product.id} productName={language === "ta" ? editor.product.name_ta : editor.product.name_en}
      packSize={editor.product.pack_size} close={() => setEditor(undefined)} onSaved={() => onDetailsSaved("pack")} />}
    {editor?.kind === "import" && <CatalogDraftImport client={client} hubSlug={hubSlug} language={language}
      close={() => setEditor(undefined)} onImported={onImported} />}
  </section>;
}

function ProductEditor({ client, hubSlug, labels, language, product, close, onSaved }: SharedProps & {
  language: Language;
  product: AdminProduct | null;
  close: () => void;
  onSaved: (product: AdminProduct) => void;
}) {
  const dialog = useRef<HTMLDialogElement>(null);
  const writing = useRef(false);
  const [saving, setSaving] = useState(false);
  const [error, setError] = useState<AdminErrorCode>();
  useEffect(() => {
    if (dialog.current && !dialog.current.open) dialog.current.showModal();
  }, []);

  async function submit(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    if (writing.current) return;
    const fields = new FormData(event.currentTarget);
    const read = (name: string) => String(fields.get(name) ?? "").trim();
    const nameEn = read("name_en");
    const slug = read("slug") || productSlug(nameEn);
    const price = paiseFromRupees(read("price"));
    const stock = stockFromInput(read("available_units"));
    const imageUrl = read("image_url");
    if (slug.length > 80 || !/^[a-z0-9]+(-[a-z0-9]+)*$/.test(slug) || price === null || stock === null ||
        !nameEn || !read("name_ta") || !read("pack_size")) {
      setError("invalid_product");
      return;
    }
    if (imageUrl && !isProductImageUrl(imageUrl)) {
      setError("invalid_product_image");
      return;
    }

    setError(undefined);
    writing.current = true;
    setSaving(true);
    try {
      const { data, error: failure } = await client.rpc("admin_save_product_v1", {
        p_hub_slug: hubSlug,
        p_product: {
          id: product?.id ?? null, revision: product?.revision ?? null, slug,
          name_en: nameEn, name_ta: read("name_ta"), pack_size: read("pack_size"), category: read("category"),
          price_paise: price, available_units: stock, enabled: fields.has("enabled"), image_url: imageUrl || null
        }
      });
      if (failure?.code === "23514" && failure.message.includes("catalog_listed_price_within_mrp")) setError("printed_price_conflict");
      else if (failure || !data) setError(adminError(failure?.message));
      else onSaved(data as AdminProduct);
    } catch {
      setError("unknown");
    } finally {
      writing.current = false;
      setSaving(false);
    }
  }

  return <dialog ref={dialog} className="admin-product-dialog catalog-edit" aria-labelledby="admin-product-heading"
    onClose={close} onCancel={(event) => { if (writing.current) event.preventDefault(); }}>
    <div className="dialog-head">
      {product && <ProductImage product={product} />}
      <div>
        <h2 id="admin-product-heading">{product ? labels.editProduct : labels.addProduct}</h2>
        {product && <p className="admin-help">{language === "ta" ? product.name_ta : product.name_en} · {product.pack_size}</p>}
      </div>
      <button type="button" className="quiet" aria-label={labels.close} title={labels.close} disabled={saving}
        onClick={() => dialog.current?.close()}><HubIcon name="close" /></button>
    </div>
    <form className="admin-form" onSubmit={submit}>
      <h3>{labels.productDetails}</h3>
      <div className="admin-fields">
        <label className="admin-field">{labels.nameEn}<input name="name_en" maxLength={120} required defaultValue={product?.name_en} disabled={saving} /></label>
        <label className="admin-field">{labels.nameTa}<input name="name_ta" lang="ta" maxLength={120} required defaultValue={product?.name_ta} disabled={saving} /></label>
        <label className="admin-field">{labels.pack}<input name="pack_size" maxLength={60} required placeholder={labels.packExample} defaultValue={product?.pack_size} disabled={saving} /></label>
        <label className="admin-field">{labels.category}
          <select name="category" defaultValue={product?.category ?? "pantry"} disabled={saving}>
            {adminCategories.map((category) => <option key={category} value={category}>{labels.categories[category]}</option>)}
          </select>
        </label>
      </div>
      <label className="admin-field">{labels.slug}
        <input name="slug" autoCapitalize="none" spellCheck={false} maxLength={80} placeholder={labels.slugExample}
          defaultValue={product?.slug} readOnly={!!product} disabled={saving} />
        {!product && <span className="admin-help">{labels.slugHelp}</span>}
      </label>
      <label className="admin-field">{labels.productImage}
        <input name="image_url" inputMode="url" autoCapitalize="none" spellCheck={false}
          aria-describedby="admin-product-image-help" maxLength={maxProductImageUrlLength}
          defaultValue={product?.image_url ?? undefined} disabled={saving} />
      </label>
      <p className="admin-help" id="admin-product-image-help">{labels.productImageHelp}</p>
      <h3>{labels.pricing}</h3>
      <div className="admin-fields">
        <label className="admin-field">{labels.price}
          <input name="price" inputMode="decimal" required maxLength={11} defaultValue={product ? (product.price_paise / 100).toFixed(2) : undefined} disabled={saving} />
        </label>
        <label className="admin-field">{labels.units}
          <input name="available_units" inputMode="numeric" maxLength={10} required defaultValue={product?.available_units ?? 0} disabled={saving} />
        </label>
      </div>
      <div className="catalog-visibility">
        <label className="admin-checkbox"><input type="checkbox" name="enabled" defaultChecked={product?.enabled ?? false} disabled={saving} />
          {labels.listProduct}
        </label>
        <p className="admin-help">{labels.listingNote}</p>
      </div>
      <div className="admin-save-row">
        {error && <p role="alert" className="admin-notice error">{labels.errors[error]}</p>}
        <button type="button" className="quiet" disabled={saving} onClick={() => dialog.current?.close()}>{labels.cancel}</button>
        <button type="submit" className="primary" disabled={saving}>{saving ? labels.saving : labels.saveProduct}</button>
      </div>
    </form>
  </dialog>;
}

function DeliveryWorkspace({ client, hubSlug, labels }: SharedProps) {
  const [result, setResult] = useState<LoadResult<AdminArea>>({ state: "loading" });
  const [refresh, setRefresh] = useState(0);

  useEffect(() => {
    const controller = new AbortController();
    async function loadArea() {
      try {
        const { data, error } = await client.rpc("admin_delivery_area_v1", { p_hub_slug: hubSlug }).abortSignal(controller.signal);
        if (controller.signal.aborted) return;
        if (error?.message === "forbidden") setResult({ state: "forbidden" });
        else if (error || !data) setResult({ state: "error" });
        else setResult({ state: "ready", data: data as AdminArea });
      } catch {
        if (!controller.signal.aborted) setResult({ state: "error" });
      }
    }
    void loadArea();
    return () => controller.abort();
  }, [client, hubSlug, refresh]);

  function reload() {
    setResult({ state: "loading" });
    setRefresh((value) => value + 1);
  }

  return <section className="admin-workspace" aria-label={labels.delivery}>
    <header className="admin-section-heading">
      <div><h2>{labels.delivery}</h2><p className="admin-help">{labels.deliveryIntro}</p></div>
    </header>
    {result.state === "loading" && <p role="status">{labels.loading}</p>}
    {result.state === "forbidden" && <p className="error" role="alert">{labels.errors.forbidden}</p>}
    {result.state === "error" && <div className="admin-panel">
      <p className="error" role="alert">{labels.areaError}</p>
      <div><button type="button" className="quiet" onClick={reload}>{labels.retry}</button></div>
    </div>}
    {result.state === "ready" && <>
      <AreaEditor client={client} hubSlug={hubSlug} labels={labels} area={result.data} reload={reload}
        onSaved={(data) => setResult({ state: "ready", data })} />
      <CoverageCheck key={result.data.revision} client={client} labels={labels} />
    </>}
  </section>;
}

type BoundaryPoint = { id: number; longitude: string; latitude: string };

function areaPoints(area: AdminArea): BoundaryPoint[] {
  return area.polygon?.coordinates[0].slice(0, -1).map(([longitude, latitude], id) => ({
    id, longitude: String(longitude), latitude: String(latitude)
  })) ?? [];
}

function AreaEditor({ client, hubSlug, labels, area, reload, onSaved }: SharedProps & {
  area: AdminArea;
  reload: () => void;
  onSaved: (area: AdminArea) => void;
}) {
  const [saved, setSaved] = useState(area);
  const [vertices, setVertices] = useState(() => areaPoints(area));
  const [enabled, setEnabled] = useState(area.enabled);
  const [saving, setSaving] = useState(false);
  const [notice, setNotice] = useState<"saved" | AdminErrorCode>();
  const writing = useRef(false);
  const nextId = useRef(maxBoundaryPoints);
  const points = vertices.map((vertex): Coordinates | null => {
    const longitude = coordinateFromInput(vertex.longitude, 180);
    const latitude = coordinateFromInput(vertex.latitude, 90);
    return longitude !== null && latitude !== null ? [longitude, latitude] : null;
  });
  const polygon = polygonFromPoints(points);
  const canAdd = vertices.length < maxBoundaryPoints && !saving;

  function addVertex(point?: Coordinates) {
    const id = nextId.current++;
    setVertices((current) => current.length >= maxBoundaryPoints ? current : [
      ...current, { id, longitude: point ? String(point[0]) : "", latitude: point ? String(point[1]) : "" }
    ]);
  }

  function changeVertex(id: number, part: "longitude" | "latitude", value: string) {
    setVertices((current) => current.map((vertex) => vertex.id === id ? { ...vertex, [part]: value } : vertex));
  }

  async function submit(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    if (writing.current) return;
    if (!polygon) {
      setNotice("invalid_polygon");
      return;
    }
    writing.current = true;
    setSaving(true);
    setNotice(undefined);
    try {
      const { data, error } = await client.rpc("admin_save_delivery_area_v1", {
        p_hub_slug: hubSlug, p_area: { polygon, enabled, revision: saved.revision }
      });
      if (error || !data) setNotice(adminError(error?.message));
      else {
        const updated = data as AdminArea;
        setSaved(updated);
        setVertices(areaPoints(updated));
        setEnabled(updated.enabled);
        setNotice("saved");
        onSaved(updated);
      }
    } catch {
      setNotice("unknown");
    } finally {
      writing.current = false;
      setSaving(false);
    }
  }

  return <form className="admin-panel" onSubmit={submit}>
    <div className="admin-section-heading">
      <div><h3>{labels.boundary}</h3><p className="admin-help">{labels.boundaryHint}</p></div>
      <span className={saved.enabled ? "admin-listing admin-listing-on" : "admin-listing"}>{saved.enabled ? labels.areaActive : labels.areaClosed}</span>
    </div>
    {saved.legacy_active_zones > 0 && <p className="admin-notice" role="status">{labels.legacyNotice}</p>}
    <AdminBoundaryMap points={points} labels={labels} canAdd={canAdd} onAdd={addVertex} />
    <div className="admin-section-heading">
      <h3>{labels.points}</h3>
      <div className="admin-button-group">
        <button type="button" className="quiet" onClick={() => addVertex()} disabled={!canAdd}>{labels.addPoint}</button>
        <button type="button" className="quiet" onClick={() => setVertices((current) => current.slice(0, -1))}
          disabled={saving || !vertices.length}>{labels.undoPoint}</button>
        <button type="button" className="quiet" onClick={() => setVertices([])} disabled={saving || !vertices.length}>{labels.clearPoints}</button>
      </div>
    </div>
    {vertices.length > 0 && <ol className="admin-boundary-points">{vertices.map((vertex, index) =>
      <li className="admin-boundary-point" key={vertex.id}>
        <span>{labels.point} {index + 1}</span>
        <label className="admin-field">{labels.latitude}<input inputMode="decimal" required value={vertex.latitude} disabled={saving}
          onChange={(event) => changeVertex(vertex.id, "latitude", event.target.value)} /></label>
        <label className="admin-field">{labels.longitude}<input inputMode="decimal" required value={vertex.longitude} disabled={saving}
          onChange={(event) => changeVertex(vertex.id, "longitude", event.target.value)} /></label>
        <button type="button" className="quiet" aria-label={`${labels.removePoint} ${labels.point} ${index + 1}`} disabled={saving}
          onClick={() => setVertices((current) => current.filter((point) => point.id !== vertex.id))}>{labels.removePoint}</button>
      </li>
    )}</ol>}
    <div>
      <label className="admin-checkbox">
        <input type="checkbox" checked={enabled} onChange={(event) => setEnabled(event.target.checked)}
          disabled={saving || saved.legacy_active_zones > 0} />
        {labels.enableArea}
      </label>
      <p className="admin-help">{labels.areaConfirm}</p>
    </div>
    {notice && <p className={notice === "saved" ? "admin-notice" : "admin-notice error"} role={notice === "saved" ? "status" : "alert"}>
      {notice === "saved" ? labels.savedArea : labels.errors[notice]}
    </p>}
    <div className="admin-save-row">
      {(notice === "stale_area" || notice === "unknown") && <button type="button" className="quiet" disabled={saving} onClick={reload}>
        {labels.reloadArea}
      </button>}
      <button type="submit" className="primary" disabled={saving}>{saving ? labels.saving : labels.saveArea}</button>
    </div>
  </form>;
}

function CoverageCheck({ client, labels }: Pick<SharedProps, "client" | "labels">) {
  const [latitude, setLatitude] = useState("");
  const [longitude, setLongitude] = useState("");
  const [result, setResult] = useState<"checking" | "pointCovered" | "pointOutside" | "coverageError" | "locationUnavailable" | "invalidLocation">();
  const checking = useRef(false);

  async function check(lat: number, lng: number) {
    try {
      const { data, error } = await client.rpc("check_serviceability_v1", { p_latitude: lat, p_longitude: lng });
      const serviceable = Array.isArray(data) && data.length === 1 ? data[0]?.serviceable : undefined;
      if (error || typeof serviceable !== "boolean") setResult("coverageError");
      else setResult(serviceable ? "pointCovered" : "pointOutside");
    } catch {
      setResult("coverageError");
    } finally {
      checking.current = false;
    }
  }

  function submit(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    if (checking.current) return;
    const lat = coordinateFromInput(latitude, 90);
    const lng = coordinateFromInput(longitude, 180);
    if (lat === null || lng === null) {
      setResult("invalidLocation");
      return;
    }
    checking.current = true;
    setResult("checking");
    void check(lat, lng);
  }

  function checkCurrentLocation() {
    if (checking.current) return;
    if (!navigator.geolocation) {
      setResult("locationUnavailable");
      return;
    }
    checking.current = true;
    setResult("checking");
    navigator.geolocation.getCurrentPosition(({ coords }) => {
      setLatitude(String(coords.latitude));
      setLongitude(String(coords.longitude));
      void check(coords.latitude, coords.longitude);
    }, () => {
      checking.current = false;
      setResult("locationUnavailable");
    }, { timeout: 10_000, maximumAge: 30_000 });
  }

  const busy = result === "checking";
  const checkError = result === "coverageError" || result === "locationUnavailable" || result === "invalidLocation";

  return <form className="admin-panel" onSubmit={submit}>
    <div><h3>{labels.coverage}</h3><p className="admin-help">{labels.coverageHint}</p></div>
    <div className="admin-fields">
      <label className="admin-field">{labels.latitude}<input value={latitude} placeholder="9.37" inputMode="decimal" required disabled={busy}
        onChange={(event) => { setLatitude(event.target.value); setResult(undefined); }} /></label>
      <label className="admin-field">{labels.longitude}<input value={longitude} placeholder="78.83" inputMode="decimal" required disabled={busy}
        onChange={(event) => { setLongitude(event.target.value); setResult(undefined); }} /></label>
    </div>
    {result && <p className={checkError ? "admin-notice error" : "admin-notice"} role={checkError ? "alert" : "status"}>{labels[result]}</p>}
    <div className="admin-button-group">
      <button type="submit" className="primary" disabled={busy}>{labels.check}</button>
      <button type="button" className="quiet" disabled={busy} onClick={checkCurrentLocation}>{labels.currentLocation}</button>
    </div>
  </form>;
}
