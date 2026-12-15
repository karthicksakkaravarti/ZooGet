import { type ReactNode, useState } from 'react';
import { FlatList, Image, Pressable, StyleSheet, Text, View, useWindowDimensions } from 'react-native';
import { formatPrice, type CatalogProduct, type Language } from '@zooget/core';
import { contrastColor, mediaUrl, type Block, type Tab, type Theme } from '@zooget/core/store-design';
import { ProductPhoto } from '../catalog/ProductCard';
import { copy } from '../copy';
import { Groceries, Icon } from '../winter/art';
import type { Shortcut } from '@zooget/core/design-page';

type Section = { block: Block; language: Language; theme: Theme; width: number };
type Navigation = { pick: (id: string) => void; shortcuts: Shortcut[] };
type Actions = { locked: boolean; allowSampleArt: boolean; details?: (id: string) => void };
const pressed = (down: boolean) => down && s.pressed;
export const font = (size: number) => Math.max(12, Math.min(size, 40));
export const inkOn = (block: Block, theme: Theme) =>
  block.foreground || (block.background ? contrastColor(block.background) : theme.ink);
const winterArt = (theme: Theme, block: Block) =>
  theme.decoration === 'snow' && theme.rail.toUpperCase() === '#3985D3' && !block.background;

export function SectionTitle({ block, language, theme }: Pick<Section, 'block' | 'language' | 'theme'>) {
  const title = block[language].trim();
  if (!title) return null;
  return <Text accessibilityRole="header" accessibilityLanguage={language} style={[s.heading, {
    textAlign: block.align, color: inkOn(block, theme), fontSize: font(block.size),
  }]}>{title}</Text>;
}

// Only the app's immutable, validated Storage filenames are accepted. Failures fall back to local icons.
export function TabImage({ tab, width, height, color, iconOnly = false, radius }:
  { tab: Tab; width: number; height: number; color: string; iconOnly?: boolean; radius: number }) {
  const [failed, setFailed] = useState('');
  const uri = mediaUrl(tab.image);
  if (uri && uri !== failed) {
    return <Image accessible={false} source={{ uri }} resizeMode="cover" onError={() => setFailed(uri)}
      style={{ width, height, borderRadius: Math.min(radius, height / 3) }} />;
  }
  return tab.icon === 'all' || iconOnly ? <Icon name={tab.icon} color={color} size={Math.min(width, height)} /> :
    <Groceries name={tab.icon} width={width} height={height} />;
}

export function ImageBanner({ block, theme, width, language, target, pick }: Section & Pick<Navigation, 'pick'> & { target?: Tab }) {
  const [failed, setFailed] = useState('');
  const uri = mediaUrl(block.image);
  const hasImage = uri && uri !== failed;
  const label = block[language].trim();
  const fallback = language === 'en' ? 'Image unavailable' : 'படம் கிடைக்கவில்லை';
  const backgroundColor = block.background || theme.rail;
  const color = block.foreground || contrastColor(backgroundColor);
  const text = label || (!hasImage ? target?.[language] || fallback : '');
  const caption = label || target?.[language] || (hasImage ? (language === 'en' ? 'Store banner' : 'கடை விளம்பரம்') : fallback);
  const body = (
    <View style={[s.banner, { backgroundColor, borderRadius: theme.radius, minHeight: Math.round(block.size * width / 390) }]}>
      {!!hasImage && <Image accessible={false} source={{ uri }} resizeMode="cover"
        style={StyleSheet.absoluteFill} onError={() => setFailed(uri)} />}
      {!!text && <Text style={[s.bannerText, { color, textAlign: block.align }, hasImage
        ? { backgroundColor: backgroundColor + 'E6', borderRadius: Math.min(theme.radius, 12) } : null]}>
        {text}
      </Text>}
    </View>
  );
  const id = 'home-banner-' + block.id;
  if (!target) return <View accessible testID={id} accessibilityRole="image" accessibilityLanguage={language}
    accessibilityLabel={caption} style={s.inset}>{body}</View>;
  return <Pressable testID={id} accessibilityRole="button" accessibilityLanguage={language}
    accessibilityLabel={caption} accessibilityHint={target[language]} onPress={() => pick(target.id)}
    style={state => [s.inset, pressed(state.pressed)]}>{body}</Pressable>;
}

function shortcutSummary({ saving, count }: Shortcut, en: boolean) {
  if (saving > 0) return en ? 'Up to ' + saving + '% off' : saving + '% வரை';
  if (en) return count + (count === 1 ? ' item' : ' items');
  return count + (count === 1 ? ' பொருள்' : ' பொருட்கள்');
}

function pairs<T>(items: T[], render: (item: T, wide: boolean) => ReactNode) {
  const rows: ReactNode[] = [];
  for (let i = 0; i < items.length; i += 2) {
    const pair = items.slice(i, i + 2);
    rows.push(<View style={s.line} key={i}>{pair.map(item => render(item, pair.length === 1))}</View>);
  }
  return rows;
}

export function Campaign({ block, theme, width, language, hero, details, locked, allowSampleArt, pick, shortcuts }:
  Section & Navigation & Actions & { hero: CatalogProduct }) {
  const title = block[language].trim();
  const en = language === 'en';
  const snow = winterArt(theme, block);
  const { fontScale } = useWindowDimensions();
  const artTitle = snow && !block.foreground && title === 'Winter sale' && block.align === 'center' && block.size === 18;
  // Keep long, large or off-center headlines clear of the stars along the sides of the wave.
  const overlay = snow && (artTitle || (title.length > 0 && block.align === 'center' &&
    title.length * font(block.size) * fontScale < width * 0.92));
  const backgroundColor = block.background || (snow ? '#064992' : theme.rail);
  const color = block.foreground || contrastColor(backgroundColor);
  const tile = snow && theme.tile.toUpperCase() === '#FFFFFF' ? '#346FAF' : theme.tile;
  const tileStyle = { backgroundColor: tile, borderRadius: theme.radius };
  const ink = contrastColor(tile);
  const accentText = contrastColor(theme.accent);
  const name = en ? hero.nameEn : hero.nameTa;
  const price = formatPrice(hero.pricePaise, language);
  const mrp = hero.printedMrpPaise && hero.printedMrpPaise > hero.pricePaise
    ? formatPrice(hero.printedMrpPaise, language) : undefined;
  const groups = shortcuts.slice(0, 4);
  const column = Math.floor((width - 44) / 3);
  function shortcut(group: Shortcut, wide: boolean) {
    const { tab } = group;
    return (
      <Pressable key={tab.id} accessibilityRole="button" accessibilityLanguage={language} testID={'home-deal-' + tab.id}
        onPress={() => pick(tab.id)} style={state => [s.deal, tileStyle, wide && s.wide, pressed(state.pressed)]}>
        <View style={[s.groupText, wide && s.wideText]}>
          <Text style={[s.tag, group.saving > 0 && { backgroundColor: theme.accent, color: accentText }]}>
            {shortcutSummary(group, en)}
          </Text>
          <Text style={[s.groupName, { color: ink }]} numberOfLines={3} adjustsFontSizeToFit>{tab[language]}</Text>
        </View>
        <TabImage tab={tab} color={ink} radius={theme.radius} width={column - 14} height={column * 0.69} />
      </Pressable>
    );
  }
  return (
    <View testID="home-campaign">
      <View style={{ backgroundColor }}>
        {theme.decoration === 'snow' && !snow &&
          <Text accessible={false} allowFontScaling={false} style={[s.flakes, { color }]}>❄︎ · ✧ · ❄︎ · ✧ · ❄︎</Text>}
        {snow && !overlay && <Image accessible={false} source={require('../../assets/winter-preview/wave.png')}
          resizeMode="stretch" style={{ width: '100%', height: width * 0.15 }} />}
        {!!title && <View testID="home-banner" accessible accessibilityLabel={title} accessibilityLanguage={language}
          accessibilityRole="header" style={[s.headline, overlay && { minHeight: width * 0.22, paddingTop: width * 0.064 }]}>
          {overlay && <Image accessible={false} source={require('../../assets/winter-preview/wave.png')}
            resizeMode="stretch" style={[s.wave, { height: width * 0.22 }]} />}
          {artTitle ? <Image accessible={false} source={require('../../assets/winter-preview/winter-sale.png')}
            resizeMode="contain" style={{ width: width * 0.59, height: width * 0.59 / 3 }} /> :
            <Text style={[s.headlineText, { textAlign: block.align, color, fontSize: font(block.size) }]}>{title}</Text>}
        </View>}
        <View style={[s.line, s.layout, !title && s.noTitle]}>
          <Pressable testID={'home-hero-' + hero.id} accessibilityRole="button" accessibilityLanguage={language}
            accessibilityLabel={[name, hero.packSize, price].join(', ')} accessibilityHint={copy[language].viewProduct}
            disabled={locked || !details} accessibilityState={{ disabled: locked || !details }}
            onPress={() => details?.(hero.id)} style={state => [s.hero, tileStyle, {
              width: groups.length ? column : width - 24,
            }, pressed(state.pressed)]}>
            <Text style={[s.heroName, { color: ink }]} numberOfLines={3} adjustsFontSizeToFit>{name}</Text>
            <Text style={[s.pack, { color: ink }]}>{hero.packSize}</Text>
            <View style={s.priceStack}>
              {mrp && <Text style={s.mrp}>{mrp}</Text>}
              <Text style={[s.price, { color: accentText, backgroundColor: theme.accent }]} adjustsFontSizeToFit
                numberOfLines={1}>{price}</Text>
            </View>
            <View style={[s.photo, { height: column * 0.82, borderRadius: Math.max(0, theme.radius - 6) }]}>
              <ProductPhoto key={hero.imageUrl} fullSize product={hero} allowSampleArt={allowSampleArt} />
            </View>
          </Pressable>
          {groups.length > 0 && <View style={s.groups}>
            {groups.length > 2 ? pairs(groups, shortcut) : groups.map(group => shortcut(group, true))}
          </View>}
        </View>
      </View>
      {snow && <Image source={require('../../assets/winter-preview/fringe.png')} accessible={false}
        resizeMode="stretch" style={{ width: '100%', height: width * 0.094, marginTop: -1 }} />}
    </View>
  );
}

export function Collections({ block, theme, width, language, pick, shortcuts }: Section & Navigation) {
  const columns = Math.min(3, shortcuts.length);
  const itemWidth = Math.floor((width - 24 - (columns - 1) * 10) / columns);
  const artSize = Math.min(146, itemWidth - 12);
  const color = contrastColor(theme.tile);
  return (
    <View testID="home-collections" style={s.section}>
      <SectionTitle block={block} language={language} theme={theme} />
      <View style={[s.line, s.collections]}>{shortcuts.map(({ tab }) => (
        <Pressable key={tab.id} testID={'home-collection-' + tab.id} accessibilityLanguage={language}
          accessibilityRole="button" onPress={() => pick(tab.id)}
          style={state => [s.collection, { width: itemWidth, borderRadius: theme.radius, backgroundColor: theme.tile },
            pressed(state.pressed)]}>
          <TabImage tab={tab} color={color} radius={theme.radius} width={artSize} height={artSize * 0.62} />
          <Text style={[s.caption, { color }]}>{tab[language]}</Text>
        </Pressable>
      ))}</View>
    </View>
  );
}

export function Shelf({ block, theme, language, items, locked, details, allowSampleArt }:
  Section & Actions & { items: CatalogProduct[] }) {
  const color = contrastColor(theme.tile);
  return (
    <View testID="home-featured" style={s.section}>
      <SectionTitle block={block} language={language} theme={theme} />
      <FlatList horizontal showsHorizontalScrollIndicator={false} keyboardShouldPersistTaps="handled" data={items}
        initialNumToRender={3} windowSize={5} keyExtractor={item => item.id}
        snapToInterval={254} decelerationRate="fast" contentContainerStyle={s.shelf}
        renderItem={({ item }) => (
          <Pressable testID={'home-featured-' + item.id} accessibilityRole="button" accessibilityLanguage={language}
            disabled={locked || !details} accessibilityState={{ disabled: locked || !details }}
            onPress={() => details?.(item.id)}
            style={state => [s.pick, { backgroundColor: theme.tile, borderRadius: theme.radius }, pressed(state.pressed)]}>
            <View style={[s.thumb, { borderRadius: Math.min(theme.radius, 12) }]}>
              <ProductPhoto key={item.imageUrl} product={item} allowSampleArt={allowSampleArt} fullSize />
            </View>
            <View style={s.info}>
              <Text style={[s.pickName, { color }]} numberOfLines={2}>{language === 'en' ? item.nameEn : item.nameTa}</Text>
              <Text style={{ color, fontSize: 13 }}>{formatPrice(item.pricePaise, language)} · {item.packSize}</Text>
            </View>
            <Icon name="chevron" size={16} color={color} />
          </Pressable>
        )} />
    </View>
  );
}

const s = StyleSheet.create({
  pressed: { opacity: 0.84, transform: [{ scale: 0.975 }] },
  heading: { paddingHorizontal: 12, paddingTop: 14, paddingBottom: 10, fontWeight: '800', letterSpacing: -0.4 },
  inset: { paddingHorizontal: 12, paddingVertical: 6 },
  banner: { overflow: 'hidden', justifyContent: 'center' },
  bannerText: { paddingHorizontal: 14, paddingVertical: 9, margin: 12, fontSize: 21, fontWeight: '800' },
  headline: { alignItems: 'center', justifyContent: 'center' },
  flakes: { paddingTop: 8, paddingBottom: 4, fontSize: 14, opacity: 0.8, textAlign: 'center' },
  wave: { position: 'absolute', top: 0, width: '100%' },
  headlineText: { width: '100%', paddingVertical: 16, paddingHorizontal: 20, fontWeight: '900' },
  line: { flexDirection: 'row', gap: 10 },
  layout: { paddingHorizontal: 12, paddingBottom: 14 },
  noTitle: { paddingTop: 12 },
  hero: { alignItems: 'center', justifyContent: 'space-between', paddingTop: 12, paddingHorizontal: 7, paddingBottom: 7,
    gap: 5, borderWidth: 0.7, borderColor: '#ffffff35' },
  heroName: { fontSize: 17, fontWeight: '800', textAlign: 'center' },
  pack: { fontSize: 13, fontWeight: '600', textAlign: 'center' },
  priceStack: { alignItems: 'center' },
  mrp: { color: 'white', backgroundColor: '#0B2245', fontSize: 12, fontWeight: '600', paddingHorizontal: 6,
    paddingVertical: 2, textDecorationLine: 'line-through', borderRadius: 4, overflow: 'hidden' },
  price: { fontSize: 19, fontWeight: '900', paddingHorizontal: 8, paddingVertical: 2, borderRadius: 7, overflow: 'hidden' },
  photo: { backgroundColor: '#FFF8EC', width: '100%', overflow: 'hidden' },
  groups: { flex: 1, justifyContent: 'center', gap: 10 },
  deal: { flex: 1, alignItems: 'center', overflow: 'hidden', borderWidth: 0.7, borderColor: '#FFFFFF35',
    justifyContent: 'space-between', gap: 6, paddingBottom: 4 },
  wide: { flexDirection: 'row', paddingHorizontal: 6, paddingVertical: 6, flexBasis: 'auto' },
  groupText: { alignItems: 'center', gap: 6, paddingHorizontal: 2 },
  wideText: { flex: 1 },
  groupName: { textAlign: 'center', fontWeight: '800', fontSize: 14 },
  tag: { textAlign: 'center', fontWeight: '700', fontSize: 11, color: 'white', backgroundColor: '#0B2245',
    paddingHorizontal: 6, paddingVertical: 3, borderRadius: 6, overflow: 'hidden' },
  section: { paddingBottom: 6 },
  collections: { flexWrap: 'wrap', paddingHorizontal: 12 },
  collection: { alignItems: 'center', gap: 6, padding: 6, paddingBottom: 10 },
  caption: { textAlign: 'center', fontSize: 13, fontWeight: '700' },
  shelf: { paddingHorizontal: 12, gap: 10 },
  pick: { flexDirection: 'row', width: 244, alignItems: 'center', gap: 8, padding: 9 },
  info: { flex: 1, gap: 4 },
  pickName: { fontSize: 15, fontWeight: '700' },
  thumb: { width: 58, height: 58, overflow: 'hidden', backgroundColor: '#fff' },
});
