import { filterCatalogProducts, type CatalogProduct } from '@zooget/core';
import {
  type Block, type StoreDesign, type Tab, selectProducts, visibleBlocks,
} from '@zooget/core/store-design';

export type HomeSort = 'default' | 'offers' | 'price' | 'deals';
export type HomeFilter = { tabId: string; query: string; sort: HomeSort };
export type DesignRow =
  | { key: string; kind: 'block'; block: Block; items: CatalogProduct[] }
  | { key: string; kind: 'grid'; block: Block | null; items: CatalogProduct[]; columns: number }
  | { key: string; kind: 'results' }
  | { key: string; kind: 'empty' };
export type Shortcut = { tab: Tab; count: number; saving: number };

export function discount(product: CatalogProduct) {
  const { pricePaise: price, printedMrpPaise: mrp } = product;
  if (!mrp || !Number.isSafeInteger(mrp) || !Number.isSafeInteger(price) || price <= 0 || mrp <= price) return 0;
  return Math.floor((mrp - price) * 100 / mrp);
}

// The selected tab owns the search scope. Display blocks can narrow that scope, never expand it.
function matches(items: CatalogProduct[], { query, sort }: HomeFilter) {
  const rows = filterCatalogProducts(items, { category: 'all', search: query, includePackSize: true });
  switch (sort) {
    case 'offers': return rows.sort((a, b) => discount(b) - discount(a));
    case 'price': return rows.sort((a, b) => a.pricePaise - b.pricePaise);
    case 'deals': return rows.filter(product => discount(product) > 0);
    default: return rows;
  }
}

export function gridLayout(width: number, fontScale: number, count: number) {
  const available = Math.max(1, width - 24);
  const minimum = Math.ceil(104 * Math.max(fontScale, 1));
  const limit = fontScale >= 1.35 ? 1 : Math.max(1, Math.floor((available + 10) / (minimum + 10)));
  const columns = Math.max(1, Math.min(3, count, limit));
  const cardWidth = Math.floor((available - (columns - 1) * 10) / columns);
  return { columns, cardWidth };
}

// Flatten product rows into the same vertical virtualized list as banners and headings.
// Keys are local to a block, as the same item can be assigned to several shelves and grids.
export function designPage(layout: StoreDesign, products: readonly CatalogProduct[], filter: HomeFilter,
  width: number, fontScale: number) {
  const theme = layout.themes.find(entry => entry.id === layout.themeId)!;
  const main = layout.tabs.find(tab => tab.id === layout.defaultTabId)!;
  const active = layout.tabs.find(tab => tab.id === filter.tabId) ?? main;
  const items = selectProducts(products, active);
  const shortcuts = layout.tabs.filter(tab => tab.id !== main.id).map(tab => {
    const available = selectProducts(products, tab);
    const saving = available.reduce((maximum, product) => Math.max(maximum, discount(product)), 0);
    return { tab, count: available.length, saving };
  });
  const visible = visibleBlocks(layout, active.id);
  const hasSearch = visible.some(block => block.kind === 'search');
  const back = active.id !== main.id && !visible.some(block => block.kind === 'tabs');
  const filtering = hasSearch && active.id === filter.tabId && (Boolean(filter.query.trim()) || filter.sort !== 'default');
  const pinned: Block[] = [];
  for (const block of visible) {
    if (block.kind !== 'search' && block.kind !== 'tabs') break;
    // Let a tall tab heading scroll away so large type cannot cover the entire product list.
    if (block.kind === 'tabs') {
      const length = Math.max(block.en.trim().length, block.ta.trim().length);
      const font = Math.max(12, Math.min(40, block.size)) * fontScale;
      if (fontScale >= 1.5 || length * font > width * 3) break;
    }
    pinned.push(block);
  }
  const rows: DesignRow[] = [];
  function addGrid(block: Block | null, selection: CatalogProduct[]) {
    // Results follow the first visible product grid. A search-only tab uses the new grid default.
    const { columns } = gridLayout(width, fontScale, block?.columns ?? visible.find(b => b.kind === 'grid')?.columns ?? 3);
    for (let start = 0; start < selection.length; start += columns) {
      const key = [block ? 'grid-' + block.id : 'results', selection[start].id].join(':');
      rows.push({ key, kind: 'grid', block, items: selection.slice(start, start + columns), columns });
    }
  }
  for (const block of visible.slice(pinned.length)) {
    if (filtering && block.kind !== 'search' && block.kind !== 'tabs') continue;
    if (block.kind === 'collections' && !shortcuts.length) continue;
    const productBlock = block.kind === 'grid' || block.kind === 'shelf' || block.kind === 'campaign';
    const selection = productBlock ? selectProducts(items, block) : [];
    if (productBlock && selection.length === 0) continue;
    rows.push({ key: 'block-' + block.id, kind: 'block', block,
      items: block.kind === 'campaign' ? selection.slice(0, 1) : block.kind === 'shelf' ? selection : [] });
    if (block.kind === 'grid') addGrid(block, selection);
  }
  if (filtering) {
    const results = matches(items, filter);
    rows.push({ key: 'results', kind: 'results' });
    if (results.length) addGrid(null, results);
    else rows.push({ key: 'empty', kind: 'empty' });
  } else if (!rows.some(row => row.kind !== 'block' || !['search', 'tabs', 'spacer'].includes(row.block.kind))) {
    rows.push({ key: 'empty', kind: 'empty' });
  }
  return { theme, main, active, shortcuts, pinned, rows, filtering, back, hasSearch };
}
