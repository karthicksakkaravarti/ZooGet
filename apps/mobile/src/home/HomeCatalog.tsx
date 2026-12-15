import { type ComponentRef, useMemo, useRef, useState } from 'react';
import {
  FlatList, Keyboard, Pressable, RefreshControl, ScrollView, StyleSheet, Text, TextInput, useWindowDimensions, View,
} from 'react-native';

import type { NativeCatalogProps } from '../catalog/nativeCatalog';
import { ProductCard } from '../catalog/ProductCard';
import { copy } from '../copy';
import { catalogLayout, tokens } from '../tokens';
import { Icon } from '../winter/art';
import { useCatalogBinding, withCatalogBoundary } from '../winter/CatalogBoundary';
import { Collections, Featured, HomeCampaign, palettes } from './HomeCampaign';
import { homeRows, resolveHomeLayout, type HomeLayout, type HomeRow, type Selection, type Sort } from './homeLayout';

export type HomeProps = NativeCatalogProps & { homeLayout?: HomeLayout; homeRefreshing?: boolean };
const sorts = {
  offers: { en: 'Best offers', ta: 'சிறந்த சலுகைகள்' },
  price: { en: 'Price ↑', ta: 'விலை ↑' },
  deals: { en: 'On sale', ta: 'தள்ளுபடி' },
};

function HomeCatalog(props: HomeProps) {
  const { language, products, locked, allowSampleArt, quantities, favouriteIDs } = props;
  const binding = useCatalogBinding(props);
  const t = copy[language];
  const en = language === 'en';
  const [category, setCategory] = useState<Selection>('all');
  const [query, setQuery] = useState('');
  const [sort, setSort] = useState<Sort>('default');
  const [filtersOpen, setFiltersOpen] = useState(false);
  const [expanded, setExpanded] = useState<string | null>(null);
  const { width: windowWidth, fontScale } = useWindowDimensions();
  const [measuredWidth, setMeasuredWidth] = useState(0);
  const width = Math.min(measuredWidth || windowWidth, 560);
  const { columns, cardWidth, gap } = catalogLayout(width - 24, fontScale, language);
  const list = useRef<FlatList<HomeRow>>(null);
  const rail = useRef<ComponentRef<typeof ScrollView>>(null);
  const layout = useMemo(() => resolveHomeLayout(props.homeLayout), [props.homeLayout]);
  const palette = palettes[layout.theme];
  const field = { backgroundColor: palette.field };
  const page = useMemo(() => homeRows(products, layout, columns, { category, query, sort }),
    [products, layout, columns, category, query, sort]);
  const tabs: Selection[] = ['all', ...page.groups.map(group => group.category)];
  const saved = useMemo(() => favouriteIDs && new Set(favouriteIDs), [favouriteIDs]);
  const tabWidth = Math.max(en ? 78 : 102, Math.floor(width / tabs.length));
  function resetScroll() {
    list.current?.scrollToOffset({ offset: 0, animated: false });
  }
  function pick(next: Selection) {
    Keyboard.dismiss();
    setCategory(next);
    setQuery('');
    setSort('default');
    setFiltersOpen(false);
    resetScroll();
    rail.current?.scrollTo({ x: Math.max(0, (tabs.indexOf(next) - 1) * tabWidth), animated: true });
  }
  const section = { groups: page.groups, language, width, pick };
  const productActions = { language, locked, allowSampleArt, details: binding.details };

  function renderRow({ item }: { item: HomeRow }) {
    switch (item.type) {
      case 'campaign':
        return <HomeCampaign {...section} {...productActions} layout={layout} hero={item.hero} />;
      case 'collections':
        return <Collections {...section} />;
      case 'featured':
        return <Featured {...productActions} items={item.items} />;
      case 'products':
        return (
          <View style={s.heading} testID="home-products">
            <View style={s.headingRow}>
              <Text accessibilityRole="header" style={s.title}>
                {page.category !== 'all' ? t.category[page.category] : page.filtered
                  ? (en ? 'Results' : 'முடிவுகள்') : (en ? 'Shop all products' : 'அனைத்துப் பொருட்கள்')}
              </Text>
              {page.filtered && (
                <Pressable accessibilityRole="button" testID="home-view-all" onPress={() => pick('all')} style={s.reset}>
                  <Text style={[s.resetText, { color: palette.deep }]}>{en ? 'View all' : 'அனைத்தும்'}</Text>
                </Pressable>
              )}
            </View>
            {page.empty && (
              <Text accessibilityLiveRegion="polite" style={s.empty}>{products.length ? t.emptySearch : t.emptyCatalog}</Text>
            )}
          </View>
        );
      case 'grid':
        return (
          <View style={[s.grid, { gap }, item.items.some(p => p.id === expanded) && s.expanded]}>
            {item.items.map(product => (
              <View key={product.id} style={{ width: cardWidth }}>
                <ProductCard product={product} language={language} locked={locked} allowSampleArt={allowSampleArt}
                  onQuantityChange={binding.change} quantity={quantities[product.id] ?? 0}
                  onDetails={binding.details} onFavourite={binding.favourite} isFavourite={saved?.has(product.id)}
                  expanded={expanded === product.id} onTogglePack={id => setExpanded(old => old === id ? null : id)} />
              </View>
            ))}
          </View>
        );
    }
  }

  return (
    <View nativeID="ZooGetHomeCatalog" testID="home-catalog" style={s.viewport}
      onLayout={event => setMeasuredWidth(event.nativeEvent.layout.width)}>
      <View style={[s.controls, { backgroundColor: palette.header }]}>
        <View style={{ width }}>
          <View style={s.searchRow}>
            <View style={[s.search, field]}>
              <Icon name="search" size={23} color={tokens.colors.ink} />
              <TextInput testID="home-search" value={query} placeholder={t.search} placeholderTextColor="#374559"
                accessibilityLabel={t.search} style={s.input} autoCorrect={false} returnKeyType="search"
                onChangeText={text => {
                  setQuery(text); setCategory('all'); setSort('default'); setFiltersOpen(false);
                  resetScroll(); rail.current?.scrollTo({ x: 0, animated: false });
                }} />
              {query.length > 0 && (
                <Pressable testID="home-clear" accessibilityRole="button" style={s.clear}
                  accessibilityLabel={en ? 'Clear' : 'நீக்கு'} onPress={() => pick('all')}>
                  <Text style={s.cross} allowFontScaling={false}>×</Text>
                </Pressable>
              )}
            </View>
            <Pressable testID="home-filters" accessibilityRole="button"
              accessibilityLabel={en ? 'Sort and filter' : 'வடிகட்டி'}
              accessibilityState={{ expanded: filtersOpen, selected: sort !== 'default' }}
              style={[s.filter, field, (filtersOpen || sort !== 'default') && s.active]}
              onPress={() => { Keyboard.dismiss(); setFiltersOpen(open => !open); }}>
              <Icon name="filter" color={tokens.colors.ink} size={24} />
            </Pressable>
          </View>
          {filtersOpen && (
            <View style={s.options}>
              {(['offers', 'price', 'deals'] as const).map(key => (
                <Pressable key={key} testID={'home-sort-' + key} accessibilityRole="button"
                  accessibilityState={{ selected: key === sort }} style={[s.option, field, key === sort && s.active]}
                  onPress={() => { setSort(key === sort ? 'default' : key); setFiltersOpen(false); resetScroll(); }}>
                  <Text style={s.optionText}>{sorts[key][language]}</Text>
                </Pressable>
              ))}
            </View>
          )}
          <ScrollView horizontal showsHorizontalScrollIndicator={false} keyboardShouldPersistTaps="handled"
            ref={rail} testID="home-tabs">
            {tabs.map(key => (
              <Pressable key={key} accessibilityRole="button" testID={'home-tab-' + key}
                accessibilityState={{ selected: key === page.category }} style={[s.tab, { width: tabWidth }]}
                onPress={() => pick(key)}>
                <Icon name={key} size={22} />
                <Text style={[s.tabText, page.category === key && s.selected]} adjustsFontSizeToFit numberOfLines={1}>
                  {key === 'all' ? t.all : t.category[key]}
                </Text>
                {page.category === key && <View style={s.underline} />}
              </Pressable>
            ))}
          </ScrollView>
        </View>
      </View>
      <FlatList ref={list} testID="home-store" style={{ width }} data={page.rows} renderItem={renderRow}
        contentInsetAdjustmentBehavior="never" keyboardShouldPersistTaps="handled" keyboardDismissMode="on-drag"
        contentContainerStyle={s.content} keyExtractor={item => item.key} initialNumToRender={6}
        maxToRenderPerBatch={5} windowSize={7} alwaysBounceVertical
        refreshControl={binding.refresh && <RefreshControl refreshing={props.homeRefreshing === true}
          enabled={!locked} tintColor={palette.deep} onRefresh={binding.refresh} />} />
    </View>
  );
}

export const HomeBoundary = withCatalogBoundary(HomeCatalog);

const s = StyleSheet.create({
  viewport: { flex: 1, alignItems: 'center', backgroundColor: 'white' },
  controls: { width: '100%', alignItems: 'center' },
  searchRow: { paddingHorizontal: 12, paddingVertical: 3, flexDirection: 'row', alignItems: 'center', gap: 9 },
  search: { flex: 1, minHeight: 46, flexDirection: 'row', borderRadius: 26, alignItems: 'center', paddingLeft: 13,
    gap: 9, borderWidth: 1, borderColor: '#FFFFFF68' },
  input: { flex: 1, minHeight: 44, padding: 0, color: tokens.colors.ink, fontSize: 15, fontWeight: '500' },
  clear: { width: 44, height: 44, alignItems: 'center', justifyContent: 'center' },
  cross: { fontSize: 25, color: tokens.colors.ink },
  filter: { width: 46, height: 46, borderRadius: 24, alignItems: 'center', justifyContent: 'center' },
  active: { backgroundColor: '#FFDA68' },
  options: { flexDirection: 'row', justifyContent: 'center', gap: 6, padding: 6, flexWrap: 'wrap' },
  option: { minHeight: 44, paddingHorizontal: 11, borderRadius: 14, alignItems: 'center', justifyContent: 'center' },
  optionText: { fontSize: 13, fontWeight: '700', color: tokens.colors.ink },
  tab: { alignItems: 'center', justifyContent: 'center', minHeight: 60, gap: 4, paddingHorizontal: 3, paddingVertical: 9 },
  tabText: { color: 'white', fontWeight: '600', fontSize: 13, textShadowColor: '#0000004D',
    textShadowOffset: { width: 0, height: 1 }, textShadowRadius: 2 },
  selected: { fontWeight: '900' },
  underline: { position: 'absolute', bottom: 0, borderRadius: 3, height: 3, width: '65%', backgroundColor: 'white' },
  content: { paddingBottom: 110 },
  heading: { paddingHorizontal: 12, paddingTop: 14, paddingBottom: 12, gap: 12 },
  headingRow: { flexDirection: 'row', gap: 10, justifyContent: 'space-between', alignItems: 'center' },
  title: { flexShrink: 1, fontSize: 18, fontWeight: '800', color: '#162237', letterSpacing: -0.4 },
  reset: { minHeight: 44, justifyContent: 'center' },
  resetText: { fontSize: 14, fontWeight: '700' },
  empty: { ...tokens.typography.body, color: tokens.colors.muted },
  grid: { flexDirection: 'row', paddingHorizontal: 12, paddingBottom: 12 },
  expanded: { alignItems: 'flex-start' },
});
