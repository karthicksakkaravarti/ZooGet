import type { CatalogProduct, Language } from '@zooget/core';
import { Image, Pressable, ScrollView, StyleSheet, Text, View } from 'react-native';
import { Groceries, Icon } from './art';
import { aisle, frequent, names, saleTiles, saving, type Selection } from './departments';

const blue = '#064992';
const press = ({ pressed }: { pressed: boolean }) => pressed && { opacity: 0.8, transform: [{ scale: 0.98 }] };
type Props = {
  language: Language;
  width: number;
  products: readonly CatalogProduct[];
  pick: (key: Selection) => void;
  details: (id: string) => void;
};

export function WinterCampaign({ language, products, width, pick, details }: Props) {
  const en = language === 'en';
  const tea = products.find(p => p.id === 'tea');
  const margin = 12;
  const gap = 10;
  const tile = Math.floor((width - 2 * margin - 2 * gap) / 3);
  const row = Math.max(106, Math.round(tile * 0.95));
  const card = tile;
  const banner = Math.round(width * 0.73);
  const offer = (key: Selection) => Math.max(0, ...products.filter(p => aisle(p) === key).map(saving));
  return (
    <>
      <View style={s.campaign}>
        <View style={[s.heading, { height: width * 0.216 }]}>
          <Image accessible={false} source={require('../../assets/winter-preview/wave.png')} style={s.wave} resizeMode="stretch" />
          {en ? (
            <Image accessibilityLabel="Winter sale" accessible source={require('../../assets/winter-preview/winter-sale.png')}
              style={{ width: width * 0.59, height: width * 0.59 / 3, marginTop: width * 0.068 }} resizeMode="contain" />
          ) : <Text style={s.tamil}>குளிர்காலச் சலுகை</Text>}
        </View>
        <View style={[s.grid, { height: row * 2 + gap }]}>
          {tea && (
            <Pressable accessibilityRole="button" testID="winter-feature-tea" onPress={() => details(tea.id)}
              style={state => [s.tile, s.feature, { width: tile }, press(state)]}>
              <Text style={s.featureName} adjustsFontSizeToFit numberOfLines={2}>{en ? 'Winter\nspecial' : 'சிறப்பு\nசலுகை'}</Text>
              <View style={s.featurePrice}>
                {tea.printedMrpPaise && <Text style={s.oldPrice}>₹{tea.printedMrpPaise / 100}</Text>}
                <Text style={s.price}>₹{tea.pricePaise / 100}</Text>
              </View>
              <Text numberOfLines={1} style={s.featureSubtitle} adjustsFontSizeToFit>{en ? tea.nameEn : tea.nameTa}</Text>
              <View style={s.tea}>
                <Groceries name="tea" width={tile * 0.91} height={row * 1.04} />
              </View>
            </Pressable>
          )}
          <View style={s.deals}>
            {saleTiles.map(key => (
              <Pressable key={key} accessibilityRole="button" testID={'winter-deal-' + key}
                onPress={() => pick(key)} style={state => [s.tile, { width: tile, height: row }, press(state)]}>
                <View style={s.tag}>
                  <Text style={s.upTo}>{en ? 'Up to' : 'வரை'}</Text>
                  <Text style={s.discount}>{offer(key)}%{en && ' OFF'}</Text>
                </View>
                <Text style={s.tileName} numberOfLines={2} adjustsFontSizeToFit>{names[key][language]}</Text>
                <View style={s.tileArt}>
                  <Groceries name={key} width={tile - 8} height={row * 0.68} />
                </View>
              </Pressable>
            ))}
          </View>
        </View>
        <ScrollView horizontal showsHorizontalScrollIndicator={false} contentContainerStyle={s.offers}
          snapToInterval={banner + gap} decelerationRate="fast" keyboardShouldPersistTaps="handled">
          {(['dairy', 'bakery', 'care'] as const).map(key => (
            <Pressable key={key} testID={'winter-banner-' + key} accessibilityRole="button" onPress={() => pick(key)}
              style={state => [s.banner, { width: banner }, press(state)]}>
              <View style={s.offerPicture}><Groceries name={key} width={58} height={55} /></View>
              <View style={s.bannerText}>
                <Text numberOfLines={1} adjustsFontSizeToFit style={s.bannerTitle}>
                  {en ? 'Up to ' + offer(key) + '% off' : offer(key) + '% வரை தள்ளுபடி'}
                </Text>
                <Text numberOfLines={1} adjustsFontSizeToFit style={s.bannerBody}>
                  {en ? ({ dairy: 'Milk, butter & more', bakery: 'Bread & croissants', care: 'Everyday personal care' })[key] : names[key].ta}
                </Text>
              </View>
              <Icon name="chevron" color={blue} size={18} />
            </Pressable>
          ))}
        </ScrollView>
      </View>
      <Image accessible={false} source={require('../../assets/winter-preview/fringe.png')} resizeMode="stretch"
        style={{ width: '100%', height: width * 0.094, marginTop: -1 }} />
      <View style={s.frequent}>
        <Text accessibilityRole="header" style={s.section}>{en ? 'Frequently bought' : 'அடிக்கடி வாங்குபவை'}</Text>
        <View style={s.aisles}>
          {frequent.map((key, index) => (
            <Pressable accessibilityRole="button" testID={'winter-aisle-' + key} key={key} onPress={() => pick(key)}
              style={state => [s.aisle, { width: card, backgroundColor: ['#fff1dc', '#ebeffe', '#f8eada', '#e8f6ff', '#ebf8e7', '#fff2cc'][index] }, press(state)]}>
              <View style={s.mini}>
                <Groceries name={key === 'drinks' ? 'coffee' : key} height={card * 0.51} width={card - 18} />
              </View>
              <Text numberOfLines={2} adjustsFontSizeToFit style={s.smallTitle}>{names[key][language]}</Text>
            </Pressable>
          ))}
        </View>
      </View>
    </>
  );
}

const s = StyleSheet.create({
  campaign: { backgroundColor: blue },
  heading: { alignItems: 'center', justifyContent: 'center' },
  wave: { position: 'absolute', top: -0.5, width: '100%', height: '101%' },
  tamil: { marginTop: 26, fontWeight: '900', fontSize: 21, color: '#fff2cc' },
  grid: { flexDirection: 'row', paddingHorizontal: 12, gap: 10, justifyContent: 'center' },
  tile: { backgroundColor: '#4887c9', borderRadius: 16, alignItems: 'center', overflow: 'hidden',
    borderColor: '#ffffff33', borderWidth: 0.7, borderCurve: 'continuous' },
  deals: { flex: 1, flexDirection: 'row', flexWrap: 'wrap', justifyContent: 'space-between', rowGap: 10 },
  tag: { flexDirection: 'row', backgroundColor: '#092e5d', borderBottomLeftRadius: 6, borderBottomRightRadius: 6, overflow: 'hidden' },
  upTo: { color: 'white', fontWeight: '700', fontSize: 9, paddingVertical: 2, paddingHorizontal: 4 },
  discount: { fontSize: 9, fontWeight: '900', color: '#072348', paddingVertical: 2, paddingHorizontal: 5, backgroundColor: '#ffda66', borderBottomLeftRadius: 6 },
  feature: { paddingTop: 11, backgroundColor: '#5293d5' },
  featureName: { color: 'white', fontSize: 17, lineHeight: 18, letterSpacing: -0.3, fontWeight: '800', textAlign: 'center' },
  featurePrice: { alignItems: 'center', marginTop: 7 },
  oldPrice: { backgroundColor: '#103b6c', color: '#fff', textDecorationLine: 'line-through', fontWeight: '600', fontSize: 11,
    paddingVertical: 2, paddingHorizontal: 6, borderRadius: 4, overflow: 'hidden', marginBottom: -2 },
  price: { backgroundColor: '#ffd14b', color: '#08254b', fontSize: 19, fontWeight: '900', paddingHorizontal: 9, paddingVertical: 2, borderRadius: 6, overflow: 'hidden' },
  featureSubtitle: { color: 'white', textAlign: 'center', fontSize: 12.5, fontWeight: '700', marginTop: 4, maxWidth: '90%' },
  tea: { position: 'absolute', bottom: -3, transform: [{rotate: '-5deg'}] },
  tileName: { textAlign: 'center', color: '#fff', fontWeight: '700', fontSize: 13.5, letterSpacing: -0.2, marginTop: 6, paddingHorizontal: 4 },
  tileArt: { position: 'absolute', bottom: -6, alignItems: 'center' },
  offers: { flexDirection: 'row', paddingHorizontal: 12, gap: 10, paddingTop: 14, paddingBottom: 4 },
  banner: { backgroundColor: '#d9efff', borderRadius: 13, overflow: 'hidden', paddingHorizontal: 11, height: 53,
    flexDirection: 'row', alignItems: 'center', gap: 9 },
  offerPicture: { alignSelf: 'flex-start', marginTop: 3, width: 61, alignItems: 'center', transform: [{ rotate: '-8deg' }] },
  bannerText: { flex: 1, gap: 1 },
  bannerTitle: { fontSize: 15, fontWeight: '800', color: '#073b76' },
  bannerBody: { fontSize: 13, fontWeight: '500', color: '#164675' },
  frequent: { paddingHorizontal: 12, paddingTop: 11 },
  section: { fontSize: 18, fontWeight: '800', letterSpacing: -0.4, color: '#162237', marginBottom: 11 },
  aisles: { flexDirection: 'row', flexWrap: 'wrap', justifyContent: 'space-between', rowGap: 12 },
  aisle: { borderRadius: 15, padding: 4, alignItems: 'center' },
  mini: { backgroundColor: '#ffffffde', width: '100%', alignItems: 'center', paddingVertical: 5, borderRadius: 12 },
  smallTitle: { fontSize: 12, fontWeight: '600', textAlign: 'center', color: '#182134', marginTop: 6, marginBottom: 4 },
});
