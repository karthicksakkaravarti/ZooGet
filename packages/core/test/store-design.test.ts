import assert from 'node:assert/strict';
import test from 'node:test';
import {
  convertLegacy, defaultDesign, isStoreDesign, makeBlock, makeTheme, mediaUrl, readStorePublication,
  selectProducts, visibleBlocks, type StoreDesign
} from '../src/store-design.ts';

const id = 'ae111111-1234-4321-98ab-000000000001';
const other = 'ae111111-1234-4321-98ab-000000000002';

test('preserves the published order, hero and translations when upgrading', () => {
  const layout = convertLegacy({theme: 'leaf', sections: ['featured','campaign','products'],
    bannerEn: 'New', bannerTa: 'புதிய', featuredIds: [id]});
  assert.equal(layout.themeId, 'leaf');
  assert.equal(layout.blocks[3].ta, 'புதிய');
  assert.deepEqual(layout.blocks[3].productIds, [id]);
  assert.deepEqual(visibleBlocks(layout, 'all').map(b => b.kind), ['search','tabs','shelf','campaign','grid']);
  assert.deepEqual(visibleBlocks(layout, 'pantry').map(b => b.kind), ['search','tabs','grid']);
  assert.ok(isStoreDesign(layout));
});

test('allows custom palettes, repeatable image banners and explicit default tabs', () => {
  const layout = defaultDesign();
  layout.themes = [makeTheme('monsoon')];
  layout.themeId = 'monsoon';
  layout.defaultTabId = 'pantry';
  layout.blocks.push({...makeBlock('banner','hero'), image: id + '.jpg', en: '', ta: '', target:'produce'},
    makeBlock('banner','second'));
  const write = {revision: 42, layout, canUndo: true};
  assert.deepEqual(readStorePublication(write), write);
  for (const revision of [0,1.1,'2',2147483648]) assert.equal(readStorePublication({...write,revision}),null);
  assert.match(mediaUrl(id + '.jpg'), /storefront-media\/ae111/);
  assert.equal(mediaUrl('https://example.org/' + id + '.jpg'), '');
  assert.equal(mediaUrl('../' + id + '.jpg'), '');
});

test('rejects dangling references, duplicate sections, executable fields and invalid media', () => {
  const invalid: ((layout: StoreDesign) => unknown)[] = [
    d => d.themeId = 'gone', d => d.defaultTabId = 'gone', d => d.blocks[2].target = 'gone',
    d => d.blocks[3].tabIds = ['missing'], d => d.tabs.push(d.tabs[1]), d => d.themes[0].canvas = 'red',
    d => d.blocks.push(makeBlock('search','other')), d => d.blocks[3].background = 'url(x)',
    d => d.tabs[0].image = id + '.png', d => d.blocks[0].en = 'title\n', d => d.tabs[0].en = ' ',
    d => d.blocks.forEach(b => b.hidden = true), d => d.blocks[3].columns = 4,
    d => Object.assign(d.blocks[0], {action:'fetch',price:10}), d => d.tabs[0].productIds = [id,id],
    d => d.blocks = Array.from({length:65},(_,i) => makeBlock('text', 'copy-' + i))
  ];
  for (const edit of invalid) {
    const layout = defaultDesign();
    edit(layout);
    assert.equal(isStoreDesign(layout),false,String(edit));
  }
});

test('manual choices order only eligible products and intersect with tab scope', () => {
  const products = [{id,category:'produce'},{id:other,category:'pantry'}];
  const picks = selectProducts(products,{source:'manual',productIds:[other,'unlisted',id]});
  assert.deepEqual(picks, [products[1],products[0]]);
  assert.deepEqual(selectProducts(picks,{source:'produce',productIds:[]}), [products[0]]);
});
