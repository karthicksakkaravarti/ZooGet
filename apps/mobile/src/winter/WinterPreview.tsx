import { type ComponentRef, useRef, useState } from 'react';
import {
  Keyboard, Pressable, ScrollView, StyleSheet, Text, TextInput, View,
  useWindowDimensions,
} from 'react-native';
import type { NativeCatalogProps } from '../catalog/nativeCatalog';
import { useCatalogBinding, withCatalogBoundary } from './CatalogBoundary';
import { ProductSection } from '../catalog/ProductSection';
import { Icon } from './art';
import { aisle, departments, names, saving, tabs, type Selection } from './departments';
import { WinterCampaign } from './WinterCampaign';

const ink = '#102743';
const sky = '#3985d3';
const orders = {
  best: { en: 'Best offers', ta: 'சிறந்த சலுகைகள்' },
  price: { en: 'Price ↑', ta: 'விலை ↑' },
  deals: { en: '20% off or more', ta: '20% சலுகை' },
};

function ZooGetWinterPreview(props: NativeCatalogProps) {
  const { language, products } = props;
  const en = language === 'en';
  const [selected, setSelected] = useState<Selection>('all');
  const [query, setQuery] = useState('');
  const [sort, setSort] = useState<keyof typeof orders | null>(null);
  const [optionsOpen, setOptionsOpen] = useState(false);
  const store = useRef<ComponentRef<typeof ScrollView>>(null);
  const rail = useRef<ComponentRef<typeof ScrollView>>(null);
  const size = useWindowDimensions();
  const width = Math.min(size.width, 520);
  const tabWidth = en ? Math.max(65, Math.floor(width / 5.75)) : 92;
  const binding = useCatalogBinding(props);

  function pick(key: Selection) {
    Keyboard.dismiss();
    setSelected(key);
    setQuery('');
    setSort(null);
    setOptionsOpen(false);
    store.current?.scrollTo({y: 0, animated: false});
    const index = tabs.findIndex(tab => tab === key);
    rail.current?.scrollTo({ x: Math.max(0, tabWidth * (index - 2)), animated: true });
  }
  const normalized = query.trim().toLowerCase();
  const showSale = selected === 'all' && !normalized && !sort;
  const results = products.filter(p => {
    const group = aisle(p);
    return (selected === 'all' || selected === group)
      && (sort !== 'deals' || saving(p) >= 20)
      && [p.nameEn, p.nameTa, p.packSize, names[group].en, names[group].ta]
        .some(term => term.toLowerCase().includes(normalized));
  });
  if (sort === 'price') results.sort((a,b) => a.pricePaise - b.pricePaise);
  if (sort === 'best') results.sort((a,b) => saving(b) - saving(a));

  return (
    <View style={styles.viewport} nativeID="ZooGetWinterPreview">
      <View style={{ width, flex: 1 }}>
        <View style={styles.searchHeader}>
          <View style={styles.field}>
            <Icon name="search" color={ink} size={23} />
            <TextInput testID="winter-search" placeholder={en ? 'Search for “milk”' : 'பொருட்களைத் தேடுங்கள்'}
              placeholderTextColor="#28496b" accessibilityLabel={en ? 'Search groceries' : 'தேடுங்கள்'}
              value={query} style={styles.input} autoCorrect={false} autoCapitalize="none" returnKeyType="search"
              onChangeText={value => {
                setQuery(value); setSelected('all'); setSort(null); setOptionsOpen(false);
                store.current?.scrollTo({y: 0, animated: false});
                rail.current?.scrollTo({x: 0, animated: false});
              }} />
            {query.length > 0 && (
              <Pressable accessibilityRole="button" testID="winter-clear" accessibilityLabel={en ? 'Clear' : 'நீக்கு'}
                style={styles.clear} onPress={() => pick('all')}><Text style={styles.x}>×</Text></Pressable>
            )}
          </View>
          <Pressable testID="winter-filters" accessibilityRole="button" accessibilityLabel={en ? 'Sort and filter' : 'வடிகட்டி'}
            accessibilityState={{expanded: optionsOpen, selected: !!sort}}
            style={[styles.filter, (optionsOpen || !!sort) && styles.filtered]}
            onPress={() => { Keyboard.dismiss(); setOptionsOpen(!optionsOpen); }}>
            <Icon name="filter" color={ink} size={24} />
          </Pressable>
        </View>
        {optionsOpen && (
          <View style={styles.options}>
            {(Object.keys(orders) as (keyof typeof orders)[]).map(key => (
              <Pressable accessibilityRole="button" key={key} onPress={() => {
                setSort(key === sort ? null : key); setOptionsOpen(false);
                store.current?.scrollTo({ y: 0, animated: false });
              }} style={[styles.option, sort === key && styles.filtered]}>
                <Text style={styles.optionName}>{orders[key][language]}</Text>
              </Pressable>
            ))}
          </View>
        )}
        <View style={styles.strip}>
          <ScrollView ref={rail} horizontal showsHorizontalScrollIndicator={false} keyboardShouldPersistTaps="handled"
            contentContainerStyle={styles.rail} testID="winter-tabs">
            {tabs.map(key => (
              <Pressable testID={'winter-tab-' + key} key={key} onPress={() => pick(key)}
                accessibilityRole="button" accessibilityState={{ selected: selected === key }}
                style={({pressed}) => [styles.tab, {width: tabWidth, opacity: pressed ? 0.65 : 1}]}>
                <Icon name={key} size={22} />
                <Text numberOfLines={1} adjustsFontSizeToFit style={[styles.tabText, selected === key && styles.active]}>
                  {departments[key][language]}
                </Text>
                {selected === key && <View style={styles.indicator} />}
              </Pressable>
            ))}
          </ScrollView>
        </View>
        <ScrollView ref={store} testID="winter-store" contentInsetAdjustmentBehavior="never" keyboardDismissMode="on-drag"
          keyboardShouldPersistTaps="handled" showsVerticalScrollIndicator={false} style={styles.scroll}
          contentContainerStyle={styles.content}>
          {showSale ? (
            <WinterCampaign language={language} width={width} products={products} pick={pick}
              details={id => binding.details?.(id)} />
          ) : (
            <View style={styles.heading}>
              <Text style={styles.title} numberOfLines={2} accessibilityRole="header">
                {normalized ? (en ? 'Search results' : 'தேடல் முடிவுகள்') : names[selected][language]}
              </Text>
              <Pressable accessibilityRole="button" onPress={() => pick('all')} hitSlop={10}>
                <Text style={styles.back}>{en ? 'View all' : 'அனைத்தும்'}</Text>
              </Pressable>
            </View>
          )}
          <View style={styles.products}>
            {showSale && <Text accessibilityRole="header" style={styles.title}>{en ? 'Shop all products' : 'அனைத்துப் பொருட்கள்'}</Text>}
            <ProductSection products={results} language={language} quantities={props.quantities}
              locked={props.locked} onQuantityChange={binding.change} onDetails={binding.details}
              favouriteIDs={props.favouriteIDs} onFavourite={binding.favourite}
              allowSampleArt={props.allowSampleArt} emptyMessage={en ? 'No matches. Try another item.' : 'வேறு பொருளைத் தேடுங்கள்.'} />
          </View>
        </ScrollView>
      </View>
    </View>
  );
}

const styles = StyleSheet.create({
  viewport: { flex: 1, alignItems: 'center', backgroundColor: 'white' },
  searchHeader: { backgroundColor: sky, flexDirection: 'row', gap: 9, alignItems: 'center', paddingHorizontal: 12, paddingVertical: 3 },
  field: { flex: 1, height: 46, borderRadius: 26, backgroundColor: '#d3edff', flexDirection: 'row', alignItems: 'center',
    borderWidth: 1, borderColor: '#ffffff68', paddingLeft: 13, gap: 9 },
  filter: { width: 46, height: 46, alignItems: 'center', justifyContent: 'center', borderRadius: 24,
    backgroundColor: '#d3edff', borderColor: '#ffffff68', borderWidth: 1 },
  filtered: { backgroundColor: '#ffda68' },
  input: { flex: 1, color: ink, height: 44, fontSize: 15, fontWeight: '500', padding: 0 },
  clear: { width: 44, height: 44, alignItems: 'center', justifyContent: 'center' },
  x: { fontSize: 25, color: ink },
  strip: { backgroundColor: sky, borderBottomWidth: StyleSheet.hairlineWidth, borderColor: '#ffffff50', height: 59 },
  rail: { paddingHorizontal: 3 },
  tab: { alignItems: 'center', justifyContent: 'center', gap: 3, paddingTop: 2 },
  tabText: { fontSize: 11.5, color: '#fff', fontWeight: '500' },
  active: { fontWeight: '800' },
  indicator: { position: 'absolute', bottom: 0, borderRadius: 3, height: 3, width: '65%', backgroundColor: '#fff' },
  scroll: { flex: 1, backgroundColor: 'white' },
  content: { paddingBottom: 120 },
  heading: { flexDirection: 'row', alignItems: 'center', justifyContent: 'space-between', paddingHorizontal: 15, paddingTop: 18, gap: 10 },
  title: { fontSize: 19, fontWeight: '800', color: ink, letterSpacing: -0.4, flexShrink: 1 },
  back: { fontSize: 14, fontWeight: '700', color: '#105695' },
  options: { flexDirection: 'row', gap: 6, justifyContent: 'center', backgroundColor: sky, paddingTop: 6 },
  option: { minHeight: 38, paddingHorizontal: 11, alignItems: 'center', justifyContent: 'center', borderRadius: 12, backgroundColor: '#d3edff' },
  optionName: { color: ink, fontSize: 12, fontWeight: '600' },
  products: { paddingHorizontal: 14, paddingTop: 14, gap: 12 },
});

export const WinterPreview = withCatalogBoundary(ZooGetWinterPreview);
