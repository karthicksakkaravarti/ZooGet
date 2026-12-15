import type { CatalogProduct, Language } from '@zooget/core';
import { useState } from 'react';
import { Image, Pressable, StyleSheet, Text, View } from 'react-native';

import { copy } from '../copy';
import { tokens } from '../tokens';
import { type ChangeQuantity, presentProduct, productArtwork } from './catalogModel';
import { discount } from '@zooget/core/design-page';
import { QuantityControl } from './QuantityControl';

const artwork = {
  pantry: require('../../assets/catalog/pantry.jpg'),
  produce: require('../../assets/catalog/produce.jpg'),
  household: require('../../assets/catalog/household.jpg'),
  tomato: require('../../assets/catalog/tomato.jpg'),
  carrot: require('../../assets/catalog/carrot.jpg'),
  'ponni-rice': require('../../assets/catalog/ponni-rice.jpg'),
  'dishwashing-bar': require('../../assets/catalog/dishwashing-bar.jpg'),
};

export type ProductCardProps = {
  product: CatalogProduct;
  language: Language;
  quantity: number;
  locked: boolean;
  onQuantityChange: ChangeQuantity;
  isFavourite?: boolean;
  onFavourite?: (productID: string) => void;
  onDetails?: (productID: string) => void;
  expanded: boolean;
  onTogglePack: (id: string) => void;
  allowSampleArt?: boolean;
  appearance?: { tile: string; tileInk: string; ink: string; radius: number; compact: boolean; reduced: boolean };
};

export function ProductPhoto({ product, allowSampleArt, fullSize }: Pick<ProductCardProps, 'product' | 'allowSampleArt'> & { fullSize?: boolean }) {
  const [failedUri, setFailedUri] = useState<string>();
  const source = productArtwork(product, allowSampleArt, failedUri);
  return source.kind === 'photo' ? (
    <Image
      source={{ uri: source.uri }}
      resizeMode="contain"
      style={styles.photo}
      accessible={false}
      onError={() => setFailedUri(source.uri)}
    />
  ) : (
    <Image
      source={artwork[source.asset]}
      resizeMode="contain"
      style={source.kind === 'category' && !fullSize ? styles.categoryArt : styles.photo}
      accessible={false}
    />
  );
}

const standard = {
  tile: tokens.colors.surface, tileInk: tokens.colors.ink, ink: tokens.colors.ink,
  compact: false, radius: 14, reduced: true,
};

// The native host owns stock, favourites and quantities. The strip leaves room for the
// larger stepper by lifting the unit onto the image when its column is narrow.
export function ProductCard({
  product, language, quantity, locked, onQuantityChange, expanded, onTogglePack, allowSampleArt,
  isFavourite, onFavourite, onDetails, appearance = standard,
}: ProductCardProps) {
  const item = presentProduct(product, language);
  const { compact, reduced, ink, tile, tileInk, radius } = appearance;
  const t = copy[language];
  const summary = [
    item.name, item.packSize, item.price, item.printedMrp,
    ...item.printedDates.map(({ label, value }) => [label, value].join(' ')),
    t.category[product.category],
  ].filter(Boolean).join(', ');
  const savings = discount(product);
  const color = { color: ink };
  const lifted = compact && quantity > 0 && item.packSize.length <= 12;
  const stacked = compact && !lifted && (quantity > 0 || item.packSize.length > 10);
  const unit = <Text accessibilityLanguage={language} accessible={false}
    style={[styles.pack, { color: tileInk }, compact && styles.smallPack,
      (lifted || stacked) && styles.badgePack]}>{item.packSize}</Text>;
  const details = () => onDetails?.(product.id);

  return (
    <View testID={'product-' + product.id}>
      <Pressable
        testID={'details-' + product.id}
        accessibilityRole={onDetails ? 'button' : 'text'}
        accessibilityLanguage={language}
        accessibilityLabel={summary}
        accessibilityHint={onDetails ? t.viewProduct : undefined}
        accessibilityState={onDetails ? { disabled: locked } : undefined}
        disabled={!onDetails || locked}
        onPress={details}
        style={({ pressed }) => [styles.image, { borderTopLeftRadius: radius, borderTopRightRadius: radius },
          pressed && styles.pressed]}>
        <ProductPhoto key={product.imageUrl} product={product} allowSampleArt={allowSampleArt} fullSize />
        {lifted && <View style={[styles.lifted, { backgroundColor: tile }]}>{unit}</View>}
      </Pressable>
      {onFavourite && isFavourite !== undefined && (
        <Pressable testID={'favourite-' + product.id} accessibilityRole="button" accessibilityLanguage={language}
          accessibilityLabel={t.favourite(item.name)}
          accessibilityHint={isFavourite ? t.unsaveFavourite : t.saveFavourite}
          accessibilityState={{ selected: isFavourite, disabled: locked }}
          disabled={locked} onPress={() => onFavourite(product.id)}
          style={({ pressed }) => [styles.favourite, pressed && styles.pressed]}>
          <Text allowFontScaling={false} style={[styles.heart, isFavourite && styles.saved]}>{'♥︎'}</Text>
        </Pressable>
      )}
      <View style={[styles.strip, stacked && styles.stacked]}>
        <View pointerEvents="none" style={[styles.stripSurface, {
          backgroundColor: tile, borderBottomLeftRadius: radius, borderBottomRightRadius: radius,
        }]} />
        {!lifted && unit}
        <QuantityControl productId={product.id} productName={item.name} language={language}
          quantity={quantity} locked={locked} onQuantityChange={onQuantityChange} compact={compact} reduced={reduced} />
      </View>
      {/* The photo already announces the complete product, including the price, dates and pack. */}
      <Pressable accessible={false} accessibilityElementsHidden importantForAccessibility="no-hide-descendants"
        onPress={details} disabled={!onDetails || locked} style={({ pressed }) => [styles.summary, pressed && styles.pressed]}>
        <Text style={[styles.price, compact && styles.smallPrice, color]}>{item.price}</Text>
        <Text style={[styles.name, compact && styles.smallName, color]}>{item.name}</Text>
        {savings > 0 && <Text style={styles.saving}>{savings}{language === 'en' ? '% off' : '% தள்ளுபடி'}</Text>}
        {item.printedDates.map(({ label, value }) => (
          <Text key={label} style={[styles.date, color]}>
            <Text style={styles.dateLabel}>{label} </Text>{value}
          </Text>
        ))}
        {item.printedMrp && <Text style={[styles.date, color]}>{item.printedMrp}</Text>}
      </Pressable>
      {item.label && <>
        <Pressable testID={'pack-details-' + product.id} accessibilityRole="button"
          accessibilityLanguage={language} accessibilityLabel={item.detailsFor}
          accessibilityState={onDetails ? { disabled: locked } : { expanded }}
          disabled={Boolean(onDetails && locked)}
          onPress={() => (onDetails ?? onTogglePack)(product.id)}
          style={({ pressed }) => [styles.detailsButton, pressed && styles.pressed]}>
          <Text style={styles.detailsText}>{item.details} ›</Text>
        </Pressable>
        {!onDetails && expanded && <Text style={[styles.date, color]} accessibilityLanguage={language}>{item.label}</Text>}
      </>}
    </View>
  );
}

const styles = StyleSheet.create({
  image: { width: '100%', aspectRatio: 1, maxHeight: 226, overflow: 'hidden', backgroundColor: '#FFF7EC' },
  photo: { height: '100%', width: '100%' },
  categoryArt: { width: tokens.catalog.categoryArtSize, height: tokens.catalog.categoryArtSize, borderRadius: 14 },
  pressed: { opacity: 0.74 },
  favourite: { position: 'absolute', top: 0, right: 0, width: 44, height: 44, alignItems: 'flex-end', paddingRight: 9, paddingTop: 5 },
  heart: { fontSize: 20, color: '#FFFFFF', textShadowColor: '#14294288',
    textShadowRadius: 3, textShadowOffset: { width: 0, height: 1 } },
  saved: { color: '#D8234C', textShadowColor: '#FFFFFF' },
  strip: { marginTop: -5, minHeight: 44, flexDirection: 'row', justifyContent: 'flex-end', alignItems: 'center',
    marginRight: -2 },
  stripSurface: { position: 'absolute', left: 0, right: 2, top: 4, bottom: 5, borderWidth: 1, borderColor: '#102D5412' },
  pack: { flex: 1, fontSize: 13, fontWeight: '700', paddingHorizontal: 7, paddingVertical: 9 },
  smallPack: { fontSize: 12, paddingHorizontal: 5 },
  badgePack: { flex: 0, flexShrink: 1, paddingVertical: 3 },
  stacked: { flexDirection: 'column', alignItems: 'stretch', paddingTop: 6 },
  lifted: { position: 'absolute', bottom: 6, left: 6, maxWidth: '92%', flexDirection: 'row', borderRadius: 7 },
  summary: { gap: 2, minHeight: 44 },
  price: { ...tokens.typography.price, fontWeight: '900', letterSpacing: -0.4 },
  smallPrice: { fontSize: 16 },
  name: { fontSize: 15, fontWeight: '600' },
  smallName: { fontSize: 13 },
  saving: { color: '#196B2B', backgroundColor: '#E6F6E4', alignSelf: 'flex-start',
    paddingHorizontal: 5, paddingVertical: 2, borderRadius: 4, fontSize: 11, fontWeight: '700' },
  date: { fontSize: 12, fontWeight: '500', marginTop: 2 },
  dateLabel: { fontWeight: '700' },
  detailsButton: { minHeight: 44, justifyContent: 'center', alignSelf: 'flex-start' },
  detailsText: { color: '#684C11', backgroundColor: '#FFF1CA', borderRadius: 5, overflow: 'hidden',
    fontWeight: '600', fontSize: 12, paddingHorizontal: 6, paddingVertical: 3 },
});
