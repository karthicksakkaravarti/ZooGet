// Shared declarative contract. No URLs, prices, or executable actions are accepted.
export type Source = 'all' | 'manual' | 'produce' | 'pantry' | 'household';
export type Theme = {
  id: string; name: string; header: string; rail: string; canvas: string; ink: string;
  accent: string; tile: string; decoration: 'snow' | 'plain'; radius: number;
};
export type Tab = {
  id: string; en: string; ta: string; icon: 'all' | 'produce' | 'pantry' | 'household' | 'dairy' | 'bakery' | 'snacks' | 'care';
  image: string; source: Source; productIds: string[];
};
export type BlockKind = 'search' | 'tabs' | 'campaign' | 'banner' | 'collections' | 'shelf' | 'grid' | 'text' | 'spacer';
export type Block = {
  id: string; kind: BlockKind; en: string; ta: string; image: string; target: string;
  source: Source; productIds: string[]; tabIds: string[]; size: number; columns: number;
  background: string; foreground: string; align: 'left' | 'center' | 'right'; hidden: boolean;
};
export type StoreDesign = {
  schema: 2; themes: Theme[]; themeId: string; tabs: Tab[]; defaultTabId: string; blocks: Block[];
};
export type StorePublication = {revision: number; layout: StoreDesign; canUndo: boolean};

export function makeTheme(id: string): Theme {
  return { id, name: 'Ocean', header: '#113A66', rail: '#145D84', canvas: '#F0F7FB', ink: '#0B2245',
    accent: '#FFB419', tile: '#FFFFFF', decoration: 'plain', radius: 16 };
}

export function makeTab(id: string): Tab {
  return { id, en: 'New tab', ta: 'புதிய பகுதி', source: 'manual', icon: 'all', image: '', productIds: [] };
}

const labels: Record<BlockKind, [string, string]> = {
  campaign: ['Winter sale', 'குளிர்காலச் சலுகை'],
  banner: ['Fresh arrivals', 'புதிய வரவுகள்'],
  collections: ['Shop by category', 'வகை வாரியாக வாங்குங்கள்'],
  shelf: ['Handpicked for you', 'உங்களுக்காகத் தேர்ந்தெடுத்தவை'],
  grid: ['Shop all products', 'அனைத்துப் பொருட்கள்'],
  search: ['Search groceries', 'மளிகைப் பொருட்களைத் தேடுங்கள்'],
  tabs: ['', ''], text: ['Explore the store', 'கடையைப் பாருங்கள்'], spacer: ['', '']
};
export function makeBlock(kind: BlockKind, id: string): Block {
  const [en, ta] = labels[kind];
  const size = kind === 'banner' ? 164 : kind === 'text' ? 22 : kind === 'spacer' ? 16 : 18;
  return { id, kind, en, ta, size, columns: kind === 'grid' ? 3 : 2, hidden: false, image: '', target: '', source: 'all',
    align: kind === 'banner' || kind === 'campaign' ? 'center' : 'left', productIds: [], tabIds: [],
    background: '', foreground: '' };
}

export function defaultDesign(): StoreDesign {
  const winter: Theme = { ...makeTheme('winter'), name: 'Winter', header: '#215FAF', rail: '#3985D3',
    canvas: '#EDF6FF', decoration: 'snow', accent: '#FFA600' };
  const sunrise: Theme = { ...makeTheme('sunrise'), name: 'Sunrise', header: '#A03822', rail: '#C34C24',
    canvas: '#FFF6ED', accent: '#FFC044' };
  const leaf: Theme = { ...makeTheme('leaf'), name: 'Leaf', header: '#09533D', rail: '#187456',
    canvas: '#F2FAF5', accent: '#FAD167' };
  const tabs: Tab[] = [
    { ...makeTab('all'), en: 'All', ta: 'அனைத்தும்', source: 'all' },
    { ...makeTab('produce'), en: 'Produce', ta: 'விளைபொருட்கள்', source: 'produce', icon: 'produce' },
    { ...makeTab('pantry'), en: 'Pantry', ta: 'மளிகை', source: 'pantry', icon: 'pantry' },
    { ...makeTab('household'), en: 'Household', ta: 'வீட்டு உபயோகம்', source: 'household', icon: 'household' }
  ];
  const kinds: BlockKind[] = ['search', 'tabs', 'campaign', 'collections', 'shelf', 'grid'];
  const blocks = kinds.map(kind => makeBlock(kind, kind));
  for (const block of blocks) {
    if (['campaign','collections','shelf'].includes(block.kind)) block.tabIds = ['all'];
    if (block.kind === 'shelf') block.source = 'manual';
  }
  return { schema: 2, themes: [winter, sunrise, leaf], themeId: 'winter', tabs, defaultTabId: 'all', blocks };
}

export function convertLegacy(layout: {theme: string; bannerEn: string; bannerTa: string; sections: readonly string[];
  featuredIds: readonly string[]}): StoreDesign {
  const result = defaultDesign();
  result.themeId = layout.theme;
  const rename: Record<string, string> = { featured: 'shelf', products: 'grid' };
  const order = ['search', 'tabs', ...layout.sections.map(key => rename[key] || key)];
  result.blocks = order.flatMap(id => result.blocks.filter(b => b.id === id));
  for (const block of result.blocks) {
    if (block.kind === 'campaign') {
      block.en = layout.bannerEn;
      block.ta = layout.bannerTa;
      if (layout.featuredIds.length) block.source = 'manual';
    }
    if (block.kind === 'campaign' || block.kind === 'shelf') block.productIds = [...layout.featuredIds];
  }
  return result;
}

type Data = Record<string, unknown>;
function keys(value: unknown, names: string): value is Data {
  if (!value || typeof value !== 'object' || Array.isArray(value)) return false;
  const required = names.split(' ');
  return Object.keys(value).length === required.length &&
    required.every(name => Object.prototype.hasOwnProperty.call(value, name));
}

const idPattern = /^[A-Za-z0-9_-]{1,48}$/;
const productPattern = /^[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12}$/;
const colorPattern = /^#[A-Fa-f0-9]{6}$/;
const validId = (id: unknown): id is string => typeof id === 'string' && idPattern.test(id);
const color = (value: unknown) => typeof value === 'string' && colorPattern.test(value);
const file = (value: unknown): value is string => typeof value === 'string' &&
  value.endsWith('.jpg') && productPattern.test(value.slice(0, -4));
const integer = (n: unknown, min: number, max: number) =>
  typeof n === 'number' && Number.isInteger(n) && n >= min && n <= max;
const oneOf = (value: unknown, list: string[]) => typeof value === 'string' && list.includes(value);
function copy(text: unknown, limit: number, optional = false) {
  return typeof text === 'string' && (optional || text.trim().length > 0) &&
    Array.from(text).length <= limit && !/[\u0000-\u001f\u007f-\u009f\u2028\u2029\ud800-\udfff]/u.test(text);
}
function unique(value: unknown, limit: number, valid: (item: unknown) => boolean) {
  return Array.isArray(value) && value.length <= limit && new Set(value).size === value.length && value.every(valid);
}
function selector(item: Data) {
  return oneOf(item.source, ['all','manual','produce','pantry','household']) &&
    unique(item.productIds, 100, id => typeof id === 'string' && productPattern.test(id)) &&
    (item.image === '' || file(item.image));
}
function palette(item: unknown): item is Theme {
  return keys(item,'id name header rail canvas ink accent tile decoration radius') &&
    validId(item.id) && copy(item.name,40) && oneOf(item.decoration,['snow','plain']) &&
    [item.header,item.rail,item.canvas,item.ink,item.accent,item.tile].every(color) && integer(item.radius,0,32);
}
function validTab(item: unknown): item is Tab {
  return keys(item,'id en ta icon image source productIds') && validId(item.id) && selector(item) &&
    copy(item.en,40) && copy(item.ta,40) &&
    oneOf(item.icon,['all','produce','pantry','household','dairy','bakery','snacks','care']);
}
function validBlock(item: unknown, tabs: Set<string>): item is Block {
  if (!keys(item,'id kind en ta image target source productIds tabIds size columns background foreground align hidden') ||
      !validId(item.id) || !oneOf(item.kind,Object.keys(labels)) || !selector(item)) return false;
  const required = item.kind === 'text' || (item.kind === 'banner' && item.image === '');
  return copy(item.en,160,!required) && copy(item.ta,160,!required) &&
    unique(item.tabIds,24,id => validId(id) && tabs.has(id)) &&
    (item.target === '' || (validId(item.target) && tabs.has(item.target))) &&
    (item.background === '' || color(item.background)) && (item.foreground === '' || color(item.foreground)) &&
    oneOf(item.align,['left','center','right']) && integer(item.size,8,400) &&
    integer(item.columns,1,3) && typeof item.hidden === 'boolean';
}

export function isStoreDesign(value: unknown): value is StoreDesign {
  if (!keys(value,'schema themes themeId tabs defaultTabId blocks') || value.schema !== 2 ||
      !validId(value.themeId) || !validId(value.defaultTabId)) return false;
  const { themes, tabs, blocks } = value;
  if (!Array.isArray(themes) || themes.length > 20 || !themes.every(palette) ||
      !Array.isArray(tabs) || tabs.length > 24 || !tabs.every(validTab) ||
      !Array.isArray(blocks) || blocks.length > 64) return false;
  const themeIds = new Set(themes.map(t => t.id));
  const tabIds = new Set(tabs.map(t => t.id));
  if (!themeIds.has(value.themeId) || !tabIds.has(value.defaultTabId) || themeIds.size !== themes.length ||
      tabIds.size !== tabs.length || !blocks.every(b => validBlock(b,tabIds)) ||
      !blocks.some(b => !b.hidden) || blocks.length !== new Set(blocks.map(b => b.id)).size ||
      ['search','tabs'].some(kind => blocks.filter(b => b.kind === kind).length > 1)) return false;
  // Count UTF-8 bytes without relying on TextEncoder in Hermes.
  let bytes = 0;
  for (const ch of JSON.stringify(value)) {
    const n = ch.codePointAt(0)!;
    bytes += n <= 127 ? 1 : n <= 2047 ? 2 : n <= 65535 ? 3 : 4;
    if (bytes > 160 * 1024) return false;
  }
  return true;
}

export function readStorePublication(value: unknown): StorePublication | null {
  if (!keys(value,'revision layout canUndo') || typeof value.revision !== 'number' ||
      !integer(value.revision,1,2147483647) || typeof value.canUndo !== 'boolean' ||
      !isStoreDesign(value.layout)) return null;
  return { revision: value.revision, layout: value.layout, canUndo: value.canUndo };
}

export function selectProducts<T extends {id:string;category:string}>(products: readonly T[],
  selection: Pick<Tab,'source'|'productIds'>): T[] {
  if (selection.source === 'manual') {
    const index = new Map(products.map(row => [row.id.toLowerCase(),row]));
    return selection.productIds.flatMap(id => index.get(id) ?? []);
  }
  return products.filter(p => selection.source === 'all' || p.category === selection.source);
}

export function visibleBlocks(layout: StoreDesign, tabId: string): Block[] {
  return layout.blocks.filter(b => !b.hidden && (!b.tabIds.length || b.tabIds.includes(tabId)));
}

export function mediaUrl(filename: string): string {
  return file(filename) ?
    'https://ylmsejecbgavymaqscjt.supabase.co/storage/v1/object/public/storefront-media/' + filename : '';
}

export function contrastColor(hex: string): string {
  const [r,g,b] = [1,3,5].map(i => {
    const n = parseInt(hex.slice(i, i + 2),16) / 255;
    return n <= 0.04045 ? n / 12.92 : Math.pow((n + 0.055) / 1.055,2.4);
  });
  return 0.2126*r + 0.7152*g + 0.0722*b < 0.211 ? '#FFFFFF' : '#0B2245';
}
