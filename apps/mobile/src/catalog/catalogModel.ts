import { catalogPackCopy, formatPrice, isProductImageUrl, lotDateCopy, type CatalogProduct, type Language } from '@zooget/core';

export type QuantityDelta = -1 | 1;
export type ChangeQuantity = (productId: string, delta: QuantityDelta) => void;
export const maxQuantity = 99;

export function quantityActions(quantity: number, locked: boolean) {
  const editable = !locked && Number.isInteger(quantity) && quantity >= 0 && quantity <= maxQuantity;
  return { canAdd: editable && quantity < maxQuantity, canRemove: editable && quantity > 0 };
}

// Apply the delta to the latest state. Two quick presses may share a rendered count.
export function changeBasketQuantity(
  basket: Record<string, number>, id: string, delta: QuantityDelta, locked: boolean,
): Record<string, number> {
  const quantity = basket[id] ?? 0;
  const { canAdd, canRemove } = quantityActions(quantity, locked);
  const permitted = (delta === 1 && canAdd) || (delta === -1 && canRemove);
  if (!permitted) return basket;
  const next = { ...basket };
  if (quantity + delta === 0) delete next[id];
  else next[id] = quantity + delta;
  return next;
}

export function presentProduct(product: CatalogProduct, language: Language) {
  const dates = lotDateCopy[language];
  const printedDates: { label: string; value: string }[] = [];
  if (product.expiryKind && product.printedExpiry) {
    printedDates.push({ label: dates[product.expiryKind], value: product.printedExpiry });
  }
  if (product.printedBestBefore) {
    printedDates.push({ label: dates.bestBefore, value: product.printedBestBefore });
  }
  const packCopy = catalogPackCopy[language];
  const name = language === 'ta' ? product.nameTa : product.nameEn;
  return {
    name,
    packSize: product.packSize,
    price: formatPrice(product.pricePaise, language),
    printedMrp: product.printedMrpPaise === undefined
      ? undefined : [packCopy.printedMrp, formatPrice(product.printedMrpPaise, language)].join(' '),
    printedDates,
    label: language === 'ta' ? product.labelTa : product.labelEn,
    details: packCopy.details,
    detailsFor: packCopy.detailsFor(name),
  };
}

type Artwork =
  | { kind: 'photo'; uri: string }
  | { kind: 'sample'; asset: 'tomato' | 'carrot' | 'ponni-rice' | 'dishwashing-bar' }
  | { kind: 'category'; asset: CatalogProduct['category'] };

export function productArtwork(product: CatalogProduct, allowSampleArt = false, failedUri?: string): Artwork {
  if (product.imageUrl && product.imageUrl !== failedUri && isProductImageUrl(product.imageUrl)) {
    return { kind: 'photo', uri: product.imageUrl };
  }
  // Bundled product photos are illustrations for known preview/staging rows only.
  if (allowSampleArt) {
    switch (product.slug) {
      case 'tomato':
      case 'tomatoes': return { kind: 'sample', asset: 'tomato' };
      case 'staging-carrot-500g': return { kind: 'sample', asset: 'carrot' };
      case 'staging-ponni-rice-1kg':
      case 'ponni-rice': return { kind: 'sample', asset: 'ponni-rice' };
      case 'staging-dishwashing-bar-200g':
      case 'dishwashing-bar': return { kind: 'sample', asset: 'dishwashing-bar' };
    }
  }
  return { kind: 'category', asset: product.category };
}
