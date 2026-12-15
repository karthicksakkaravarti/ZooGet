import fringe from "../../../mobile/assets/winter-preview/fringe.png";
import sale from "../../../mobile/assets/winter-preview/winter-sale.png";
import wave from "../../../mobile/assets/winter-preview/wave.png";
import market from "../../../mobile/assets/winter-preview/market.png";
import all from "../../../mobile/assets/winter-preview/icons/all.png";
import produce from "../../../mobile/assets/winter-preview/icons/produce.png";
import pantry from "../../../mobile/assets/winter-preview/icons/pantry.png";
import household from "../../../mobile/assets/winter-preview/icons/household.png";
import bakery from "../../../mobile/assets/winter-preview/icons/bakery.png";
import snacks from "../../../mobile/assets/winter-preview/icons/snacks.png";
import dairy from "../../../mobile/assets/winter-preview/icons/dairy.png";
import care from "../../../mobile/assets/winter-preview/icons/care.png";
import filter from "../../../mobile/assets/winter-preview/icons/filter.png";
import search from "../../../mobile/assets/winter-preview/icons/search.png";
import { useEffect, useRef, useState, type CSSProperties, type ReactNode } from "react";
import { catalogPackCopy, formatPrice, lotDateCopy, type CatalogProduct, type Language } from "@zooget/core";
import { contrastColor, type Block, type Tab, type StoreDesign } from "@zooget/core/store-design";
import { designPage, type HomeSort, type Shortcut } from "@zooget/core/design-page";
import { ProductImage } from "./storefront-product-image";
import { drag, DropRow } from "./design-tools-widgets";
import { storefrontEditorCopy } from "./storefront-editor-copy";
import { toolCopy } from "./design-tools-copy";

const icons = { all, produce, pantry, household, bakery, dairy, snacks, care, filter, search };
const bounds = {
  produce: [423,69,402,339], pantry: [832,21,373,396], household: [53,445,324,389], snacks: [426,451,383,378],
  dairy: [841,440,389,394], bakery: [12,876,409,358], care: [448,858,365,378]
};

function Icon({ name }: { name: keyof typeof icons }) {
  return <span className="ph-icon" style={{ maskImage: "url(" + icons[name].src + ")" }} />;
}

function Artwork({ tab, media, icon }: { tab: Tab; media: Media; icon?: boolean }) {
  const url = media(tab.image);
  const [failed, setFailed] = useState("");
  if (url && failed !== url) return <img src={url} alt="" className="ph-photo" onError={() => setFailed(url)} />;
  if (icon || tab.icon === "all") return <Icon name={tab.icon} />;
  const [x,y,w,h] = bounds[tab.icon];
  return <span className="ph-art" style={{ aspectRatio: w / h }}>
    <img src={market.src} alt="" style={{ width: 125400 / w + "%", left: -100 * x / w + "%", top: -100 * y / h + "%" }} />
  </span>;
}

type Media = (id: string) => string;

function Banner({ block, target, src, lang, style, pick }: {
  block: Block; target?: Tab; src: string; lang: Language; style: CSSProperties; pick: (id: string) => void;
}) {
  const [failed, setFailed] = useState("");
  const show = src && src !== failed;
  const label = block[lang].trim();
  const fallback = lang === "en" ? "Image unavailable" : "படம் கிடைக்கவில்லை";
  const text = label || (!show ? target?.[lang] || fallback : "");
  const caption = label || target?.[lang] || (show ? lang === "en" ? "Store banner" : "கடை விளம்பரம்" : fallback);
  const body = <>
    {show && <img src={src} alt="" onError={() => setFailed(src)} />}
    {text && <span style={{ background: show ? style.background + "e6" : undefined }}>{text}</span>}
  </>;
  return <div className="ph-inset">{target ?
    <button className="ph-banner" style={style} onClick={() => pick(target.id)} type="button" aria-label={caption}>{body}</button> :
    <div className="ph-banner" style={style} role="img" aria-label={caption}>{body}</div>}</div>;
}

type PreviewProps = {
  language: Language; products: CatalogProduct[]; layout: StoreDesign; media: Media;
  tabId: string; onTab: (id: string) => void; selected?: string; onSelect?: (id: string) => void;
  insert?: (id: string, gap: number, fromPalette: boolean) => void;
};

export function PhonePreview({ language, products, layout, media, tabId, onTab, selected, onSelect, insert }: PreviewProps) {
  const [override, setOverride] = useState<Language>();
  const [query, setQuery] = useState("");
  const [sort, setSort] = useState<HomeSort>("default");
  const [open, setOpen] = useState(false);
  const scroller = useRef<HTMLDivElement>(null);
  const phone = useRef<HTMLDivElement>(null);
  const lang = override ?? language;
  const en = lang === "en";
  const t = storefrontEditorCopy[language];
  const app = storefrontEditorCopy[lang];
  const { active, main, theme, pinned, rows, shortcuts, back, hasSearch, filtering } =
    designPage(layout, products, { tabId, query, sort }, 390, 1);
  const dates = lotDateCopy[lang];
  const pack = catalogPackCopy[lang];
  const { radius, tile, rail, header, ink, canvas, accent } = theme;
  const tileInk = contrastColor(tile);
  const colors = { "--ph-radius": radius / 3.9 + "cqw", "--ph-tile": tile, "--ph-ink": tileInk,
    "--ph-accent": accent, "--ph-accent-ink": contrastColor(accent), background: canvas, color: ink } as CSSProperties;
  function reset() {
    setQuery(""); setSort("default"); setOpen(false);
    scroller.current?.scrollTo(0,0);
  }
  function pick(id: string) { reset(); onTab(id); }
  useEffect(() => { reset(); }, [tabId, hasSearch]);
  useEffect(() => {
    const bar = phone.current?.querySelector<HTMLElement>(".ph-rail");
    const current = bar?.querySelector<HTMLElement>("[aria-pressed=true]");
    if (bar && current) bar.scrollLeft = current.offsetLeft + (current.clientWidth - bar.clientWidth) / 2;
  }, [tabId, layout.tabs, lang]);
  useEffect(() => {
    const viewport = scroller.current;
    if (!selected || !viewport) return;
    const item = viewport.querySelector<HTMLElement>('[data-block="' + CSS.escape(selected) + '"]');
    if (!item) return;
    const rect = item.getBoundingClientRect(), area = viewport.getBoundingClientRect();
    if (rect.top < area.top || rect.bottom > area.bottom) viewport.scrollTop += rect.top - area.top;
  }, [selected, tabId, layout.blocks.length]);
  const name = (p: CatalogProduct) => en ? p.nameEn : p.nameTa;
  const photo = (p: CatalogProduct) =>
    <ProductImage product={{ slug: p.slug, category: p.category, image_url: p.imageUrl }} />;
  const price = (p: CatalogProduct) => formatPrice(p.pricePaise, lang);
  const mrp = (p: CatalogProduct) => p.printedMrpPaise && p.printedMrpPaise > p.pricePaise ?
    <s>{formatPrice(p.printedMrpPaise,lang)}</s> : null;

  function shortcut({ tab, saving, count }: Shortcut, deal: boolean) {
    const badge = saving > 0 ? en ? "Up to " + saving + "% off" : saving + "% வரை" :
      count + (en ? count === 1 ? " item" : " items" : count === 1 ? " பொருள்" : " பொருட்கள்");
    return <button key={tab.id} type="button" onClick={() => pick(tab.id)}>
      {deal && <span><small data-saving={saving > 0}>{badge}</small>{tab[lang]}</span>}
      <div className="ph-object"><Artwork tab={tab} media={media} /></div>
      {!deal && tab[lang]}
    </button>;
  }

  function blockBody(block: Block, items: CatalogProduct[]) {
    const bg = block.background || rail;
    const color = block.foreground || contrastColor(bg);
    const text = block[lang].trim();
    const type = { fontSize: Math.max(12, Math.min(40, block.size)) / 3.9 + "cqw", textAlign: block.align };
    const title = text && <div className="ph-title" style={{ ...type,
      color: block.foreground || (block.background ? color : ink) }}>{text}</div>;
    switch (block.kind) {
      case "text": return title;
      case "spacer": return <div style={{ height: block.size / 3.9 + "cqw" }} />;
      case "search": return <div className="ph-search" style={{ background: bg, color: block.foreground || tileInk }}>
        <div><Icon name="search" /><input type="search" style={type} value={query} aria-label={text || app.search}
          placeholder={text || app.search} onChange={e => { setQuery(e.target.value); setOpen(false); scroller.current?.scrollTo(0,0); }} /></div>
        <button type="button" aria-label={en ? "Sort and filter" : "வடிகட்டி"} aria-expanded={open}
          onClick={() => setOpen(!open)} data-active={open || sort !== "default"}><Icon name="filter" /></button>
        {open && <section>{(["offers","price","deals"] as const).map((key,i) => <button key={key}
          type="button" data-active={sort === key} aria-pressed={sort === key}
          onClick={() => { setSort(sort === key ? "default" : key); setOpen(false); scroller.current?.scrollTo(0,0); }}>
          {(en ? ["Best offers","Price ↑","On sale"] : ["சிறந்த சலுகைகள்","விலை ↑","தள்ளுபடி"])[i]}
        </button>)}</section>}
      </div>;
      case "tabs": return <div style={{ background: bg, color }}>
        {text && <div className="ph-title" style={type}>{text}</div>}
        <div className="ph-rail">
          {layout.tabs.map(tab => <button key={tab.id} type="button" aria-pressed={active.id === tab.id}
            style={{ minWidth: en ? "19.23cqw" : "26.67cqw" }} onClick={() => pick(tab.id)}>
            <Artwork tab={tab} icon media={media} /><span>{tab[lang]}</span>
          </button>)}
        </div>
      </div>;
      case "banner": {
        const target = layout.tabs.find(tab => tab.id === block.target);
        const style = { minHeight: block.size / 3.9 + "cqw", color, background: bg, textAlign: block.align };
        return <Banner block={block} target={target} src={media(block.image)} lang={lang} style={style} pick={pick} />;
      }
      case "collections": return <>{title}<div className="ph-tiles"
        style={{ gridTemplateColumns: "repeat(" + Math.min(3,shortcuts.length) + ", minmax(0,1fr))" }}>
        {shortcuts.map(group => shortcut(group,false))}</div></>;
      case "shelf": return <>{title}<div className="ph-shelf">{items.map(p => <div key={p.id}>{photo(p)}
        <span><b>{name(p)}</b>{price(p)} · {p.packSize}</span>›</div>)}</div></>;
      case "grid": return title;
      case "campaign": {
        const winter = theme.decoration === "snow" && rail.toUpperCase() === "#3985D3" && !block.background;
        const background = winter ? "#064992" : bg;
        const card = winter && tile.toUpperCase() === "#FFFFFF" ? "#346FAF" : tile;
        const art = winter && !block.foreground && block.align === "center" && block.size === 18 && text === "Winter sale";
        const overlay = winter && (art || (text && block.align === "center" &&
          text.length * Math.max(12, Math.min(40, block.size)) < 390 * 0.92));
        const hero = items[0];
        return <><div className="ph-campaign" style={{ background, color: block.foreground || contrastColor(background),
          "--ph-tile": card, "--ph-ink": contrastColor(card) } as CSSProperties}>
          {!winter && theme.decoration === "snow" && <div className="ph-snow">❄ · ✧ · ❄ · ✧ · ❄</div>}
          {winter && !overlay && <img src={wave.src} alt="" style={{ width: "100%", height: "15cqw" }} />}
          {text && <div className="ph-headline" style={{ ...type, backgroundImage: overlay ? "url(" + wave.src + ")" : undefined }}>
            {art ? <img alt={text} src={sale.src} /> : text}</div>}
          <div className="ph-specials">
            <div className="ph-hero"><b>{name(hero)}</b><span>{hero.packSize}</span><div>{mrp(hero)}<strong>{price(hero)}</strong></div>{photo(hero)}</div>
            {!!shortcuts.length && <div className="ph-deals" data-few={shortcuts.length <= 2}>
              {shortcuts.slice(0,4).map(group => shortcut(group,true))}</div>}
          </div>
        </div>{winter && <img src={fringe.src} className="ph-fringe" alt="" />}</>;
      }
    }
  }

  function wrap(block: Block, node: ReactNode, key: string, first = true) {
    const index = layout.blocks.indexOf(block);
    const inner = <div className="ph-block" style={{ background: block.kind === "banner" ? canvas : block.background || canvas }}
      data-block={block.id} data-chosen={block.id === selected} draggable={!!insert && block.kind !== "search" && first}
      onDragStart={event => { if (insert) drag(event,"block",block.id); }}
      onClick={event => {
        if (!(event.target as HTMLElement).closest("input,button")) onSelect?.(block.id);
      }}>
      {node}
      {/* The search row is all interactive. An overlay would intercept taps on the filter. */}
      {first && onSelect && block.kind !== "search" && <button type="button" className="ph-edit" onClick={() => onSelect(block.id)}
        aria-label={toolCopy[language].select + " · " + toolCopy[language].library[block.kind]}>✎</button>}
    </div>;
    return insert ? <DropRow key={key} type="block" index={index} insert={insert}>{inner}</DropRow> : <div key={key}>{inner}</div>;
  }

  return <aside className="phone-preview" aria-label={t.preview}>
    <div className="ph-toolbar">
      <h3>{t.preview}</h3>
      <div role="group" aria-label={t.previewLanguage}>{(["en","ta"] as const).map(id => <button key={id} type="button"
        lang={id} aria-pressed={lang === id} onClick={() => setOverride(id)}>{id === "en" ? "EN" : "தமிழ்"}</button>)}</div>
    </div>
    <label className="ph-controls">{t.active}<select value={active.id} onChange={event => pick(event.target.value)}>
      {layout.tabs.map(tab => <option key={tab.id} value={tab.id}>{tab[lang] || toolCopy[lang].untitled}</option>)}
    </select></label>
    <div ref={phone} className="ph-screen" lang={lang} style={colors}>
      <div className="ph-header" style={{ color: contrastColor(header), background: "linear-gradient(" + header + "," + rail + ")" }}>
        <div><b><img src="/brand/zooget-mark.png" alt="" />ZooGet</b>
          <strong>{en ? "Set location" : "இடத்தைத் தேர்ந்தெடு"} ﹀</strong>
          {en ? "Ramanathapuram city center" : "ராமநாதபுரம் நகர மையம்"}</div>
        <span>{en ? "தமிழ்" : "English"}</span>
        <svg aria-hidden="true" width="48" height="22" viewBox="0 0 54 22" fill="none" stroke="currentColor" strokeWidth="1.8" strokeLinejoin="round">
          <path d="M10 18 3 11C-1 6 5 1 10 6 15 1 21 6 17 11Z M33 9h19l-3 9H36z M38 9l4-6M47 9l-4-6M40 12v4m5-4v4" />
        </svg>
      </div>
      {back && <button type="button" className="ph-link" style={{ color: contrastColor(rail), background: rail }}
        onClick={() => pick(main.id)}>‹ {main[lang]}</button>}
      {pinned.map(block => wrap(block,blockBody(block,[]),block.id))}
      <div className="ph-scroll" tabIndex={0} ref={scroller} role="region" aria-label={app.preview}>
        {rows.map(row => {
          if (row.kind === "block") return wrap(row.block, blockBody(row.block,row.items),row.key);
          if (row.kind === "empty") return <div className="ph-empty" key={row.key}>{filtering ? app.emptySearch : app.empty}</div>;
          if (row.kind === "results") return <div className="ph-results" key={row.key}>
            <b>{en ? "Results" : "முடிவுகள்"}</b>
            <button type="button" className="ph-link" onClick={reset}>{en ? "View all" : "அனைத்தும்"}</button>
          </div>;
          const cards = <div className="ph-grid" data-compact={row.columns === 3}
            style={{ gridTemplateColumns: "repeat(" + row.columns + ", minmax(0,1fr))" }}>
            {row.items.map(p => <div key={p.id}>{photo(p)}<i>♡</i><b>{name(p)}</b><small>{p.packSize}</small>
              {p.expiryKind && p.printedExpiry && <small>{dates[p.expiryKind]} {p.printedExpiry}</small>}
              {p.printedBestBefore && <small>{dates.bestBefore} {p.printedBestBefore}</small>}
              <strong>{price(p)}</strong>
              {p.printedMrpPaise !== undefined && <small>{pack.printedMrp} {formatPrice(p.printedMrpPaise, lang)}</small>}
              {(en ? p.labelEn : p.labelTa) && <small>{pack.details} ›</small>}
              <span>{toolCopy[lang].add}</span></div>)}
          </div>;
          return row.block ? wrap(row.block,cards,row.key,false) : <div key={row.key}>{cards}</div>;
        })}
        {insert && <DropRow type="block" index={layout.blocks.length} insert={insert} end><div style={{ height: 48 }} /></DropRow>}
      </div>
      <div className="ph-nav" aria-hidden="true">{(en ? ["Home","Search","Orders","Account"] :
        ["முகப்பு","தேடல்","ஆர்டர்கள்","கணக்கு"]).map((label,i) =>
          <div key={label}><svg viewBox="0 0 24 24" width="21" height="21" stroke="currentColor" fill="none" strokeWidth="2" strokeLinejoin="round">
            <path d={["M2 11 12 2l10 9M5 9v12h5v-7h4v7h5V9","M17 10a7 7 0 1 1-14 0 7 7 0 1 1 14 0M15 15l7 7",
              "M3 7 12 2l9 5v10l-9 5-9-5ZM3 7l9 5 9-5M12 12v10","M16 7a4 4 0 1 1-8 0 4 4 0 1 1 8 0M4 21c0-10 16-10 16 0Z"][i]} />
          </svg>{label}</div>)}</div>
    </div>
    {insert && <p className="admin-help">{t.previewNote}</p>}
  </aside>;
}
