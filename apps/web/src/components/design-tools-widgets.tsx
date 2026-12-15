import { useRef, useState, type DragEvent, type ReactNode } from "react";
import { formatPrice, type Language } from "@zooget/core";
import type { Tab } from "@zooget/core/store-design";
import { adminCopy } from "./admin-copy";
import type { AdminProduct } from "./admin-model";
import { ProductImage } from "./storefront-product-image";
import { toolCopy, type ToolLabels } from "./design-tools-copy";
import { pickerLimit, placeProduct, validLabel } from "./design-tools-model";

const icons = {
  blocks: "M3 4h18v5H3z M3 13h7v7H3z M14 13h7v7h-7z",
  themes: "M12 3a9 9 0 1 0 0 18c3 0-1-5 3-5h3c5 0 4-13-6-13ZM7 10h.1M11 7h.1M16 8h.1M18 12h.1",
  search: "M17 10a7 7 0 1 1-14 0 7 7 0 1 1 14 0ZM15 15l6 6",
  tabs: "M2 7h5v8H2z M10 7h4v8h-4z M17 7h5v8h-5z M2 18h5",
  campaign: "M3 9h5l12-5v16L8 15H3z M8 9v6 M6 15l2 6h3l-2-5",
  banner: "M3 4h18v16H3z M3 17l5-5 4 4 4-5 5 5 M14 8h.1",
  collections: "M3 5h7v5H3z M14 5h7v5h-7z M3 14h7v5H3z M14 14h7v5h-7z",
  shelf: "M3 5h7v14H3z M14 5h7v14h-7z M3 14h7 M14 14h7",
  grid: "M3 3h7v7H3z M14 3h7v7h-7z M3 14h7v7H3z M14 14h7v7h-7z",
  text: "M4 7V4h16v3M12 4v16m-4 0h8",
  spacer: "M3 3h18M3 21h18M12 7v10M9 10l3-3 3 3M9 14l3 3 3-3",
  up: "M6 15l6-6 6 6", down: "M6 9l6 6 6-6",
  hide: "M2 12q10-16 20 0-10 16-20 0ZM15 12a3 3 0 1 1-6 0 3 3 0 1 1 6 0Z",
  show: "M3 3l18 18M9 5q7-3 13 7l-3 4M5 7l-3 5q7 10 14 7",
  upload: "M12 16V3m-5 5 5-5 5 5M4 14v5a2 2 0 0 0 2 2h12a2 2 0 0 0 2-2v-5",
  add: "M5 12h14M12 5v14", remove: "M5 7h14m-10-3h6M6 7l1 14h10l1-14M10 11v6m4-6v6",
  duplicate: "M9 9h11v11H9zM5 15H3V3h12v2", close: "M6 6l12 12M18 6L6 18",
  grip: "M9 6h.1M15 6h.1M9 12h.1M15 12h.1M9 18h.1M15 18h.1",
  check: "m5 12 5 5L20 6"
};
export function Glyph({ name, size = 17 }: { name: keyof typeof icons; size?: number }) {
  return <svg width={size} height={size} fill="none" viewBox="0 0 24 24" stroke="currentColor"
    strokeWidth={name === "grip" ? 3.5 : 1.8} strokeLinecap="round" strokeLinejoin="round" aria-hidden="true">
    <path d={icons[name]} />
  </svg>;
}

type DragType = "block" | "kind" | "theme" | "tab" | "pick" | "product";
const mime = (type: DragType) => "application/x-zooget-" + (type === "kind" ? "block-kind" : type + "-id");
function locked(event: DragEvent) {
  return !!event.currentTarget.closest("fieldset[disabled]");
}

export function drag(event: DragEvent, type: DragType, id: string) {
  if (locked(event)) return event.preventDefault();
  event.dataTransfer.effectAllowed = type === "kind" || type === "product" ? "copy" : "move";
  event.dataTransfer.setData(mime(type), id);
}

// The same drop gaps support moving a row and inserting an item from a palette.
export function DropRow({ type, index, insert, children, end = false }: {
  type: "block" | "theme" | "tab" | "pick"; index: number; end?: boolean;
  insert: (id: string, gap: number, fromPalette: boolean) => void; children: ReactNode;
}) {
  const [edge, setEdge] = useState("");
  function target(e: DragEvent<HTMLDivElement>, drop: boolean) {
    const added = type === "block" ? "kind" : type === "pick" ? "product" : undefined;
    const source = added && e.dataTransfer.types.includes(mime(added)) ? added : type;
    if (locked(e) || !e.dataTransfer.types.includes(mime(source))) return;
    e.preventDefault();
    e.stopPropagation();
    const rect = e.currentTarget.getBoundingClientRect();
    const below = !end && e.clientY > (rect.top + rect.bottom) / 2;
    e.dataTransfer.dropEffect = source === added ? "copy" : "move";
    if (drop) {
      const id = e.dataTransfer.getData(mime(source));
      setEdge("");
      if (id) insert(id, index + Number(below), source === added);
    } else {
      setEdge(below ? "after" : "before");
    }
  }
  return <div className="dt-drop" data-edge={edge} onDragOver={e => target(e, false)}
    onDragLeave={e => { if (!(e.relatedTarget instanceof Node) || !e.currentTarget.contains(e.relatedTarget)) setEdge(""); }}
    onDrop={e => target(e, true)}>{children}</div>;
}

export function OrderRow({ type, id, name, index, total, t, move, children }: {
  type: "block" | "theme" | "tab" | "pick"; id: string; name: string; index: number; total: number;
  t: ToolLabels; move: (id: string, gap: number) => void; children: ReactNode;
}) {
  return <div className="dt-row">
    <span className="dt-grip" draggable onDragStart={e => drag(e, type, id)} title={t.drag}><Glyph name="grip" /></span>
    {children}
    <div className="dt-arrows">
      <button type="button" aria-label={t.up + " · " + name} title={t.up} disabled={!index}
        onClick={() => move(id, index - 1)}><Glyph name="up" /></button>
      <button type="button" aria-label={t.down + " · " + name} title={t.down} disabled={index >= total - 1}
        onClick={() => move(id, index + 2)}><Glyph name="down" /></button>
    </div>
  </div>;
}

export function LabelField({ name, value, change, limit, required = false, t, lang }: {
  name: string; value: string; change: (value: string) => void; limit: number;
  required?: boolean; t: ToolLabels; lang?: Language;
}) {
  const valid = validLabel(value, limit, required);
  return <label className="dt-field">
    <span>{name}<small>{Array.from(value).length}/{limit}</small></span>
    <input type="text" lang={lang} value={value} aria-invalid={!valid} aria-required={required}
      placeholder={required ? undefined : t.optional} onChange={e => change(e.target.value)} />
    {!valid && <small className="dt-error">{t.letters}</small>}
  </label>;
}

export function ColorField({ name, value, fallback, change, t }: {
  name: string; value: string; fallback?: string; change: (value: string) => void; t: ToolLabels;
}) {
  const [typing, setTyping] = useState<string>();
  const current = value || fallback || "#FFFFFF";
  const valid = (text: string) => /^#[0-9a-f]{6}$/i.test(text);
  return <div className="dt-field">
    <span>{name}</span>
    <div className="dt-color">
      <input type="color" aria-label={name} value={current} onChange={event => change(event.target.value)} />
      <input type="text" aria-label={name + " HEX"} spellCheck={false} value={typing ?? value}
        maxLength={7} placeholder={t.inherit} onBlur={() => setTyping(undefined)}
        onChange={event => {
          const text = event.target.value;
          setTyping(text);
          const color = text.startsWith("#") ? text : "#" + text;
          if (valid(color)) change(color);
          else if (!text && fallback) change("");
        }} />
      {value && fallback && <button type="button" title={t.inherit} aria-label={t.inherit + " · " + name}
        onClick={() => change("")}><Glyph name="close" size={14} /></button>}
    </div>
    {typing && !valid(typing.startsWith("#") ? typing : "#" + typing) && <small className="dt-error">{t.colorError}</small>}
  </div>;
}

export function RangeField({ label, value, min, max, change }: {
  label: string; value: number; min: number; max: number; change: (size: number) => void;
}) {
  return <label className="dt-field"><span>{label}<b>{value} pt</b></span>
    <input type="range" min={min} max={max} step={1} value={value} onChange={event => change(event.target.valueAsNumber)} />
  </label>;
}

export type MediaProps = { upload: (file: File) => Promise<string>; media: (filename: string) => string };
export function Picture({ image, t, change, upload, media }: MediaProps & {
  image: string; t: ToolLabels; change: (file: string) => void;
}) {
  const [busy, setBusy] = useState(false);
  const [over, setOver] = useState(false);
  const [error, setError] = useState("");
  const fileInput = useRef<HTMLInputElement>(null);
  const latest = useRef(change);
  const sending = useRef(false);
  latest.current = change;
  async function choose(file?: File) {
    if (!file || sending.current) return;
    sending.current = true;
    setBusy(true);
    setError("");
    try {
      const filename = await upload(file);
      if (!media(filename)) throw new Error(t.uploadFailed);
      if (fileInput.current) latest.current(filename);
    } catch (failure) {
      setError(failure instanceof Error ? failure.message : t.uploadFailed);
    } finally {
      sending.current = false;
      setBusy(false);
    }
  }
  const url = image && media(image);
  return <div className="dt-image" data-over={over} aria-busy={busy}
    onDragOver={e => { if (e.dataTransfer.types.includes("Files")) { e.preventDefault(); setOver(true); } }}
    onDragLeave={() => setOver(false)} onDrop={e => {
      e.preventDefault();
      setOver(false);
      if (!locked(e)) void choose(e.dataTransfer.files[0]);
    }}>
    <input ref={fileInput} type="file" hidden accept="image/jpeg,image/png,image/webp" disabled={busy} onChange={event => {
      void choose(event.target.files?.[0]);
      event.target.value = "";
    }} />
    {url && <img src={url} alt={t.image} />}
    <button type="button" disabled={busy} onClick={() => fileInput.current?.click()}>
      <Glyph name="upload" />{busy ? t.uploading : image ? t.replacing : t.imagePrompt}
    </button>
    {image && <button type="button" disabled={busy} onClick={() => { change(""); setError(""); }}>{t.remove}</button>}
    {error ? <small className="dt-error" role="alert">{error}</small> : <small>{t.imageHelp}</small>}
  </div>;
}

type Selection = Pick<Tab, "source" | "productIds">;
export function Selector({ value, catalog, language, change }: {
  value: Selection; catalog: AdminProduct[]; language: Language; change: (patch: Partial<Selection>) => void;
}) {
  const [query, setQuery] = useState("");
  const [limit, setLimit] = useState(8);
  const [announcement, setAnnouncement] = useState("");
  const t = toolCopy[language];
  const labels = adminCopy[language];
  const ids = value.productIds;
  const byId = new Map(catalog.map(product => [product.id, product]));
  const needle = query.toLowerCase().trim();
  const results = catalog.filter(row => row.enabled && !ids.includes(row.id) &&
    [row.name_en, row.name_ta, row.slug, row.pack_size].some(item => item.toLowerCase().includes(needle)));
  function put(id: string, gap: number) {
    const productIds = placeProduct(ids, id, gap, byId.get(id)?.enabled === true);
    if (productIds !== ids) {
      change({ productIds });
      setAnnouncement(name(byId.get(id)) + " · " + t.moved + " " + (productIds.indexOf(id) + 1) + " / " + productIds.length);
    }
  }
  function name(item?: AdminProduct) {
    return item ? language === "ta" ? item.name_ta : item.name_en : t.missing;
  }
  function product(item?: AdminProduct) {
    return <span className="dt-product">
      {item && <ProductImage product={item} />}
      <span><strong>{name(item)}</strong>
        {item && <small>{item.pack_size} · {formatPrice(item.price_paise, language)}
          {!item.enabled ? " · " + labels.hidden : item.available_units === 0 ? " · " + t.noStock : ""}
        </small>}
      </span>
    </span>;
  }
  return <div className="dt-stack">
    <label className="dt-field"><span>{t.source}</span>
      <select value={value.source} onChange={event => change({ source: event.target.value as Tab["source"] })}>
        <option value="all">{t.allProducts}</option><option value="manual">{t.manual}</option>
        {(["produce", "pantry", "household"] as const).map(key => <option key={key} value={key}>{labels.categories[key]}</option>)}
      </select>
    </label>
    {value.source === "manual" && <>
      <div className="dt-pair"><b>{t.picks}</b><small>{ids.length}/{pickerLimit}</small></div>
      <span role="status" className="hub-sr-only">{announcement}</span>
      <div className="dt-picks">
        {ids.map((id, index) => <DropRow key={id} type="pick" index={index} insert={put}>
          <OrderRow type="pick" id={id} index={index} total={ids.length} name={name(byId.get(id))} t={t} move={put}>
            {product(byId.get(id))}
            <button type="button" className="dt-icon" aria-label={t.remove + " · " + name(byId.get(id))} title={t.remove}
              onClick={() => change({ productIds: ids.filter(key => key !== id) })}><Glyph name="close" /></button>
          </OrderRow>
        </DropRow>)}
        <DropRow type="pick" index={ids.length} end insert={put}><div className="dt-dash">
          {ids.length === pickerLimit ? t.full : t.dropPicks} {!ids.length && t.pickHelp}
        </div></DropRow>
      </div>
      <input type="search" placeholder={labels.search} aria-label={labels.search} value={query}
        onChange={e => { setQuery(e.target.value); setLimit(8); }} />
      <div className="dt-matches">
        {!results.length && <p>{t.empty}</p>}
        {results.slice(0, limit).map(item => <button type="button" key={item.id}
          disabled={ids.length >= pickerLimit} draggable={ids.length < pickerLimit}
          aria-label={t.add + " · " + name(item) + " · " + item.pack_size}
          onDragStart={e => drag(e, "product", item.id)} onClick={() => put(item.id, ids.length)}>
          {product(item)}<Glyph name="add" />
        </button>)}
        {limit < results.length && <button type="button" onClick={() => setLimit(limit + 8)}>{t.more}</button>}
      </div>
    </>}
  </div>;
}
