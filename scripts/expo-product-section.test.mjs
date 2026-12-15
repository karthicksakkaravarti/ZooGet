import assert from 'node:assert/strict';
import test from 'node:test';

import { copy } from '../apps/mobile/src/copy.ts';
import { catalogLayout, tokens } from '../apps/mobile/src/tokens.ts';
import { bindNativeCatalog } from '../apps/mobile/src/catalog/nativeCatalog.ts';
import {
  changeBasketQuantity, maxQuantity, presentProduct, productArtwork, quantityActions,
} from '../apps/mobile/src/catalog/catalogModel.ts';
import { brandColors, filterCatalogProducts, sampleCatalog } from '../packages/core/src/index.ts';

const rice = {
  ...sampleCatalog[0], pricePaise: 7950, printedMrpPaise: 8500,
  labelEn: 'Store in a cool, dry place.', labelTa: 'குளிர்ந்த உலர்ந்த இடத்தில் வைக்கவும்.',
  expiryKind: 'use_by', printedExpiry: '2027-01-08', printedBestBefore: '2026-12',
};

test('embedded catalog commits and quantity changes keep the surface and revision that rendered them', () => {
  const calls = [];
  const host = {
    ready: (...args) => calls.push(['ready', ...args]),
    change: (...args) => calls.push(['change', ...args]),
    failed: () => assert.fail('unexpected native fallback'),
  };
  const initial = {
    surfaceID: 'catalog-1', revision: 'rev-1', language: 'ta', products: [rice],
    quantities: Object.freeze({ [rice.id]: 1 }), locked: false, allowSampleArt: false,
  };
  const previous = bindNativeCatalog(initial, host);
  assert.deepEqual(calls, []);
  previous.ready();
  const next = bindNativeCatalog({ ...initial, revision: 'rev-2', language: 'en' }, host);
  next.ready();
  previous.change(rice.id, -1);
  next.change(rice.id, 1);
  assert.deepEqual(calls, [
    ['ready', 'catalog-1', 'rev-1'], ['ready', 'catalog-1', 'rev-2'],
    ['change', 'catalog-1', 'rev-1', rice.id, -1], ['change', 'catalog-1', 'rev-2', rice.id, 1],
  ]);
  assert.equal(initial.quantities[rice.id], 1);
});

test('embedded catalog blocks locked, hidden or malformed changes and rejects ambiguous host snapshots', () => {
  const received = [];
  const host = { ready() {}, failed() {}, change: (...args) => received.push(args) };
  const props = {
    surfaceID: 'catalog-2', revision: 'r', language: 'en', products: [rice],
    quantities: {}, locked: false, allowSampleArt: false,
  };
  const locked = bindNativeCatalog({ ...props, locked: true }, host);
  locked.change(rice.id, 1);
  locked.change(rice.id, -1);
  const live = bindNativeCatalog(props, host);
  live.change('unknown-product', 1);
  for (const invalid of [0, 2, -2, '1', null]) live.change(rice.id, invalid);
  assert.deepEqual(received, []);
  assert.throws(() => bindNativeCatalog(props, undefined));
  assert.throws(() => bindNativeCatalog(props, { ...host, change: undefined }));
  for (const invalid of [{ products: [rice, rice] }, { revision: '' }, { surfaceID: '' }, { locked: 'false' },
    { language: 'fr' }, { quantities: null }, { allowSampleArt: 'true' }]) {
    assert.throws(() => bindNativeCatalog({ ...props, ...invalid }, host));
  }
  assert.deepEqual(received, []);
});

test('embedded details and favourites go to the native owner only for a current, visible, unlocked item', () => {
  const calls = [];
  const host = {
    ready() {}, failed() {},
    change: (...args) => calls.push(['change', ...args]),
    favourite: (...args) => calls.push(['favourite', ...args]),
    details: (...args) => calls.push(['details', ...args]),
  };
  const props = {
    surfaceID: 'catalog-3', revision: 'recent', language: 'ta', products: [rice],
    quantities: Object.freeze({}), favouriteIDs: Object.freeze([rice.id]), locked: false, allowSampleArt: false,
  };
  let current = true;
  const live = bindNativeCatalog(props, host, () => current);
  live.details(rice.id);
  live.favourite(rice.id);
  assert.deepEqual(calls, [
    ['details', 'catalog-3', 'recent', rice.id],
    ['favourite', 'catalog-3', 'recent', rice.id],
  ]);
  assert.deepEqual(props.favouriteIDs, [rice.id]);
  assert.deepEqual(props.quantities, {});
  live.details('filtered-out');
  live.favourite('filtered-out');
  current = false;
  for (const surface of [live, bindNativeCatalog({ ...props, locked: true }, host)]) {
    surface.details(rice.id);
    surface.favourite(rice.id);
    surface.change(rice.id, 1);
  }
  assert.equal(calls.length, 2);
});

test('native controls require host support and a favourite snapshot, with bilingual accessible actions', () => {
  const host = { ready() {}, failed() {}, change() {} };
  const props = {
    surfaceID: 'catalog-4', revision: 'old', language: 'en', products: [rice],
    quantities: {}, locked: false, allowSampleArt: false,
  };
  const original = bindNativeCatalog(props, host);
  assert.equal(original.details, undefined);
  assert.equal(original.favourite, undefined);
  assert.equal(bindNativeCatalog(props, { ...host, favourite() {} }).favourite, undefined);
  assert.equal(bindNativeCatalog({ ...props, favouriteIDs: [] }, host).favourite, undefined);
  const updated = bindNativeCatalog({ ...props, favouriteIDs: [] }, { ...host, favourite() {} });
  assert.equal(typeof updated.favourite, 'function');
  for (const favouriteIDs of [null, 'yes', [null], [4], ['']]) {
    assert.throws(() => bindNativeCatalog({ ...props, favouriteIDs }, host));
  }
  for (const language of ['en', 'ta']) {
    const name = presentProduct(rice, language).name;
    assert.ok(copy[language].favourite(name).includes(name));
    assert.notEqual(copy[language].saveFavourite, copy[language].unsaveFavourite);
    assert.ok(copy[language].viewProduct);
  }
});

test('catalog display keeps the selected language, exact pack values, printed MRP and dates', () => {
  const en = presentProduct(rice, 'en');
  assert.equal(en.name, rice.nameEn);
  assert.equal(en.packSize, rice.packSize);
  assert.equal(en.label, rice.labelEn);
  assert.equal(en.price, '₹79.5');
  assert.equal(en.printedMrp, 'Printed MRP ₹85');
  assert.deepEqual(en.printedDates, [
    { label: 'Use by', value: '2027-01-08' }, { label: 'Best before', value: '2026-12' },
  ]);
  const ta = presentProduct(rice, 'ta');
  assert.equal(ta.name, rice.nameTa);
  assert.equal(ta.label, rice.labelTa);
  assert.equal(ta.price, '₹79.5');
  assert.equal(ta.printedMrp, 'பொதியில் அச்சிடப்பட்ட MRP ₹85');
  assert.ok(ta.detailsFor.includes(rice.nameTa));
  assert.deepEqual(ta.printedDates, [
    { label: 'பயன்படுத்த வேண்டிய கடைசி நாள்', value: '2027-01-08' },
    { label: 'சிறந்த பயன்பாட்டு நாள்', value: '2026-12' },
  ]);
  assert.equal(presentProduct({ ...rice, expiryKind: 'expiry' }, 'ta').printedDates[0].label, 'காலாவதி தேதி');
});

test('absent pack fields stay absent across both languages', () => {
  for (const language of ['en', 'ta']) {
    const item = presentProduct(sampleCatalog[0], language);
    assert.equal(item.printedMrp, undefined);
    assert.equal(item.label, undefined);
    assert.deepEqual(item.printedDates, []);
    assert.ok(copy[language].addOne(item.name).includes(item.name));
    assert.ok(copy[language].removeOne(item.name).includes(item.name));
    assert.ok(copy[language].basketQuantity(item.name, 12).includes('12'));
  }
});

test('filtering by Tamil name or pack size retains basket identity and decrementing to zero removes just that entry', () => {
  const before = Object.freeze({ other: 2 });
  const byName = filterCatalogProducts([rice], { category: 'all', search: rice.nameTa })[0];
  const byPack = filterCatalogProducts([rice], { category: 'pantry', search: rice.packSize, includePackSize: true })[0];
  const added = changeBasketQuantity(before, byName.id, 1, false);
  assert.deepEqual(added, { other: 2, [rice.id]: 1 });
  assert.deepEqual(changeBasketQuantity(added, byPack.id, -1, false), before);
  assert.deepEqual(added, { other: 2, [rice.id]: 1 });
  assert.strictEqual(changeBasketQuantity(before, rice.id, -1, false), before);
});

test('locks prevent quantity changes, including removal, and repeated increments stop at 99', () => {
  assert.deepEqual(quantityActions(0, false), { canAdd: true, canRemove: false });
  for (const value of [0, 1, 98, 99]) {
    const basket = Object.freeze({ [rice.id]: value });
    assert.deepEqual(quantityActions(value, true), { canAdd: false, canRemove: false });
    for (const delta of [-1, 1]) assert.strictEqual(changeBasketQuantity(basket, rice.id, delta, true), basket);
  }
  const full = changeBasketQuantity({ [rice.id]: 98 }, rice.id, 1, false);
  assert.equal(full[rice.id], 99);
  assert.equal(maxQuantity, 99);
  assert.strictEqual(changeBasketQuantity(full, rice.id, 1, false), full);
  assert.deepEqual(quantityActions(99, false), { canAdd: false, canRemove: true });
  assert.equal(changeBasketQuantity(full, rice.id, -1, false)[rice.id], 98);
});

test('only approved catalog URLs render and failing media cannot substitute a sample photo on production', () => {
  const uri = 'https://media.example.com/catalog/ponni%20rice.webp';
  const withPhoto = { ...rice, imageUrl: uri };
  assert.deepEqual(productArtwork(withPhoto), { kind: 'photo', uri });
  assert.deepEqual(productArtwork(withPhoto, true), { kind: 'photo', uri });
  const category = { kind: 'category', asset: 'pantry' };
  assert.deepEqual(productArtwork(withPhoto, false, uri), category);
  assert.deepEqual(productArtwork(rice), category);
  assert.deepEqual(productArtwork(withPhoto, true, uri), { kind: 'sample', asset: 'ponni-rice' });
  assert.deepEqual(productArtwork({ ...rice, slug: 'unknown-rice-brand' }, true), category);
  for (const imageUrl of ['file:///catalog/rice.jpg', uri + '?key=private', 'https://catalog.internal/rice.jpg']) {
    assert.deepEqual(productArtwork({ ...rice, imageUrl }), category);
  }
});

test('the measured host controls column count, leaving room for both touch targets and scaled counts', () => {
  assert.equal(tokens.touchTarget, 48);
  assert.equal(catalogLayout(0, 1, 'en').cardWidth, '100%');
  assert.equal(catalogLayout(284, 1, 'en').columns, 1);
  assert.equal(catalogLayout(324, 1, 'en').columns, 2);
  assert.equal(catalogLayout(324, 1, 'ta').columns, 1);
  assert.equal(catalogLayout(354, 1, 'ta').columns, 2);
  assert.equal(catalogLayout(644, 1, 'ta').columns, 3);
  for (const language of ['en', 'ta']) {
    for (const width of [260, 325.5, 354, 381, 488, 644, 900]) {
      for (const scale of [0.9, 1, 1.1, 1.3, 1.35, 2, 3]) {
        const { columns, gap, cardWidth } = catalogLayout(width, scale, language);
        if (scale >= 1.35) assert.equal(columns, 1);
        if (columns === 1) {
          assert.equal(cardWidth, '100%');
        } else {
          assert.ok(columns * cardWidth + (columns - 1) * gap <= width);
          const inner = cardWidth - 2 * (tokens.space.md + 1);
          assert.ok(inner >= 2 * tokens.touchTarget + 28 * scale);
        }
      }
    }
  }
});

test('customer cards retain ZooGet colors and readable text contrast including disabled controls', () => {
  const { ink, accent, muted, background, surface, pale } = tokens.colors;
  assert.equal(ink, brandColors.navy);
  assert.equal(accent, brandColors.marigold);
  assert.equal(background, brandColors.cream);
  const luminance = hex => hex.slice(1).match(/../g).reduce((total, channel, index) => {
    const s = parseInt(channel, 16) / 255;
    const linear = s <= 0.04045 ? s / 12.92 : ((s + 0.055) / 1.055) ** 2.4;
    return total + linear * [0.2126, 0.7152, 0.0722][index];
  }, 0);
  for (const [fg, bg] of [[ink, accent], [ink, pale], [ink, surface], [muted, surface], [muted, background]]) {
    assert.ok((luminance(bg) + 0.05) / (luminance(fg) + 0.05) >= 4.5);
  }
});
