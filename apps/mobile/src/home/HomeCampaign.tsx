import { formatPrice, type CatalogProduct, type Language } from '@zooget/core';
import { Image, Pressable, ScrollView, StyleSheet, Text, View } from 'react-native';

import { ProductPhoto } from '../catalog/ProductCard';
import { copy } from '../copy';
import { Groceries, Icon } from '../winter/art';
import { defaultHomeLayout, type Category, type Group, type HomeLayout } from './homeLayout';

export const palettes = {
  winter: { header: '#3985D3', deep: '#064992', field: '#D3EDFF', tile: '#346FAF' },
  sunrise: { header: '#C34C24', deep: '#8F2F19', field: '#FFF0DD', tile: '#AE4628' },
  leaf: { header: '#187456', deep: '#064F3A', field: '#DAF6E8', tile: '#226E56' },
};

type SectionProps = {
  language: Language;
  width: number;
  groups: Group[];
  pick: (category: Category) => void;
};
type ProductProps = {
  allowSampleArt: boolean;
  locked: boolean;
  details?: (id: string) => void;
};

const press = ({ pressed }: { pressed: boolean }) => pressed && s.pressed;
function groupSubtitle(group: Group, language: Language) {
  const { saving, count } = group;
  if (saving > 0) return language === 'en' ? 'Up to ' + saving + '% off' : saving + '% வரை';
  if (language === 'ta') return count + (count === 1 ? ' பொருள்' : ' பொருட்கள்');
  return count + (count === 1 ? ' item' : ' items');
}

function Banner({ layout, language, width }: Pick<SectionProps, 'language' | 'width'> & { layout: HomeLayout }) {
  const winter = layout.theme === 'winter';
  const title = language === 'en' ? layout.bannerEn : layout.bannerTa;
  const useArtwork = winter && language === 'en' && title === defaultHomeLayout.bannerEn;
  return (
    <View testID="home-banner" accessible accessibilityLabel={title} accessibilityLanguage={language}
      accessibilityRole="header" style={[s.banner, winter && { minHeight: width * 0.22, paddingTop: width * 0.068 }]}>
      {winter && <Image accessible={false} source={require('../../assets/winter-preview/wave.png')}
        resizeMode="stretch" style={[s.wave, { height: width * 0.22 }]} />}
      {useArtwork ? (
        <Image source={require('../../assets/winter-preview/winter-sale.png')} accessible={false}
          resizeMode="contain" style={{ width: width * 0.59, height: width * 0.59 / 3 }} />
      ) : (
        <Text style={[s.bannerTitle, winter && s.winterText]}>{title}</Text>
      )}
    </View>
  );
}

export function HomeCampaign({ layout, hero, groups, width, pick, language, allowSampleArt, locked, details }:
  SectionProps & ProductProps & { layout: HomeLayout; hero: CatalogProduct }) {
  const colors = palettes[layout.theme];
  const winter = layout.theme === 'winter';
  const tile = Math.floor((width - 44) / 3);
  const media = Math.round(tile * 0.82);
  const name = language === 'en' ? hero.nameEn : hero.nameTa;
  const price = formatPrice(hero.pricePaise, language);
  const mrp = hero.printedMrpPaise && hero.printedMrpPaise > hero.pricePaise
    ? formatPrice(hero.printedMrpPaise, language) : undefined;
  const tileStyle = { backgroundColor: colors.tile };
  // With fewer than three categories the right column stacks wide tiles instead of reserving empty slots.
  function groupTile(group: Group, wide: boolean) {
    const key = group.category;
    const artSize = Math.min(media, wide ? tile * 0.88 : tile * 0.7);
    return (
      <Pressable key={key} accessibilityRole="button" accessibilityLanguage={language} testID={'home-deal-' + key}
        onPress={() => pick(key)} style={state => [s.tile, tileStyle, wide && s.wide, press(state)]}>
        <View style={[s.groupText, wide && s.wideText]}>
          <Text style={[s.tag, group.saving > 0 && s.offer]}>{groupSubtitle(group, language)}</Text>
          <Text style={s.groupName}>{copy[language].category[key]}</Text>
        </View>
        <Groceries name={key} width={tile - 12} height={artSize} />
      </Pressable>
    );
  }
  return (
    <View testID="home-campaign">
      <View style={{ backgroundColor: colors.deep }}>
        <Banner layout={layout} language={language} width={width} />
        <View style={s.layout}>
          <Pressable accessibilityRole="button" testID={'home-hero-' + hero.id} accessibilityLanguage={language}
            accessibilityLabel={[name, hero.packSize, price].join(', ')} accessibilityHint={copy[language].viewProduct}
            disabled={locked || !details} accessibilityState={{ disabled: locked || !details }}
            onPress={() => details?.(hero.id)}
            style={state => [s.feature, tileStyle, { width: groups.length === 3 ? tile : Math.floor(width * 0.39) }, press(state)]}>
            <Text numberOfLines={3} adjustsFontSizeToFit style={s.name}>{name}</Text>
            <Text style={s.pack}>{hero.packSize}</Text>
            <View style={s.priceStack}>
              {mrp && <Text style={s.mrp}>{mrp}</Text>}
              <Text adjustsFontSizeToFit numberOfLines={1} style={s.price}>{price}</Text>
            </View>
            <View style={[s.photo, { height: media }]}>
              <ProductPhoto key={hero.imageUrl} fullSize product={hero} allowSampleArt={allowSampleArt} />
            </View>
          </Pressable>
          <View style={s.groups}>
            {groups.length === 3 ? (
              <>
                <View style={s.pair}>{groups.slice(0, 2).map(group => groupTile(group, false))}</View>
                {groupTile(groups[2], true)}
              </>
            ) : groups.map(group => groupTile(group, true))}
          </View>
        </View>
      </View>
      {winter && <Image source={require('../../assets/winter-preview/fringe.png')} accessible={false}
        resizeMode="stretch" style={{ width: '100%', height: width * 0.094, marginTop: -1 }} />}
    </View>
  );
}

const pastels = { pantry: '#FFF0DB', household: '#EBEFFF', produce: '#E9F7E7' };
export function Collections({ language, groups, pick, width }: SectionProps) {
  const tile = Math.min(168, Math.floor((width - 24 - 10 * (groups.length - 1)) / groups.length));
  return (
    <View style={s.section} testID="home-collections">
      <Text style={s.heading} accessibilityRole="header">
        {language === 'en' ? 'Shop by category' : 'வகை வாரியாக வாங்குங்கள்'}
      </Text>
      <View style={s.pair}>
        {groups.map(({ category }) => (
          <Pressable key={category} testID={'home-collection-' + category} accessibilityRole="button"
            accessibilityLanguage={language} onPress={() => pick(category)}
            style={state => [s.collection, { backgroundColor: pastels[category] }, press(state)]}>
            <View style={s.illustration}>
              <Groceries name={category} width={tile - 18} height={tile * 0.54} />
            </View>
            <Text style={s.caption}>{copy[language].category[category]}</Text>
          </Pressable>
        ))}
      </View>
    </View>
  );
}

export function Featured({ items, language, details, allowSampleArt, locked }:
  ProductProps & { items: readonly CatalogProduct[]; language: Language }) {
  return (
    <View style={[s.section, s.featured]} testID="home-featured">
      <Text accessibilityRole="header" style={[s.heading, { paddingHorizontal: 12 }]}>
        {language === 'en' ? 'Handpicked for you' : 'உங்களுக்காகத் தேர்ந்தெடுத்தவை'}
      </Text>
      <ScrollView horizontal showsHorizontalScrollIndicator={false} keyboardShouldPersistTaps="handled"
        contentContainerStyle={s.rail} snapToInterval={254} decelerationRate="fast">
        {items.map(product => (
          <Pressable key={product.id} testID={'home-featured-' + product.id} accessibilityRole="button"
            accessibilityLanguage={language} accessibilityHint={copy[language].viewProduct}
            disabled={locked || !details} accessibilityState={{ disabled: locked || !details }}
            onPress={() => details?.(product.id)} style={state => [s.pick, press(state)]}>
            <View style={s.thumb}>
              <ProductPhoto key={product.imageUrl} product={product} allowSampleArt={allowSampleArt} fullSize />
            </View>
            <View style={s.info}>
              <Text style={s.pickName} numberOfLines={2}>{language === 'en' ? product.nameEn : product.nameTa}</Text>
              <Text style={s.pickPrice}>{formatPrice(product.pricePaise, language)} · {product.packSize}</Text>
            </View>
            <Icon name="chevron" size={16} color="#122A4B" />
          </Pressable>
        ))}
      </ScrollView>
    </View>
  );
}

const s = StyleSheet.create({
  pressed: { opacity: 0.82, transform: [{ scale: 0.98 }] },
  banner: { alignItems: 'center', justifyContent: 'center' },
  wave: { position: 'absolute', top: 0, width: '100%' },
  bannerTitle: { textAlign: 'center', color: '#FFF2CC', fontWeight: '900', fontSize: 23, padding: 16 },
  winterText: { paddingHorizontal: '12%', paddingTop: 12 },
  layout: { flexDirection: 'row', paddingHorizontal: 12, paddingBottom: 14, gap: 10 },
  feature: { paddingTop: 12, paddingHorizontal: 7, paddingBottom: 7, borderRadius: 16, alignItems: 'center',
    justifyContent: 'space-between', gap: 5, borderWidth: 0.7, borderColor: '#ffffff35' },
  name: { color: 'white', fontWeight: '800', textAlign: 'center', fontSize: 17, letterSpacing: -0.3 },
  pack: { color: 'white', fontSize: 13, fontWeight: '600', textAlign: 'center' },
  priceStack: { alignItems: 'center' },
  mrp: { color: 'white', fontSize: 12, backgroundColor: '#0B2245', fontWeight: '600', paddingHorizontal: 6,
    paddingVertical: 2, textDecorationLine: 'line-through', borderRadius: 4, overflow: 'hidden' },
  price: { color: '#0B2245', fontWeight: '900', fontSize: 19, backgroundColor: '#FFDA66',
    paddingHorizontal: 7, paddingVertical: 2, borderRadius: 7, overflow: 'hidden' },
  photo: { backgroundColor: '#FFF8EC', width: '100%', borderRadius: 11, overflow: 'hidden' },
  groups: { flex: 1, gap: 10 },
  pair: { flexDirection: 'row', gap: 10 },
  tile: { flex: 1, alignItems: 'center', overflow: 'hidden', borderRadius: 16, borderWidth: 0.7,
    borderColor: '#FFFFFF35', justifyContent: 'space-between', gap: 6, paddingBottom: 4 },
  wide: { flexDirection: 'row', paddingHorizontal: 6, paddingVertical: 6, flexBasis: 'auto' },
  groupText: { alignItems: 'center', gap: 6, paddingHorizontal: 2 },
  wideText: { flex: 1 },
  groupName: { textAlign: 'center', fontWeight: '800', color: 'white', fontSize: 14 },
  tag: { textAlign: 'center', fontWeight: '700', fontSize: 11, color: 'white', backgroundColor: '#0B2245',
    paddingHorizontal: 6, paddingVertical: 3, borderRadius: 6, overflow: 'hidden' },
  offer: { backgroundColor: '#FFDA66', color: '#0B2245', fontWeight: '900' },
  section: { gap: 11, paddingHorizontal: 12, paddingTop: 14, paddingBottom: 6 },
  heading: { color: '#162237', fontSize: 18, fontWeight: '800', letterSpacing: -0.4 },
  collection: { flex: 1, alignItems: 'center', gap: 6, borderRadius: 15, padding: 4, paddingBottom: 10 },
  illustration: { width: '100%', alignItems: 'center', paddingVertical: 6, borderRadius: 12, backgroundColor: '#FFFFFFDC' },
  caption: { color: '#182134', textAlign: 'center', fontSize: 13, fontWeight: '700' },
  featured: { paddingHorizontal: 0 },
  rail: { gap: 10, paddingHorizontal: 12 },
  pick: { flexDirection: 'row', width: 244, alignItems: 'center', gap: 8, padding: 9, borderRadius: 16,
    backgroundColor: '#FFF6E5', borderWidth: 1, borderColor: '#F4E9D3' },
  info: { flex: 1, gap: 4 },
  pickName: { fontSize: 15, fontWeight: '700', color: '#122A4B' },
  pickPrice: { fontSize: 13, fontWeight: '600', color: '#333F50' },
  thumb: { width: 58, height: 58, borderRadius: 12, overflow: 'hidden', backgroundColor: 'white' },
});
