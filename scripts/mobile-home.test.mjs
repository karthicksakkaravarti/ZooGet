import assert from 'node:assert/strict';
import test from 'node:test';

import { bindNativeCatalog } from '../apps/mobile/src/catalog/nativeCatalog.ts';
import { defaultHomeLayout, homeRows, resolveHomeLayout, savingPercent } from '../apps/mobile/src/home/homeLayout.ts';

const layout = {
  schema: 1, theme: 'winter', bannerEn: 'Winter sale', bannerTa: 'குளிர்காலச் சலுகை',
  sections: ['campaign', 'collections', 'featured', 'products'], featuredIds: [],
};
const id = index => 'FA7FAE00-CC85-4B10-8910-' + String(index).padStart(12, '0');
const rice = Object.freeze({
  id: id(1), slug: 'rice', nameEn: 'Ponni Rice', nameTa: 'பொன்னி அரிசி', packSize: '1 kg',
  pricePaise: 8895, printedMrpPaise: 10000, category: 'pantry', aliasesTa: ['சோறு'],
});
const tomato = Object.freeze({
  id: id(2), slug: 'tomato', nameEn: 'Tomato', nameTa: 'தக்காளி', packSize: '500 g',
  pricePaise: 4100, category: 'produce',
});
const products = Object.freeze([rice, tomato]);
const filter = { category: 'all', query: '', sort: 'default' };
const grid = rows => rows.filter(row => row.type === 'grid').flatMap(row => row.items);

test('Home layouts require an ordered subset with products, supported themes and plain bilingual titles', () => {
  assert.deepEqual(defaultHomeLayout, layout);
  for (const theme of ['winter', 'leaf', 'sunrise']) {
    const value = { ...layout, theme, sections: ['products'], bannerEn: '🍎'.repeat(60) };
    assert.deepEqual(resolveHomeLayout(value), value);
  }
  for (const patch of [
    { schema: 2 }, { theme: 'custom' }, { sections: [] }, { sections: 'products' }, { sections: ['featured'] },
    { sections: ['products', 'products'] }, { sections: ['products', 'unknown'] }, { bannerEn: '   ' },
    { bannerTa: '' }, { bannerTa: '🍎'.repeat(61) }, { bannerEn: '\uD801' }, { bannerTa: '\u2028hello' },
    { bannerEn: 'a\nb' }, { bannerTa: null }, { externalURL: 'https://example.com' }, { featuredIds: null },
    { featuredIds: ['malformed'] }, { featuredIds: [id(1), id(1).toLowerCase()] },
    { featuredIds: Array.from({ length: 13 }, (_, i) => id(i)) },
  ]) {
    assert.equal(resolveHomeLayout({ ...layout, theme: 'leaf', ...patch }), defaultHomeLayout);
  }
  for (const value of [null, undefined, true, {}, [], 1]) assert.equal(resolveHomeLayout(value), defaultHomeLayout);
});

test('Home resolves featured IDs against available stock in admin order and emits original host IDs', () => {
  const featuredIds = [id(99), id(2), id(1)];
  const custom = resolveHomeLayout({ ...layout, featuredIds, sections: ['featured', 'products', 'campaign'] });
  assert.deepEqual(custom.featuredIds, featuredIds.map(value => value.toLowerCase()));
  const page = homeRows(products, custom, 2, filter);
  assert.deepEqual(page.rows.map(row => row.type), ['featured', 'products', 'grid', 'campaign']);
  assert.deepEqual(page.rows[0].items, [tomato, rice]);
  assert.equal(page.rows[3].hero, tomato);
  assert.equal(page.rows[3].hero.id, id(2));
  assert.deepEqual(grid(page.rows), products);
  assert.deepEqual(page.groups, [
    { category: 'produce', count: 1, saving: 0 }, { category: 'pantry', count: 1, saving: 11 },
  ]);
  const restocked = { ...rice, pricePaise: 9900 };
  const update = homeRows([restocked], custom, 2, filter);
  assert.equal(update.rows[3].hero, restocked);
  assert.deepEqual(update.groups, [{ category: 'pantry', count: 1, saving: 1 }]);
});

test('Empty shelves, missing picks and a removed category cannot leave phantom sections or products', () => {
  const empty = homeRows([], layout, 2, filter);
  assert.equal(empty.empty, true);
  assert.deepEqual(empty.rows.map(row => row.type), ['products']);
  assert.deepEqual(empty.groups, []);
  const page = homeRows([rice], { ...layout, featuredIds: [id(2)] }, 2, { ...filter, category: 'produce' });
  assert.equal(page.category, 'all');
  assert.equal(page.rows[0].hero, rice);
  assert.deepEqual(page.rows.map(row => row.type), ['campaign', 'collections', 'products', 'grid']);
  assert.deepEqual(grid(page.rows), [rice]);
});

test('Large stores render bounded product rows and preserve merchant order, including trailing rows', () => {
  const catalog = Array.from({ length: 301 }, (_, i) => ({ ...rice, id: id(i) }));
  for (const columns of [1, 2, 3]) {
    const { rows } = homeRows(catalog, layout, columns, filter);
    const productRows = rows.filter(row => row.type === 'grid');
    assert.equal(productRows.length, Math.ceil(catalog.length / columns));
    assert.ok(productRows.every(row => row.items.length <= columns));
    assert.deepEqual(grid(rows), catalog);
    assert.equal(new Set(rows.map(row => row.key)).size, rows.length);
  }
});

test('Search, categories and sort operate on current real rows without resetting selection on stock refresh', () => {
  for (const query of ['PONNI', 'அரிசி', 'சோறு', '1 kg']) {
    const page = homeRows(products, layout, 2, { ...filter, query });
    assert.deepEqual(page.rows.map(row => row.type), ['products', 'grid']);
    assert.deepEqual(grid(page.rows), [rice]);
  }
  const produce = { ...filter, category: 'produce' };
  assert.deepEqual(grid(homeRows(products, layout, 2, produce).rows), [tomato]);
  const apple = { ...tomato, id: id(3), nameEn: 'Apple', printedMrpPaise: 6000 };
  const updated = homeRows([...products, apple], layout, 2, produce);
  assert.equal(updated.category, 'produce');
  assert.deepEqual(grid(updated.rows), [tomato, apple]);
  assert.equal(updated.groups[0].saving, 31);
  assert.deepEqual(grid(homeRows(products, layout, 2, { ...filter, sort: 'price' }).rows), [tomato, rice]);
  assert.deepEqual(grid(homeRows(products, layout, 2, { ...filter, sort: 'deals' }).rows), [rice]);
  assert.deepEqual(grid(homeRows([tomato, rice], layout, 2, { ...filter, sort: 'offers' }).rows), [rice, tomato]);
  assert.equal(homeRows(products, layout, 2, { ...filter, query: 'none' }).empty, true);
});

test('Home savings round down and never infer a discount from missing, invalid or lower printed prices', () => {
  for (const printedMrpPaise of [undefined, 0, 7000, 8895, 8896, -1, 9500.1, NaN, Infinity, '10000']) {
    assert.equal(savingPercent({ ...rice, printedMrpPaise }), 0);
  }
  assert.equal(savingPercent(rice), 11);
  assert.equal(savingPercent({ ...rice, pricePaise: 0 }), 0);
});

test('Pull to refresh is optional and cannot use stale or locked catalog revisions', () => {
  const calls = [];
  const props = { surfaceID: 'home', revision: 'a', language: 'en', products, quantities: {}, locked: false, allowSampleArt: false };
  const events = { ready() {}, change() {}, failed() {}, refresh: (...args) => calls.push(args) };
  let active = true;
  const page = bindNativeCatalog(props, events, () => active);
  page.refresh();
  active = false;
  page.refresh();
  bindNativeCatalog({ ...props, locked: true }, events).refresh();
  assert.deepEqual(calls, [['home', 'a']]);
  assert.equal(bindNativeCatalog(props, { ...events, refresh: undefined }).refresh, undefined);
});
