"use client";

import { useEffect, useRef, useState } from "react";
import type { Language } from "@zooget/core";
import {
  contrastColor, defaultDesign, makeTheme, visibleBlocks,
  type Block, type BlockKind, type StoreDesign, type Tab, type Theme
} from "@zooget/core/store-design";
import all from "../../../mobile/assets/winter-preview/icons/all.png";
import produce from "../../../mobile/assets/winter-preview/icons/produce.png";
import pantry from "../../../mobile/assets/winter-preview/icons/pantry.png";
import household from "../../../mobile/assets/winter-preview/icons/household.png";
import bakery from "../../../mobile/assets/winter-preview/icons/bakery.png";
import snacks from "../../../mobile/assets/winter-preview/icons/snacks.png";
import dairy from "../../../mobile/assets/winter-preview/icons/dairy.png";
import care from "../../../mobile/assets/winter-preview/icons/care.png";
import type { AdminProduct } from "./admin-model";
import { toolCopy, type ToolLabels } from "./design-tools-copy";
import {
  addBlock, addTab, addTheme, canInsert, lowContrast, maxBlocks, maxTabs, maxThemes, needsTitle,
  palette, place, removeTab, removeTheme
} from "./design-tools-model";
import {
  ColorField, drag, DropRow, Glyph, LabelField, OrderRow, Picture, RangeField, Selector, type MediaProps
} from "./design-tools-widgets";
import "./design-tools.css";

type Tools = MediaProps & {
  design: StoreDesign; onChange: (value: StoreDesign) => void; catalog: AdminProduct[]; language: Language;
  selected: string; onSelect: (id: string) => void; tabId: string; onTab: (id: string) => void;
};
type Pane = "blocks" | "tabs" | "themes";
const symbols = { all, produce, pantry, household, bakery, dairy, snacks, care };
const themeColors = ["header", "rail", "canvas", "ink", "accent", "tile"] as const;
const presets = defaultDesign().themes;
const label = (tab: Tab, language: Language) => tab[language] || tab.en || tab.ta || toolCopy[language].untitled;
const newId = () => crypto.randomUUID();

export function DesignTools(props: Tools) {
  const { selected, design, language, onChange } = props;
  const t = toolCopy[language];
  const [pane, setPane] = useState<Pane>("blocks");
  const [announcement, setAnnouncement] = useState("");
  const tools = useRef<HTMLDivElement>(null);
  const previous = useRef(selected);
  useEffect(() => {
    if (previous.current === selected) return;
    previous.current = selected;
    if (!selected) return;
    setPane("blocks");
    const frame = requestAnimationFrame(() => {
      revealActive(tools.current);
    });
    return () => cancelAnimationFrame(frame);
  }, [selected]);

  function reorder(key: Pane, id: string, gap: number) {
    const rows = design[key];
    const item = rows.find(row => row.id === id);
    if (!item) return;
    const next = place<Block | Theme | Tab>(rows, item, gap);
    if (next === rows) return;
    onChange({ ...design, [key]: next });
    setAnnouncement(t.moved + " " + (next.indexOf(item) + 1) + " / " + next.length);
  }

  return <div className="dt-tools" ref={tools}>
    <div className="dt-modes" role="group" aria-label={t.tools}>
      {(["blocks", "tabs", "themes"] as const).map(key => <button key={key} type="button"
        aria-pressed={pane === key} onClick={() => setPane(key)}>
        <Glyph name={key} />{t[key]}<small>{design[key].length}</small>
      </button>)}
    </div>
    <span role="status" className="hub-sr-only">{announcement}</span>
    {pane === "blocks" ? <Layers {...props} move={(id, gap) => reorder("blocks", id, gap)} /> :
      pane === "tabs" ? <Tabs {...props} move={(id, gap) => reorder("tabs", id, gap)} /> :
      <Themes {...props} move={(id, gap) => reorder("themes", id, gap)} />}
  </div>;
}

type Sortable = Tools & { move: (id: string, gap: number) => void };

function Layers(props: Sortable) {
  const { design, onChange, language, selected, onSelect, move, tabId, media } = props;
  const t = toolCopy[language];
  const { blocks } = design;
  const visible = blocks.filter(row => !row.hidden).length;
  const selectedIndex = blocks.findIndex(row => row.id === selected);
  function add(kind: BlockKind, gap: number, original?: Block) {
    const id = newId();
    const next = addBlock(design, kind, id, gap, original);
    if (next !== design) {
      onChange(next);
      onSelect(id);
    }
  }
  function drop(id: string, gap: number, insert: boolean) {
    if (!insert) return move(id, gap);
    const kind = palette.find(k => k === id);
    if (kind) add(kind, gap);
  }

  return <>
    <div className="dt-panel dt-stack">
      <div className="dt-pair"><h3>{t.insert}</h3><small>{blocks.length}/{maxBlocks}</small></div>
      <div className="dt-library">
        {palette.map(kind => {
          const enabled = canInsert(blocks, kind);
          return <button type="button" key={kind} disabled={!enabled} draggable={enabled}
            title={enabled ? t.library[kind] : blocks.length >= maxBlocks ? t.full : t.single}
            onDragStart={e => drag(e, "kind", kind)}
            onClick={() => add(kind, selectedIndex < 0 ? blocks.length : selectedIndex + 1)}>
            <Glyph name={kind} />{t.library[kind]}
          </button>;
        })}
      </div>
      <p>{t.insertHelp}</p>
    </div>
    <div className="dt-panel dt-order">
      <h3>{t.layers}</h3>
      {blocks.map((block, index) => {
        const chosen = selected === block.id;
        const name = t.library[block.kind];
        const locked = !block.hidden && visible === 1;
        const inactive = block.tabIds.length > 0 && !block.tabIds.includes(tabId);
        const title = block[language].trim() || block.en || block.ta;
        const tabNames = block.tabIds.map(id => design.tabs.find(tab => tab.id === id)?.[language]).join(", ");
        const url = block.image && media(block.image);
        function change(patch: Partial<Block>) {
          onChange({ ...design, blocks: blocks.map(row => row.id === block.id ? { ...row, ...patch } : row) });
        }
        return <div className="dt-layer" data-active={chosen} key={block.id}>
          <DropRow type="block" index={index} insert={drop}>
            <OrderRow id={block.id} type="block" index={index} total={blocks.length} name={name} t={t} move={move}>
              <button className="dt-summary" type="button" aria-expanded={chosen}
                draggable onDragStart={e => drag(e, "block", block.id)} onClick={() => onSelect(chosen ? "" : block.id)}>
                <span className="dt-symbol">{url ? <img src={url} alt="" /> : <Glyph name={block.kind} />}</span>
                <span><b>{name}</b><small>
                  {block.hidden && <span className="dt-mobile">{t.hidden} · </span>}
                  {title || (block.kind === "spacer" ? block.size + " pt" : tabNames || t.allTabs)}
                </small></span>
              </button>
              {block.hidden ? <small className="dt-badge">{t.hidden}</small> :
                tabNames && <small className="dt-badge" data-inactive={inactive} title={tabNames}>{tabNames}</small>}
              <button type="button" className="dt-icon" disabled={locked} title={locked ? t.lastVisible : block.hidden ? t.show : t.hide}
                aria-label={(block.hidden ? t.show : t.hide) + " · " + name}
                onClick={() => change({ hidden: !block.hidden })}><Glyph name={block.hidden ? "show" : "hide"} /></button>
            </OrderRow>
          </DropRow>
          {chosen && <div className="dt-inspector dt-stack">
            <BlockFields {...props} block={block} change={change} />
            <Actions t={t} clone={canInsert(blocks, block.kind) ? () => add(block.kind, index + 1, block) : undefined}
              disabled={locked} hint={t.lastVisible} remove={() => {
                onChange({ ...design, blocks: blocks.filter(row => row.id !== block.id) });
                onSelect("");
              }} />
          </div>}
        </div>;
      })}
      <DropRow type="block" index={blocks.length} end insert={drop}><div className="dt-end" /></DropRow>
    </div>
  </>;
}

function Actions({ t, clone, remove, disabled, hint, note }: {
  t: ToolLabels; clone?: () => void; remove: () => void; disabled: boolean; hint?: string; note?: string;
}) {
  return <div className="dt-actions">
    {clone && <button type="button" onClick={clone}><Glyph name="duplicate" />{t.duplicate}</button>}
    <button className="dt-danger" type="button" disabled={disabled} title={disabled ? hint : undefined}
      onClick={() => { if (window.confirm([t.confirm, note].filter(Boolean).join("\n\n"))) remove(); }}>
      <Glyph name="remove" />{t.remove}
    </button>
  </div>;
}

function Titles({ value, t, name, change, limit, required }: {
  value: { en: string; ta: string }; name: string; t: ToolLabels; limit: number;
  change: (patch: Partial<{ en: string; ta: string }>) => void; required: boolean;
}) {
  return <div className="dt-cols">
    {(["en", "ta"] as const).map(lang => <LabelField key={lang} lang={lang} name={name + (lang === "en" ? " · EN" : " · தமிழ்")}
      value={value[lang]} t={t} limit={limit} required={required} change={text => change({ [lang]: text })} />)}
  </div>;
}

function BlockFields({ design, catalog, tabId, onTab, language, upload, loading, media, block, change }: Tools & {
  block: Block; change: (patch: Partial<Block>) => void;
}) {
  const t = toolCopy[language];
  const { kind, tabIds } = block;
  const theme = design.themes.find(item => item.id === design.themeId)!;
  const height = kind === "banner" || kind === "spacer";
  const winter = kind === "campaign" && theme.decoration === "snow" && theme.rail.toUpperCase() === "#3985D3";
  const onRail = ["campaign", "banner", "tabs", "search"].includes(kind);
  const background = winter ? "#064992" : onRail ? theme.rail : theme.canvas;
  const foreground = kind === "search" ? contrastColor(theme.tile) :
    block.background || onRail ? contrastColor(block.background || background) : theme.ink;
  return <>
    <div className="dt-scope">
      <label className="dt-field"><span>{t.scope}</span>
        <select value={tabIds.length ? "some" : "all"} onChange={e => change({
          tabIds: e.target.value === "all" ? [] : [design.tabs.some(tab => tab.id === tabId) ? tabId : design.defaultTabId]
        })}>
          <option value="all">{t.allTabs}</option><option value="some">{t.tabsOnly}</option>
        </select>
      </label>
      {tabIds.length > 0 && <div className="dt-chips">
        {design.tabs.map(tab => {
          const selected = tabIds.includes(tab.id);
          return <button type="button" key={tab.id} aria-pressed={selected} disabled={selected && tabIds.length === 1}
            onClick={() => change({ tabIds: selected ? tabIds.filter(id => id !== tab.id) : [...tabIds, tab.id] })}>
            {selected && <Glyph name="check" size={14} />}{label(tab, language)}
          </button>;
        })}
      </div>}
      {!block.hidden && tabIds.length > 0 && !tabIds.includes(tabId) && <div className="dt-pair">
        <small>{t.offTab}</small><button className="dt-link" type="button" onClick={() => onTab(tabIds[0])}>
          {t.viewOn} · {design.tabs.find(tab => tab.id === tabIds[0])?.[language]}
        </button>
      </div>}
    </div>
    {kind !== "spacer" && <Titles value={block} name={kind === "search" ? t.placeholder : kind === "text" ? t.text : t.title}
      change={change} t={t} required={needsTitle(block)} limit={160} />}
    {kind === "banner" && <>
      <Picture target={{ group: "blocks", id: block.id }} image={block.image} t={t}
        upload={upload} loading={loading} media={media} change={image => change({ image })} />
      {block.image && <p>{t.banner}</p>}
      <label className="dt-field"><span>{t.target}</span>
        <select value={block.target} onChange={e => change({ target: e.target.value })}>
          <option value="">{t.noLink}</option>
          {design.tabs.map(tab => <option key={tab.id} value={tab.id}>{label(tab, language)}</option>)}
        </select>
      </label>
    </>}
    {kind === "collections" && <p>{t.collections}</p>}
    {kind === "campaign" && <p>{t.campaign}</p>}
    {kind === "grid" && <label className="dt-field"><span>{t.columns}</span>
      <select value={block.columns} onChange={e => change({ columns: Number(e.target.value) })}>
        {[1, 2, 3].map(n => <option key={n}>{n}</option>)}
      </select>
    </label>}
    {["grid", "campaign", "shelf"].includes(kind) && <>
      <Selector catalog={catalog} value={block} language={language} change={change} />
      <p>{t.withinTab}</p>
    </>}
    <details className="dt-appearance" open={height || kind === "text"}>
      <summary>{t.style}</summary>
      <div className="dt-cols">
        <RangeField label={height ? t.height : t.font} value={block.size} min={height ? 8 : 12} max={height ? 400 : 40}
          change={size => change({ size })} />
        {kind !== "spacer" && <label className="dt-field"><span>{t.align}</span>
          <select value={block.align} onChange={e => change({ align: e.target.value as Block["align"] })}>
            {(["left", "center", "right"] as const).map(key => <option key={key} value={key}>{t.alignments[key]}</option>)}
          </select>
        </label>}
        <ColorField t={t} name={t.background} value={block.background} fallback={background}
          change={color => change({ background: color })} />
        {kind !== "spacer" && <ColorField t={t} name={t.foreground} value={block.foreground}
          fallback={foreground} change={color => change({ foreground: color })} />}
      </div>
    </details>
  </>;
}

function TabSymbol({ icon }: { icon: Tab["icon"] }) {
  return <span className="dt-tab-icon" style={{ maskImage: "url(" + symbols[icon].src + ")" }} aria-hidden="true" />;
}

function revealActive(list: HTMLDivElement | null) {
  const row = list?.querySelector<HTMLElement>('.dt-layer[data-active="true"] .dt-summary');
  if (!row) return;
  const bounds = row.getBoundingClientRect();
  if (bounds.top < 85 || bounds.bottom > window.innerHeight - 140) row.scrollIntoView({ block: "start" });
}

// Switching or adding a tab/theme can collapse a tall inspector above the new selection.
function useActiveRow(id: string) {
  const list = useRef<HTMLDivElement>(null);
  const previous = useRef(id);
  useEffect(() => {
    if (previous.current !== id) revealActive(list.current);
    previous.current = id;
  }, [id]);
  return list;
}

function Tabs({ design, onChange, language, tabId, onTab, move, media, upload, loading, catalog }: Sortable) {
  const t = toolCopy[language];
  const { tabs } = design;
  const active = tabs.find(tab => tab.id === tabId) ?? tabs.find(tab => tab.id === design.defaultTabId)!;
  const list = useActiveRow(active.id);
  const full = tabs.length >= maxTabs;
  function add(original?: Tab) {
    const id = newId();
    onChange(addTab(design, id, original));
    onTab(id);
  }
  return <div ref={list} className="dt-panel dt-order">
    <div className="dt-pair"><h3>{t.tabs} <small>{tabs.length}/{maxTabs}</small></h3>
      <button type="button" className="dt-new" disabled={full} onClick={() => add()}><Glyph name="add" />{t.addTab}</button>
    </div>
    <p>{t.tabsIntro}</p>
    {tabs.map((tab, index) => {
      const selected = active.id === tab.id;
      const isDefault = design.defaultTabId === tab.id;
      const url = tab.image && media(tab.image);
      const afterRemoval = selected ? removeTab(design, tab.id) : design;
      function change(patch: Partial<Tab>) {
        onChange({ ...design, tabs: tabs.map(row => row.id === tab.id ? { ...row, ...patch } : row) });
      }
      return <div className="dt-layer" key={tab.id} data-active={selected}>
        <DropRow type="tab" index={index} insert={move}>
          <OrderRow id={tab.id} type="tab" index={index} total={tabs.length} name={label(tab, language)} t={t} move={move}>
            <button className="dt-summary" type="button" aria-expanded={selected} draggable
              onDragStart={e => drag(e, "tab", tab.id)} onClick={() => onTab(tab.id)}>
              <span className="dt-symbol">{url ? <img src={url} alt="" /> : <TabSymbol icon={tab.icon} />}</span>
              <span><b>{label(tab, language)}</b><small>
                {isDefault && <span className="dt-mobile">{t.start} · </span>}
                {tab.source === "manual" ? t.picks + " · " + tab.productIds.length :
                tab.source === "all" ? t.allProducts : t.icons[tab.source]}</small></span>
            </button>
            {isDefault && <small className="dt-badge">{t.start}</small>}
          </OrderRow>
        </DropRow>
        {selected && <div className="dt-inspector dt-stack">
          {!isDefault && <button type="button" className="dt-link" onClick={() => onChange({ ...design, defaultTabId: tab.id })}>
            <Glyph name="check" />{t.makeDefault}
          </button>}
          {!visibleBlocks(design, tab.id).length && <p className="dt-error">{t.tabMissing}</p>}
          <Titles t={t} value={tab} name={t.tabName} change={change} limit={40} required />
          <div className="dt-icons" role="group" aria-label={t.icon}>
            {(Object.keys(symbols) as Tab["icon"][]).map(icon => <button key={icon} type="button" title={t.icons[icon]}
              aria-label={t.icons[icon]} aria-pressed={icon === tab.icon} onClick={() => change({ icon })}>
              <TabSymbol icon={icon} />
            </button>)}
          </div>
          <Picture target={{ group: "tabs", id: tab.id }} image={tab.image} t={t}
            media={media} upload={upload} loading={loading} change={image => change({ image })} />
          {tab.image && <p>{t.iconHelp}</p>}
          <Selector catalog={catalog} language={language} value={tab} change={change} />
          {afterRemoval === design && tabs.length > 1 && <p className="dt-error">{t.tabGuard}</p>}
          <Actions t={t} disabled={afterRemoval === design} hint={t.tabGuard} note={t.removeTab}
            clone={full ? undefined : () => add(tab)} remove={() => { onChange(afterRemoval); onTab(afterRemoval.defaultTabId); }} />
        </div>}
      </div>;
    })}
  </div>;
}

function Themes({ design, onChange, language, move }: Sortable) {
  const t = toolCopy[language];
  const { themes } = design;
  const full = themes.length >= maxThemes;
  const list = useActiveRow(design.themeId);
  return <div ref={list} className="dt-panel dt-order">
    <div className="dt-pair"><h3>{t.themes} <small>{themes.length}/{maxThemes}</small></h3>
      <button className="dt-new" type="button" disabled={full} onClick={() => onChange(addTheme(design, newId(), false))}>
        <Glyph name="add" />{t.addTheme}
      </button>
    </div>
    <p>{t.themeIntro}</p>
    {themes.map((theme, index) => {
      const active = theme.id === design.themeId;
      function change(patch: Partial<Theme>) {
        onChange({ ...design, themes: themes.map(row => row.id === theme.id ? { ...row, ...patch } : row) });
      }
      return <div className="dt-layer" key={theme.id} data-active={active}>
        <DropRow type="theme" index={index} insert={move}>
          <OrderRow id={theme.id} type="theme" index={index} total={themes.length} name={theme.name} t={t} move={move}>
            <button className="dt-summary" type="button" aria-pressed={active} draggable onDragStart={e => drag(e, "theme", theme.id)}
              title={t.linkTheme} onClick={() => onChange({ ...design, themeId: theme.id })}>
              <span className="dt-palette" aria-hidden="true">{themeColors.map(key => <span key={key} style={{ backgroundColor: theme[key] }} />)}</span>
              <b>{theme.name || t.untitled}</b>
            </button>
            {active && <small className="dt-badge">{t.liveTheme}</small>}
          </OrderRow>
        </DropRow>
        {active && <div className="dt-inspector dt-stack">
          <LabelField t={t} name={t.themeName} limit={40} required value={theme.name} change={name => change({ name })} />
          <div className="dt-cols">
            {themeColors.map(key => <ColorField t={t} key={key} name={t.colors[key]} value={theme[key]}
              change={color => change({ [key]: color })} />)}
            <RangeField label={t.radius} min={0} max={32} value={theme.radius} change={radius => change({ radius })} />
            <label className="dt-field"><span>{t.decoration}</span>
              <select value={theme.decoration} onChange={e => change({ decoration: e.target.value as Theme["decoration"] })}>
                <option value="plain">{t.plain}</option><option value="snow">{t.snow}</option>
              </select>
            </label>
          </div>
          {lowContrast(theme.canvas, theme.ink) && <p role="status">{t.lowContrast}</p>}
          <button type="button" className="dt-link" onClick={() => {
            const original = presets.find(preset => preset.id === theme.id) ?? makeTheme(theme.id);
            change(Object.fromEntries(themeColors.map(key => [key, original[key]])));
          }}>{t.restore}</button>
          <Actions t={t} disabled={themes.length === 1} clone={full ? undefined : () => onChange(addTheme(design, newId(), true))}
            remove={() => onChange(removeTheme(design, theme.id))} />
        </div>}
      </div>;
    })}
  </div>;
}
