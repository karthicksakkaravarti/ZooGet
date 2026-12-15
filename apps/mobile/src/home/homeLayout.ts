import { filterCatalogProducts, type CatalogProduct } from '@zooget/core';

const sections = ['campaign', 'collections', 'featured', 'products'] as const;
const categories = ['produce', 'pantry', 'household'] as const;
export type Category = CatalogProduct['category'];
export type Selection = Category | 'all';
export type Sort = 'default' | 'offers' | 'price' | 'deals';
export type HomeLayout = {
  schema: 1;
  theme: 'winter' | 'sunrise' | 'leaf';
  bannerEn: string;
  bannerTa: string;
  sections: readonly (typeof sections[number])[];
  featuredIds: readonly string[];
};

export const defaultHomeLayout: HomeLayout = {
  schema: 1, theme: 'winter', bannerEn: 'Winter sale', bannerTa: 'குளிர்காலச் சலுகை', sections, featuredIds: [],
};

const uuid = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
function validTitle(value: unknown): value is string {
  return typeof value === 'string' && value.trim().length > 0 && Array.from(value).length <= 60 &&
    !/[\u0000-\u001f\u007f-\u009f\u2028\u2029\ud800-\udfff]/u.test(value);
}

// Keep the server contract declarative. Only known fields enter the renderer.
export function resolveHomeLayout(value: unknown): HomeLayout {
  if (!value || typeof value !== 'object' || Array.isArray(value) ||
    Object.keys(value).length !== Object.keys(defaultHomeLayout).length) return defaultHomeLayout;
  const { schema, theme, bannerEn, bannerTa, sections: order, featuredIds } = value as Partial<HomeLayout>;
  if (schema !== 1 || (theme !== 'winter' && theme !== 'sunrise' && theme !== 'leaf') ||
    !validTitle(bannerEn) || !validTitle(bannerTa) || !Array.isArray(order) ||
    order.length > sections.length || !order.includes('products') ||
    !order.every(section => sections.includes(section)) || new Set(order).size !== order.length ||
    !Array.isArray(featuredIds) || featuredIds.length > 12 ||
    !featuredIds.every(id => typeof id === 'string' && id.length === 36 && uuid.test(id))) {
    return defaultHomeLayout;
  }
  const ids = featuredIds.map(id => id.toLowerCase());
  if (new Set(ids).size !== ids.length) return defaultHomeLayout;
  return { schema, theme, bannerEn, bannerTa, sections: [...order], featuredIds: ids };
}

export function savingPercent(product: CatalogProduct) {
  const { pricePaise: price, printedMrpPaise: mrp } = product;
  if (!mrp || !Number.isSafeInteger(mrp) || !Number.isSafeInteger(price) || price <= 0 || mrp <= price) return 0;
  return Math.floor((mrp - price) * 100 / mrp);
}

export type Group = { category: Category; count: number; saving: number };
export type HomeRow =
  | { type: 'campaign'; key: string; hero: CatalogProduct }
  | { type: 'collections' | 'products'; key: string }
  | { type: 'featured' | 'grid'; key: string; items: readonly CatalogProduct[] };

// Use canonical UUIDs only for lookup. All events must carry the original ID emitted by the host.
export function homeRows(products: readonly CatalogProduct[], layout: HomeLayout, columns: number,
  filter: { category: Selection; query: string; sort: Sort }) {
  const byID = new Map(products.map(product => [product.id.toLowerCase(), product]));
  const featured = layout.featuredIds.flatMap(id => byID.get(id.toLowerCase()) ?? []);
  const groups: Group[] = categories.map(category => {
    const items = products.filter(product => product.category === category);
    const saving = items.reduce((max, product) => Math.max(max, savingPercent(product)), 0);
    return { category, count: items.length, saving };
  }).filter(group => group.count > 0);
  const category = groups.some(group => group.category === filter.category) ? filter.category : 'all';
  const search = filter.query.trim();
  const filtered = category !== 'all' || Boolean(search) || filter.sort !== 'default';
  const matches = filterCatalogProducts(products, { category, search, includePackSize: true });
  if (filter.sort === 'price') matches.sort((a, b) => a.pricePaise - b.pricePaise);
  if (filter.sort === 'offers') matches.sort((a, b) => savingPercent(b) - savingPercent(a));
  const visible = filter.sort === 'deals' ? matches.filter(product => savingPercent(product) > 0) : matches;
  const hero = featured[0] ?? products[0];
  const rows: HomeRow[] = [];
  for (const type of layout.sections) {
    if (type === 'products') {
      rows.push({ type, key: type });
      const stride = Number.isInteger(columns) && columns > 0 ? columns : 1;
      for (let index = 0; index < visible.length; index += stride) {
        rows.push({ type: 'grid', key: 'grid-' + visible[index].id, items: visible.slice(index, index + stride) });
      }
    } else if (!filtered && hero) {
      if (type === 'campaign') rows.push({ type, key: type, hero });
      if (type === 'collections') rows.push({ type, key: type });
      if (type === 'featured' && featured.length) rows.push({ type, key: type, items: featured });
    }
  }
  return { category, groups, rows, filtered, empty: visible.length === 0 };
}
