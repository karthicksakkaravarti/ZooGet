import { makeBlock, makeTab, makeTheme, type Block, type BlockKind, type StoreDesign, type Tab } from "@zooget/core/store-design";

export const palette = ["search", "tabs", "campaign", "banner", "collections", "shelf", "grid", "text", "spacer"] as const;
export const pickerLimit = 100;
export const maxTabs = 24;
export const maxThemes = 20;
export const maxBlocks = 64;

export function validLabel(value: string, limit: number, required: boolean) {
  return (!required || value.trim().length > 0) && Array.from(value).length <= limit &&
    !/[\p{Cc}\p{Cs}\u2028\u2029]/u.test(value);
}

export function needsTitle(block: Block) {
  return block.kind === "text" || (block.kind === "banner" && !block.image);
}

// Compare the customizable page ink directly against the chosen canvas.
export function lowContrast(canvas: string, ink: string) {
  function luminance(color: string) {
    const [r, g, b] = [1, 3, 5].map(index => {
      const value = parseInt(color.slice(index, index + 2), 16) / 255;
      return value <= .04045 ? value / 12.92 : ((value + .055) / 1.055) ** 2.4;
    });
    return .2126 * r + .7152 * g + .0722 * b;
  }
  const a = luminance(canvas);
  const b = luminance(ink);
  return (Math.max(a, b) + .05) / (Math.min(a, b) + .05) < 4.5;
}

// A drop targets a gap in the original sequence. Account for the removed item before inserting it.
export function place<T>(items: T[], value: T, gap: number): T[] {
  if (!Number.isInteger(gap) || gap < 0 || gap > items.length) return items;
  const source = items.indexOf(value);
  if (source >= 0 && (source === gap || source + 1 === gap)) return items;
  const result = [...items];
  if (source >= 0) result.splice(source, 1);
  result.splice(source >= 0 && source < gap ? gap - 1 : gap, 0, value);
  return result;
}

export function placeProduct(ids: string[], id: string, gap: number, listed: boolean) {
  // Existing picks may become hidden or run out of stock. Keep them movable and removable.
  if (!ids.includes(id) && (!listed || ids.length >= pickerLimit)) return ids;
  return place(ids, id, gap);
}

export function canInsert(blocks: Block[], kind: BlockKind) {
  return blocks.length < maxBlocks && (kind !== "tabs" && kind !== "search" || !blocks.some(item => item.kind === kind));
}

export function addBlock(design: StoreDesign, kind: BlockKind, id: string, gap: number, original?: Block) {
  if (!canInsert(design.blocks, kind) || design.blocks.some(block => block.id === id)) return design;
  const block = original ? { ...original, id, tabIds: [...original.tabIds], productIds: [...original.productIds] } : makeBlock(kind, id);
  const blocks = place(design.blocks, block, gap);
  return blocks === design.blocks ? design : { ...design, blocks };
}

function uniqueName(name: string, existing: string[]) {
  let next = name;
  for (let i = 2; existing.includes(next); i++) {
    const suffix = " (" + i + ")";
    next = Array.from(name).slice(0, 40 - suffix.length).join("").trimEnd() + suffix;
  }
  return next;
}

export function addTheme(design: StoreDesign, id: string, duplicate: boolean) {
  if (design.themes.length >= maxThemes || design.themes.some(theme => theme.id === id)) return design;
  const original = design.themes.find(theme => theme.id === design.themeId);
  const theme = duplicate && original ? { ...original, id } : makeTheme(id);
  theme.name = uniqueName(theme.name, design.themes.map(item => item.name));
  return { ...design, themes: [...design.themes, theme], themeId: id };
}

export function removeTheme(design: StoreDesign, id: string) {
  const themes = design.themes.filter(theme => theme.id !== id);
  if (!themes.length || themes.length === design.themes.length) return design;
  return { ...design, themes, themeId: design.themeId === id ? themes[0].id : design.themeId };
}

export function addTab(design: StoreDesign, id: string, original?: Tab) {
  if (design.tabs.length >= maxTabs || design.tabs.some(tab => tab.id === id)) return design;
  const tab = original ? { ...original, id, productIds: [...original.productIds] } : makeTab(id);
  tab.en = uniqueName(tab.en, design.tabs.map(item => item.en));
  tab.ta = uniqueName(tab.ta, design.tabs.map(item => item.ta));
  const blocks = original ? design.blocks.map(block => block.tabIds.includes(original.id)
    ? { ...block, tabIds: [...block.tabIds, id] } : block) : design.blocks;
  return { ...design, tabs: [...design.tabs, tab], blocks };
}

export function removeTab(design: StoreDesign, id: string) {
  const tabs = design.tabs.filter(tab => tab.id !== id);
  if (!tabs.length || tabs.length === design.tabs.length) return design;
  const blocks = design.blocks.map(block => {
    const tabIds = block.tabIds.filter(tab => tab !== id);
    // An empty scope normally means every tab. Do not expose a targeted block to all shoppers.
    const hidden = block.hidden || (block.tabIds.length > 0 && tabIds.length === 0);
    return { ...block, tabIds, hidden, target: block.target === id ? "" : block.target };
  });
  if (blocks.every(block => block.hidden)) return design;
  return { ...design, tabs, blocks, defaultTabId: design.defaultTabId === id ? tabs[0].id : design.defaultTabId };
}
