import type { CatalogProduct, Language } from '@zooget/core';

import type { ChangeQuantity, QuantityDelta } from './catalogModel';

export type NativeCatalogProps = {
  surfaceID: string;
  revision: string;
  language: Language;
  products: readonly CatalogProduct[];
  quantities: Readonly<Record<string, number>>;
  favouriteIDs?: readonly string[];
  locked: boolean;
  allowSampleArt: boolean;
};

export type NativeCatalogEvents = {
  ready: (surfaceID: string, revision: string) => void;
  change: (surfaceID: string, revision: string, productID: string, delta: QuantityDelta) => void;
  details?: (surfaceID: string, revision: string, productID: string) => void;
  favourite?: (surfaceID: string, revision: string, productID: string) => void;
  refresh?: (surfaceID: string, revision: string) => void;
  failed: (surfaceID: string) => void;
};

// Capture the identity of this render. A delayed tap must never acquire a newer basket revision.
export function bindNativeCatalog(
  props: NativeCatalogProps, events: NativeCatalogEvents | undefined, isCurrent: () => boolean = () => true,
) {
  const { surfaceID, revision, products, language, quantities, locked } = props;
  if (!surfaceID || !revision || typeof surfaceID !== 'string' || typeof revision !== 'string' ||
      (language !== 'en' && language !== 'ta') || typeof locked !== 'boolean' ||
      typeof props.allowSampleArt !== 'boolean' || !Array.isArray(products) ||
      !quantities || typeof quantities !== 'object' || Array.isArray(quantities) ||
      typeof events?.ready !== 'function' || typeof events.change !== 'function' || typeof events.failed !== 'function') {
    throw new Error('Catalog host unavailable');
  }
  const ids = new Set(products.map(product => product.id));
  if (ids.size !== products.length || products.some(product => typeof product.id !== 'string' || !product.id)) {
    throw new Error('Invalid catalog identity');
  }
  if (props.favouriteIDs !== undefined && (!Array.isArray(props.favouriteIDs) ||
      props.favouriteIDs.some(id => typeof id !== 'string' || !id))) {
    throw new Error('Invalid catalogue favourites');
  }
  const canAct = (productID: string) => !locked && ids.has(productID) && isCurrent();
  const change: ChangeQuantity = (productID, delta) => {
    if (canAct(productID) && (delta === 1 || delta === -1)) {
      events.change(surfaceID, revision, productID, delta);
    }
  };
  const details = typeof events.details === 'function' ? (productID: string) => {
    if (canAct(productID)) events.details?.(surfaceID, revision, productID);
  } : undefined;
  const favourite = props.favouriteIDs !== undefined && typeof events.favourite === 'function' ? (productID: string) => {
    if (canAct(productID)) events.favourite?.(surfaceID, revision, productID);
  } : undefined;
  const refresh = typeof events.refresh === 'function' ? () => {
    if (!locked && isCurrent()) events.refresh?.(surfaceID, revision);
  } : undefined;
  return { ready: () => events.ready(surfaceID, revision), change, details, favourite, refresh };
}
