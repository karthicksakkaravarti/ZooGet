import type { CatalogProduct, Language } from '@zooget/core';
import { useState } from 'react';
import { Image, Pressable, StyleSheet, Text, View } from 'react-native';

import { copy } from '../copy';
import { tokens } from '../tokens';
import { type ChangeQuantity, presentProduct, productArtwork } from './catalogModel';
import { QuantityControl, type QuantityControlProps } from './QuantityControl';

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
  appearance?: QuantityControlProps['appearance'] & { tile: string; ink: string };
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

function ProductArtwork({ product, language, allowSampleArt, appearance }: Pick<ProductCardProps, 'product' | 'language' | 'allowSampleArt' | 'appearance'>) {
  return (
    <View style={[styles.media, appearance && { borderRadius: Math.max(0, appearance.radius - 5), padding: 0, overflow: 'hidden' }]}>
      <View style={[styles.imageFrame, appearance && styles.homeImage]}>
        <ProductPhoto product={product} allowSampleArt={allowSampleArt} fullSize={!!appearance} />
      </View>
      {!appearance && <Text style={styles.category} accessibilityLanguage={language}>{copy[language].category[product.category]}</Text>}
    </View>
  );
}

// The host owns inventory, basket changes and checkout locks. The card only presents supplied catalog facts.
export function ProductCard({
  product, language, quantity, locked, onQuantityChange, expanded, onTogglePack, allowSampleArt,
  isFavourite, onFavourite, onDetails, appearance,
}: ProductCardProps) {
  const item = presentProduct(product, language);
  const ink = appearance && { color: appearance.ink };
  const compact = appearance?.compact;
  const t = copy[language];
  const summary = [
    item.name, item.packSize, item.price, item.printedMrp,
    ...item.printedDates.map(({ label, value }) => [label, value].join(' ')),
    t.category[product.category],
  ].filter(Boolean).join(', ');
  const contents = (
    <>
      <ProductArtwork key={product.imageUrl} product={product} language={language} allowSampleArt={allowSampleArt} appearance={appearance} />
      <View style={styles.title}>
        <View style={styles.nameRow}>
          <Text style={[styles.name, ink, compact && styles.smallName]}>{item.name}</Text>
          {onDetails && !compact && <Text style={[styles.chevron, ink]} allowFontScaling={false} accessible={false}>›</Text>}
        </View>
        <Text style={[styles.packSize, ink, compact && styles.smallName]}>{item.packSize}</Text>
      </View>
      {item.printedDates.map(({ label, value }) => (
        <Text key={label} style={[styles.date, ink]}>
          <Text style={styles.dateLabel}>{label} </Text>{value}
        </Text>
      ))}
      <View style={styles.prices}>
        <Text style={[styles.price, ink, compact && styles.smallPrice]}>{item.price}</Text>
        {item.printedMrp && <Text style={[styles.printedMrp, ink]}>{item.printedMrp}</Text>}
      </View>
    </>
  );
  return (
    <View testID={'product-' + product.id} style={[styles.card, appearance && {
      backgroundColor: appearance.tile, borderRadius: appearance.radius, borderColor: '#0B224519',
      padding: compact ? 6 : 10,
    }]}>
      {onDetails ? (
        <Pressable
          testID={'details-' + product.id}
          accessibilityRole="button"
          accessibilityLanguage={language}
          accessibilityLabel={summary}
          accessibilityHint={t.viewProduct}
          accessibilityState={{ disabled: locked }}
          disabled={locked}
          onPress={() => onDetails(product.id)}
          style={({ pressed }) => [styles.summary, pressed && styles.pressingProduct]}
        >
          {contents}
        </Pressable>
      ) : (
        <View accessible accessibilityLabel={summary} accessibilityLanguage={language} style={styles.summary}>
          {contents}
        </View>
      )}
      {onFavourite && isFavourite !== undefined && (
        <Pressable
          testID={'favourite-' + product.id}
          accessibilityRole="button"
          accessibilityLanguage={language}
          accessibilityLabel={t.favourite(item.name)}
          accessibilityHint={isFavourite ? t.unsaveFavourite : t.saveFavourite}
          accessibilityState={{ selected: isFavourite, disabled: locked }}
          disabled={locked}
          onPress={() => onFavourite(product.id)}
          style={({ pressed }) => [styles.favourite, pressed && styles.pressingProduct]}
        >
          <View style={[styles.heartBadge, isFavourite && (appearance ? { backgroundColor: appearance.accent } : styles.saved)]}>
            <Text allowFontScaling={false} style={[styles.heart, isFavourite && appearance && { color: appearance.accentInk }]}>
              {isFavourite ? '\u2665\uFE0E' : '\u2661'}
            </Text>
          </View>
        </Pressable>
      )}
      {item.label && (
        <View>
          <Pressable
            testID={'pack-details-' + product.id}
            accessibilityRole="button"
            accessibilityLanguage={language}
            accessibilityLabel={item.detailsFor}
            accessibilityState={onDetails ? { disabled: locked } : { expanded }}
            disabled={Boolean(onDetails && locked)}
            onPress={() => (onDetails ?? onTogglePack)(product.id)}
            style={({ pressed }) => [styles.detailsButton, pressed && (appearance ? styles.pressingProduct : styles.pressed)]}
          >
            <Text style={[styles.detailsText, ink]}>{item.details}</Text>
            <Text style={[styles.indicator, ink]} allowFontScaling={false}>{onDetails ? '›' : expanded ? '−' : '+'}</Text>
          </Pressable>
          {!onDetails && expanded && (
            <Text style={[styles.packLabel, ink]} accessibilityLanguage={language}>{item.label}</Text>
          )}
        </View>
      )}
      <QuantityControl
        productId={product.id}
        productName={item.name}
        language={language}
        quantity={quantity}
        locked={locked}
        onQuantityChange={onQuantityChange}
        appearance={appearance}
      />
    </View>
  );
}

const { colors, radius, space, typography, catalog, touchTarget } = tokens;
const styles = StyleSheet.create({
  card: {
    flexGrow: 1, gap: space.sm, padding: space.md, borderRadius: radius.card,
    borderColor: colors.border, borderWidth: 1, backgroundColor: colors.surface,
  },
  summary: { flexGrow: 1, gap: space.sm },
  pressingProduct: { opacity: 0.72 },
  favourite: {
    position: 'absolute', top: space.sm, right: space.sm, zIndex: 1,
    width: touchTarget, height: touchTarget, alignItems: 'center', justifyContent: 'center',
  },
  heartBadge: {
    alignItems: 'center', justifyContent: 'center', width: 34, height: 34, borderRadius: 17,
    backgroundColor: colors.surface, shadowColor: colors.ink, shadowOffset: { width: 0, height: 2 },
    shadowOpacity: 0.12, shadowRadius: 4, elevation: 2,
  },
  saved: { backgroundColor: colors.accent },
  heart: { ...typography.symbol, color: colors.ink, textAlign: 'center' },
  media: { alignItems: 'center', gap: space.xs, borderRadius: radius.media, backgroundColor: colors.background, padding: space.sm },
  imageFrame: { height: catalog.mediaHeight, width: '100%', alignItems: 'center', justifyContent: 'center' },
  homeImage: { height: undefined, aspectRatio: 1.16, maxHeight: 220 },
  smallName: { fontSize: 13 },
  smallPrice: { fontSize: 16 },
  photo: { height: '100%', width: '100%' },
  categoryArt: { width: catalog.categoryArtSize, height: catalog.categoryArtSize, borderRadius: radius.media },
  category: { ...typography.label, color: colors.muted, textAlign: 'center' },
  title: { flexGrow: 1, gap: space.xxs },
  nameRow: { flexDirection: 'row', gap: space.xs, alignItems: 'baseline' },
  name: { ...typography.name, color: colors.ink, flex: 1 },
  chevron: { ...typography.name, color: colors.muted },
  packSize: { ...typography.body, color: colors.muted },
  date: { ...typography.caption, color: colors.ink },
  dateLabel: { ...typography.label },
  prices: { gap: space.xxs },
  price: { ...typography.price, color: colors.ink },
  printedMrp: { ...typography.caption, color: colors.muted },
  detailsButton: {
    flexDirection: 'row', alignItems: 'center', gap: space.xs,
    minHeight: touchTarget, borderRadius: radius.button, paddingVertical: space.xs,
  },
  detailsText: { ...typography.label, color: colors.ink, flex: 1 },
  indicator: { ...typography.name, color: colors.ink },
  pressed: { backgroundColor: colors.pale },
  packLabel: { ...typography.body, color: colors.ink, marginBottom: space.sm },
});
