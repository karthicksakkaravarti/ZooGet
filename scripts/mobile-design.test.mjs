import assert from 'node:assert/strict';
import test from 'node:test';
import { convertLegacy, defaultDesign, isStoreDesign, makeBlock, makeTab, makeTheme } from '../packages/core/src/store-design.ts';
import { designPage, gridLayout } from '../packages/core/src/design-page.ts';

const id = index => 'fba28bd1-5331-4842-8894-' + String(index).padStart(12, '0');
const rice = Object.freeze({ id: id(1).toUpperCase(), slug: 'rice', nameEn: 'Rice', nameTa: 'அரிசி',
  packSize: '1 kg', pricePaise: 8501, printedMrpPaise: 10000, category: 'pantry' });
const tomato = Object.freeze({ id: id(2), slug: 'tomato', nameEn: 'Tomato', nameTa: 'தக்காளி',
  packSize: '500 g', pricePaise: 2800, category: 'produce' });
const pear = Object.freeze({ id: id(3), slug: 'pear', nameEn: 'Pear', nameTa: 'பேரிக்காய்',
  packSize: '250 g', pricePaise: 4200, printedMrpPaise: 5100, category: 'produce', aliasesEn: ['Nashi'] });
const catalog = Object.freeze([rice, tomato, pear]);
const page = (layout, filter = {}, products = catalog, width = 390, fontScale = 1) => {
  assert.ok(isStoreDesign(layout));
  return designPage(layout, products, { tabId: layout.defaultTabId, query: '', sort: 'default', ...filter }, width, fontScale);
};
const grid = p => p.rows.filter(row => row.kind === 'grid').flatMap(row => row.items);
const blocks = p => p.rows.filter(row => row.kind === 'block').map(row => row.block.id);
const block = (p, id) => p.rows.find(row => row.kind === 'block' && row.block.id === id);
const handpicked = (kind, key, ...ids) => ({ ...makeBlock(kind, key), source: 'manual', productIds: ids });

test('Initial Home uses the actual catalog and pins only leading search and tabs', () => {
  const p = page(defaultDesign());
  assert.equal(p.theme.id, 'winter');
  assert.deepEqual(p.pinned.map(item => item.kind), ['search', 'tabs']);
  assert.deepEqual(blocks(p), ['campaign', 'collections', 'grid']);
  assert.deepEqual(block(p, 'campaign').items, [rice]);
  assert.deepEqual(grid(p), catalog);
  assert.deepEqual(p.shortcuts.map(({ tab, count, saving }) => [tab.id, count, saving]), [
    ['produce', 2, 17], ['pantry', 1, 14], ['household', 0, 0],
  ]);
  const produce = page(defaultDesign(), { tabId: 'produce' });
  assert.deepEqual(blocks(produce), ['grid']);
  assert.deepEqual(grid(produce), [tomato, pear]);
});

test('Arbitrary theme, default tab, block ordering, image targets and repeated block types survive projection', () => {
  const layout = defaultDesign();
  const theme = { ...makeTheme('market'), canvas: '#3f381a', radius: 0, ink: '#fffFc2' };
  layout.themes.push(theme);
  layout.themeId = theme.id;
  layout.tabs.unshift({ ...makeTab('garden'), productIds: [id(3), id(1)] });
  layout.defaultTabId = 'garden';
  const promo = { ...makeBlock('banner', 'promo'), target: 'pantry', image: id(4) + '.jpg', en: '', ta: '' };
  layout.blocks = [
    { ...makeBlock('text', 'not-visible'), hidden: true },
    { ...makeBlock('text', 'wrong-tab'), tabIds: ['produce'] },
    promo, makeBlock('tabs', 'nav'), makeBlock('spacer', 'gap'), makeBlock('search', 'query'),
    makeBlock('banner', 'second'), makeBlock('grid', 'shop'), makeBlock('grid', 'shop2'),
  ];
  const p = page(layout);
  assert.equal(p.theme, theme);
  assert.equal(p.main.id, 'garden');
  assert.equal(p.active.id, 'garden');
  assert.deepEqual(p.pinned, []);
  assert.equal(block(p, 'promo').block, promo);
  assert.deepEqual(blocks(p), ['promo', 'nav', 'gap', 'query', 'second', 'shop', 'shop2']);
  assert.equal(new Set(p.rows.map(row => row.key)).size, p.rows.length);
  assert.deepEqual(grid(p), [pear, rice, pear, rice]);
  assert.deepEqual(p.shortcuts.map(group => group.tab.id), ['all', 'produce', 'pantry', 'household']);
  assert.deepEqual(blocks(page(layout, { query: 'Rice' })), ['nav', 'query']);
});

test('Campaign, shelf and product grids intersect manual selections with tab scope without changing native IDs', () => {
  const layout = defaultDesign();
  layout.tabs.push({ ...makeTab('local'), productIds: [id(2), id(1)] });
  const ids = [id(99), id(3), id(1), id(2)];
  layout.blocks = [
    handpicked('campaign', 'lead', ...ids), handpicked('shelf', 'picks', ...ids),
    handpicked('grid', 'main', ...ids), { ...makeBlock('grid', 'fruit'), source: 'produce' },
  ];
  const p = page(layout, { tabId: 'local' });
  assert.equal(p.back, true);
  assert.equal(block(p, 'lead').items[0], rice);
  assert.equal(block(p, 'lead').items[0].id, id(1).toUpperCase());
  assert.deepEqual(block(p, 'picks').items, [rice, tomato]);
  assert.deepEqual(grid(p), [rice, tomato, tomato]);
  const refreshed = page(layout, { tabId: 'local' }, [pear, tomato]);
  assert.equal(block(refreshed, 'lead').items[0], tomato);
  assert.deepEqual(block(refreshed, 'picks').items, [tomato]);
});

test('No substitution for empty collections, hidden blocks or stale handpicked IDs', () => {
  const layout = defaultDesign();
  layout.tabs.push(makeTab('empty'));
  layout.blocks = [
    handpicked('campaign', 'lead', id(50)), handpicked('shelf', 'gone', id(41)), handpicked('grid', 'none'),
  ];
  for (const tabId of ['all', 'empty']) {
    const p = page(layout, { tabId });
    assert.deepEqual(p.rows.map(row => row.kind), ['empty']);
    assert.equal(p.back, tabId !== 'all');
  }
  const p = page(defaultDesign(), { tabId: 'household' });
  assert.deepEqual(grid(p), []);
  assert.equal(p.rows.at(-1).kind, 'empty');
  const empty = page(defaultDesign(), {}, []);
  assert.equal(block(empty, 'campaign'), undefined);
  assert.deepEqual(grid(empty), []);
});

test('Search and offer filters are scoped to the active tab with Tamil, pack and alias support', () => {
  const layout = defaultDesign();
  const produce = { tabId: 'produce' };
  for (const query of ['Nashi', 'பேரிக்காய்', '250 g']) {
    const p = page(layout, { ...produce, query });
    assert.deepEqual(grid(p), [pear]);
    assert.equal(p.filtering, true);
  }
  assert.deepEqual(grid(page(layout, { ...produce, sort: 'deals' })), [pear]);
  assert.deepEqual(grid(page(layout, { ...produce, sort: 'offers' })), [pear, tomato]);
  assert.deepEqual(grid(page(layout, { ...produce, sort: 'price' })), [tomato, pear]);
  const noMatch = page(layout, { ...produce, query: 'Rice' });
  assert.deepEqual(grid(noMatch), []);
  assert.equal(noMatch.rows.at(-1).kind, 'empty');
  assert.deepEqual(catalog, [rice, tomato, pear]);
});

test('Retired tabs and hidden controls discard stale search scope on a publication change', () => {
  const layout = defaultDesign();
  const retired = page(layout, { tabId: 'removed', query: 'Nashi', sort: 'deals' });
  assert.equal(retired.active.id, layout.defaultTabId);
  assert.equal(retired.filtering, false);
  assert.deepEqual(grid(retired), catalog);
  layout.blocks.find(item => item.kind === 'search').tabIds = ['all'];
  layout.blocks.find(item => item.kind === 'tabs').hidden = true;
  const p = page(layout, { tabId: 'produce', query: 'Nashi' });
  assert.equal(p.back, true);
  assert.equal(p.filtering, false);
  assert.equal(p.hasSearch, false);
  assert.deepEqual(grid(p), [tomato, pear]);
});

test('Large type and long tab headings scroll without obscuring products or hiding navigation', () => {
  const layout = defaultDesign();
  for (const scale of [2, 1]) {
    if (scale === 1) {
      const tabs = layout.blocks.find(block => block.kind === 'tabs');
      tabs.en = 'Long heading '.repeat(12);
      tabs.size = 40;
    }
    const p = page(layout, {}, catalog, 320, scale);
    assert.deepEqual(p.pinned.map(b => b.kind), ['search']);
    assert.equal(blocks(p)[0], 'tabs');
    assert.deepEqual(grid(p), catalog);
  }
});

test('New grids and search use three columns when space permits and respect existing staff settings', () => {
  const layout = defaultDesign();
  const gridBlock = layout.blocks.find(b => b.kind === 'grid');
  const columns = (query = '', width = 390, scale = 1) =>
    page(layout, { query }, catalog, width, scale).rows.find(row => row.kind === 'grid').columns;
  assert.equal(gridBlock.columns, 3);
  assert.equal(columns(), 3);
  assert.equal(columns('Rice'), 3);
  assert.equal(columns('Rice', 320), 2);
  assert.equal(columns('', 390, 1.5), 1);
  for (const n of [1, 2]) {
    gridBlock.columns = n;
    assert.equal(columns(), n);
    assert.equal(columns('Rice'), n);
  }
  gridBlock.hidden = true;
  assert.equal(columns('Rice'), 3);
});

test('Product rows stay virtualizable at all column counts and leave room for two 44pt compact controls', () => {
  const products = Array.from({ length: 401 }, (_, i) => ({ ...rice, id: id(i) }));
  for (const count of [1, 2, 3]) {
    const layout = defaultDesign();
    layout.blocks = [{ ...makeBlock('grid', 'large'), columns: count }];
    for (const width of [280, 320, 360, 390, 430, 560]) for (const scale of [1, 1.15, 1.35, 2]) {
      const { columns, cardWidth } = gridLayout(width, scale, count);
      if (width === 390 && scale === 1) assert.equal(columns, count);
      if (scale >= 1.35) assert.equal(columns, 1);
      assert.ok(cardWidth * columns + 10 * (columns - 1) <= width - 24);
      assert.ok(cardWidth - 14 >= 88);
      const p = page(layout, {}, products, width, scale);
      assert.equal(p.rows.length, 1 + Math.ceil(products.length / columns));
      assert.deepEqual(grid(p), products);
    }
  }
});

test('Converted V1 featured products retain their order for shelf and hero without preview substitutes', () => {
  const layout = convertLegacy({
    theme: 'leaf', bannerEn: 'Fresh arrivals', bannerTa: 'புதிய வரவுகள்',
    sections: ['featured', 'campaign', 'products'], featuredIds: [id(3), id(1)],
  });
  const p = page(layout);
  assert.deepEqual(blocks(p), ['shelf', 'campaign', 'grid']);
  assert.deepEqual(block(p, 'shelf').items, [pear, rice]);
  assert.equal(block(p, 'campaign').items[0], pear);
  const removed = page(layout, {}, [tomato]);
  assert.deepEqual(blocks(removed), ['grid']);
  assert.deepEqual(grid(removed), [tomato]);
});
