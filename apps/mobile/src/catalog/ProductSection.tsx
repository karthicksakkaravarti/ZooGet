import type { CatalogProduct, Language } from '@zooget/core';
import { useState } from 'react';
import { StyleSheet, Text, useWindowDimensions, View } from 'react-native';

import { catalogLayout, tokens } from '../tokens';
import type { ChangeQuantity } from './catalogModel';
import { ProductCard } from './ProductCard';

export type ProductSectionProps = {
  language: Language;
  products: readonly CatalogProduct[];
  quantities: Readonly<Record<string, number>>;
  locked: boolean;
  onQuantityChange: ChangeQuantity;
  favouriteIDs?: readonly string[];
  onFavourite?: (productID: string) => void;
  onDetails?: (productID: string) => void;
  emptyMessage: string;
  allowSampleArt?: boolean;
};

// Designed for an existing scrolling host. No navigation root, network client, session or nested scroll view.
export function ProductSection({
  products, language, quantities, locked, onQuantityChange, emptyMessage, allowSampleArt,
  favouriteIDs, onFavourite, onDetails,
}: ProductSectionProps) {
  const [width, setWidth] = useState(0);
  const [expandedId, setExpandedId] = useState<string | null>(null);
  const { fontScale } = useWindowDimensions();
  const { cardWidth, columns, gap } = catalogLayout(width, fontScale, language);
  const favourites = favouriteIDs && onFavourite ? new Set(favouriteIDs) : undefined;
  // A long printed label must not push the adjacent product's controls below the fold.
  const expandedIndex = expandedId === null ? -1 : products.findIndex(product => product.id === expandedId);
  const expandedRow = Math.floor(expandedIndex / columns);

  return (
    <View
      testID="catalog-products"
      style={[styles.grid, { gap }]}
      onLayout={({ nativeEvent }) => setWidth(nativeEvent.layout.width)}
    >
      {!products.length && (
        <Text accessibilityLanguage={language} accessibilityLiveRegion="polite" style={styles.empty}>{emptyMessage}</Text>
      )}
      {products.map((product, index) => (
        <View key={product.id} style={[{ width: cardWidth }, Math.floor(index / columns) === expandedRow && styles.naturalHeight]}>
          <ProductCard
            product={product}
            language={language}
            quantity={quantities[product.id] ?? 0}
            locked={locked}
            onQuantityChange={onQuantityChange}
            isFavourite={favourites?.has(product.id)}
            onFavourite={onFavourite}
            onDetails={onDetails}
            expanded={expandedId === product.id}
            onTogglePack={id => setExpandedId(current => current === id ? null : id)}
            allowSampleArt={allowSampleArt}
          />
        </View>
      ))}
    </View>
  );
}

const styles = StyleSheet.create({
  grid: { flexDirection: 'row', flexWrap: 'wrap', width: '100%' },
  naturalHeight: { alignSelf: 'flex-start' },
  empty: { ...tokens.typography.body, color: tokens.colors.muted },
});
