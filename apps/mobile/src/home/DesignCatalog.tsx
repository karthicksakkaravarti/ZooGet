import { type ComponentRef, useEffect, useMemo, useRef, useState } from 'react';
import {
  AccessibilityInfo, Animated, FlatList, Keyboard, Pressable, RefreshControl, ScrollView, StyleSheet, Text,
  TextInput, View, useWindowDimensions,
} from 'react-native';
import type { CatalogProduct, Language } from '@zooget/core';
import { contrastColor, isStoreDesign, type Block, type StoreDesign, type Tab, type Theme } from '@zooget/core/store-design';
import { ProductCard } from '../catalog/ProductCard';
import type { NativeCatalogProps } from '../catalog/nativeCatalog';
import { copy } from '../copy';
import { Icon } from '../winter/art';
import { useCatalogBinding, withCatalogBoundary } from '../winter/CatalogBoundary';
import { Campaign, Collections, font, ImageBanner, SectionTitle, Shelf, TabImage } from './DesignSections';
import { designPage, gridLayout, type DesignRow, type HomeSort } from '@zooget/core/design-page';

type DesignProps = NativeCatalogProps & {
  homeLayout?: StoreDesign;
  homeRevision?: number;
  homeRefreshing?: boolean;
};
const sorts = {
  offers: { en: 'Best offers', ta: 'சிறந்த சலுகைகள்' },
  price: { en: 'Price ↑', ta: 'விலை ↑' },
  deals: { en: 'On sale', ta: 'தள்ளுபடி' },
};

function useReducedMotion() {
  const [reduced, setReduced] = useState(true);
  useEffect(() => {
    let current = true;
    const subscription = AccessibilityInfo.addEventListener('reduceMotionChanged', value => {
      current = false;
      setReduced(value);
    });
    void AccessibilityInfo.isReduceMotionEnabled().then(value => { if (current) setReduced(value); }, () => {});
    return () => { current = false; subscription.remove(); };
  }, []);
  return reduced;
}

type Control = { block: Block; theme: Theme; language: Language };
function Rail({ block, theme, language, width, tabs, selected, pick, reduced }: Control & {
  width: number; tabs: Tab[]; selected: Tab; pick: (id: string) => void; reduced: boolean;
}) {
  const scroller = useRef<ComponentRef<typeof ScrollView>>(null);
  const tabWidth = Math.max(language === 'en' ? 75 : 104, Math.floor(width / tabs.length));
  const index = tabs.indexOf(selected);
  const offset = useRef(new Animated.Value(index * tabWidth)).current;
  const backgroundColor = block.background || theme.rail;
  const color = block.foreground || contrastColor(backgroundColor);
  const left = Math.max(0, Math.min(tabs.length * tabWidth - width, index * tabWidth - (width - tabWidth) / 2));
  const initialOffset = useRef({ x: left, y: 0 });
  useEffect(() => {
    scroller.current?.scrollTo({ x: left, animated: !reduced });
    if (reduced) {
      offset.setValue(index * tabWidth);
      return;
    }
    const animation = Animated.spring(offset, {
      toValue: index * tabWidth, useNativeDriver: true, stiffness: 285, damping: 30, mass: 0.8,
    });
    animation.start();
    return () => animation.stop();
  }, [index, tabWidth, reduced, offset, left]);
  return (
    <View style={{ backgroundColor }}>
      <SectionTitle language={language} theme={{ ...theme, ink: color }} block={block} />
      <ScrollView horizontal showsHorizontalScrollIndicator={false} ref={scroller} testID="home-tabs"
        keyboardShouldPersistTaps="handled" contentOffset={initialOffset.current}>
        {tabs.map(tab => (
          <Pressable key={tab.id} accessibilityRole="button" testID={'home-tab-' + tab.id}
            accessibilityState={{ selected: tab.id === selected.id }} accessibilityLabel={tab[language]}
            accessibilityLanguage={language} onPress={() => pick(tab.id)}
            style={({ pressed }) => [s.tab, { width: tabWidth }, pressed && s.pressed]}>
            <TabImage tab={tab} iconOnly radius={theme.radius} color={color} width={24} height={24} />
            <Text style={[s.tabText, { color }, tab === selected && s.bold]} adjustsFontSizeToFit numberOfLines={2}>
              {tab[language]}
            </Text>
          </Pressable>
        ))}
        <Animated.View pointerEvents="none" style={[s.indicator, { backgroundColor: color, width: tabWidth * 0.64,
          left: tabWidth * 0.18, transform: [{ translateX: offset }] }]} />
      </ScrollView>
    </View>
  );
}

function Search({ language, block, theme, query, input, sort, choose }: Control & {
  query: string; input: (text: string) => void; sort: HomeSort; choose: (sort: HomeSort) => void;
}) {
  const [open, setOpen] = useState(false);
  const en = language === 'en';
  const color = block.foreground || contrastColor(theme.tile);
  const field = { backgroundColor: theme.tile, borderRadius: theme.radius };
  const active = { backgroundColor: theme.accent };
  const onAccent = contrastColor(theme.accent);
  const placeholder = block[language].trim() || copy[language].search;
  return (
    <View style={[s.searchSection, { backgroundColor: block.background || theme.rail }]}>
      <View style={s.searchRow}>
        <View style={[s.field, field]}>
          <Icon name="search" color={color} size={22} />
          <TextInput testID="home-search" value={query} placeholder={placeholder} accessibilityLabel={placeholder}
            placeholderTextColor={color + 'B8'} keyboardAppearance={color === '#FFFFFF' ? 'dark' : 'light'}
            returnKeyType="search" autoCorrect={false} selectionColor={color}
            style={[s.input, { color, fontSize: font(block.size), textAlign: block.align }]}
            onChangeText={text => { setOpen(false); input(text); }} />
          {query.length > 0 && <Pressable testID="home-clear" accessibilityRole="button" style={s.clear}
            accessibilityLabel={en ? 'Clear' : 'நீக்கு'} onPress={() => input('')}>
            <Text allowFontScaling={false} style={[s.cross, { color }]}>×</Text>
          </Pressable>}
        </View>
        <Pressable testID="home-filters" accessibilityRole="button" accessibilityLabel={en ? 'Sort and filter' : 'வடிகட்டி'}
          accessibilityState={{ expanded: open, selected: sort !== 'default' }}
          onPress={() => { Keyboard.dismiss(); setOpen(value => !value); }}
          style={[s.filter, field, (open || sort !== 'default') && active]}>
          <Icon name="filter" color={open || sort !== 'default' ? onAccent : color} size={24} />
        </Pressable>
      </View>
      {open && <View style={s.options}>{(['offers', 'price', 'deals'] as const).map(key =>
        <Pressable key={key} testID={'home-sort-' + key} accessibilityRole="button"
          accessibilityState={{ selected: key === sort }} style={[s.option, field, key === sort && active]}
          onPress={() => { choose(key === sort ? 'default' : key); setOpen(false); }}>
          <Text style={[s.optionText, { color: key === sort ? onAccent : color }]}>{sorts[key][language]}</Text>
        </Pressable>)}</View>}
    </View>
  );
}

function DesignCatalog(props: DesignProps) {
  const { language, products, locked, allowSampleArt, quantities, favouriteIDs } = props;
  // Native layout revisions change only on publication. The host also changes its surface
  // revision on product, lock, account or language changes, but not on stepper taps.
  const layout = useMemo(() => {
    if (!isStoreDesign(props.homeLayout)) throw new Error('Invalid Home design');
    return props.homeLayout;
  }, [props.homeRevision ?? props.homeLayout]);
  const binding = useCatalogBinding(props);
  // Follow the published default until the customer explicitly chooses a different tab.
  const [selection, setSelection] = useState<string | null>(null);
  const tab = selection ?? layout.defaultTabId;
  const [query, setQuery] = useState('');
  const [sort, setSort] = useState<HomeSort>('default');
  const [expanded, setExpanded] = useState<string | null>(null);
  const [measured, setMeasured] = useState(0);
  const { width: deviceWidth, fontScale } = useWindowDimensions();
  const width = Math.min(measured || deviceWidth, 640);
  const list = useRef<FlatList<DesignRow>>(null);
  const reduced = useReducedMotion();
  const page = useMemo(() => designPage(layout, products, { tabId: tab, query, sort }, width, fontScale),
    [layout, props.revision, tab, query, sort, width, fontScale]);
  const saved = useMemo(() => favouriteIDs && new Set(favouriteIDs), [favouriteIDs]);
  const { theme, main, active, shortcuts, rows, pinned, hasSearch } = page;
  const { ink, canvas, tile, radius, accent } = theme;
  const tileInk = contrastColor(tile);
  const accentInk = contrastColor(accent);
  const section = { language, theme, width };
  const actions = { locked, allowSampleArt, details: binding.details };
  const top = rows[0];
  const pull = top?.kind === 'block' && top.block.kind !== 'banner' ?
    top.block.background || (top.block.kind === 'campaign' ? theme.rail : canvas) : canvas;
  const tint = contrastColor(pull);
  useEffect(() => {
    if (active.id !== tab || selection === main.id) setSelection(null);
    if (active.id !== tab || !hasSearch) { setQuery(''); setSort('default'); }
  }, [active.id, tab, hasSearch, selection, main.id]);

  function resetScroll() {
    list.current?.scrollToOffset({ offset: 0, animated: false });
  }
  function pick(id: string) {
    Keyboard.dismiss();
    setSelection(id === main.id ? null : id); setQuery(''); setSort('default'); setExpanded(null);
    resetScroll();
  }
  function control(block: Block) {
    if (block.kind === 'tabs') return <Rail {...section} block={block} tabs={layout.tabs}
      selected={active} pick={pick} reduced={reduced} />;
    return <Search {...section} key={active.id} block={block} query={query} sort={sort}
      input={text => { setQuery(text); resetScroll(); }} choose={order => { setSort(order); resetScroll(); }} />;
  }
  function content(block: Block, items: CatalogProduct[]) {
    switch (block.kind) {
      case 'search': case 'tabs': return control(block);
      case 'text': return <SectionTitle {...section} block={block} />;
      case 'spacer': return <View style={{ height: block.size }} />;
      case 'campaign': return <Campaign {...section} {...actions} block={block} hero={items[0]} shortcuts={shortcuts} pick={pick} />;
      case 'collections': return <Collections {...section} block={block} shortcuts={shortcuts} pick={pick} />;
      case 'banner': return <ImageBanner {...section} block={block} target={layout.tabs.find(t => t.id === block.target)} pick={pick} />;
      case 'shelf': return <Shelf {...section} {...actions} block={block} items={items} />;
      case 'grid': return <View testID="home-products"><SectionTitle {...section} block={block} /></View>;
    }
  }
  function renderRow({ item }: { item: DesignRow }) {
    if (item.kind === 'empty') return <Text accessibilityLiveRegion="polite" style={[s.empty, { color: ink }]}>
      {page.filtering ? copy[language].emptySearch : copy[language].emptyCatalog}
    </Text>;
    if (item.kind === 'results') return <View style={s.results}>
      <Text accessibilityRole="header" style={[s.resultLabel, { color: ink }]}>{language === 'en' ? 'Results' : 'முடிவுகள்'}</Text>
      <Pressable accessibilityRole="button" testID="home-view-all" style={s.link} onPress={() => pick(active.id)}>
        <Text style={[s.bold, { color: ink }]}>{language === 'en' ? 'View all' : 'அனைத்தும்'}</Text>
      </Pressable>
    </View>;
    // The banner paints its own rounded surface. Its surrounding inset belongs to the canvas.
    const backgroundColor = item.block?.kind === 'banner' ? canvas : item.block?.background || canvas;
    if (item.kind === 'block') return <View testID={'home-block-' + item.block.id} style={{ backgroundColor }}>
      {content(item.block, item.items)}
    </View>;
    const { cardWidth } = gridLayout(width, fontScale, item.columns);
    const appearance = { tile, ink: tileInk, accent, accentInk, radius, compact: cardWidth < 149 };
    return (
      <View style={[s.grid, { backgroundColor }, item.items.some(product => product.id === expanded) && s.expanded]}>
        {item.items.map(product =>
          <View key={product.id} style={{ width: cardWidth }}>
            <ProductCard product={product} appearance={appearance} language={language} locked={locked}
              allowSampleArt={allowSampleArt} onQuantityChange={binding.change} quantity={quantities[product.id] ?? 0}
              onDetails={binding.details} onFavourite={binding.favourite} isFavourite={saved?.has(product.id)}
              expanded={expanded === product.id} onTogglePack={id => setExpanded(old => old === id ? null : id)} />
          </View>)}
      </View>
    );
  }
  return (
    <View nativeID="ZooGetHomeCatalog" testID="home-catalog" style={[s.viewport, { backgroundColor: canvas }]}
      onLayout={event => setMeasured(event.nativeEvent.layout.width)}>
      <View testID="home-design-v2" style={[s.inner, { width }]}>
        {page.back && <Pressable testID="home-back" style={[s.link, { backgroundColor: theme.rail }]}
          accessibilityRole="button" onPress={() => pick(main.id)}>
          <Text style={[s.bold, { color: contrastColor(theme.rail) }]}>‹ {main[language]}</Text>
        </Pressable>}
        {pinned.map(block => <View key={block.id} testID={'home-block-' + block.id}>{control(block)}</View>)}
        <FlatList ref={list} data={rows} renderItem={renderRow} keyExtractor={item => item.key} testID="home-store"
          contentInsetAdjustmentBehavior="never" keyboardShouldPersistTaps="handled" keyboardDismissMode="on-drag"
          style={[s.inner, { backgroundColor: pull }]} contentContainerStyle={[s.content, { backgroundColor: canvas }]}
          initialNumToRender={7} windowSize={7} maxToRenderPerBatch={5} alwaysBounceVertical
          refreshControl={binding.refresh && <RefreshControl refreshing={props.homeRefreshing === true}
            enabled={!locked} tintColor={tint} colors={[tint]} progressBackgroundColor={pull} onRefresh={binding.refresh} />} />
      </View>
    </View>
  );
}

export const DesignBoundary = withCatalogBoundary(DesignCatalog);

const s = StyleSheet.create({
  viewport: { flex: 1, alignItems: 'center' },
  inner: { flex: 1 },
  content: { flexGrow: 1, paddingBottom: 108 },
  pressed: { opacity: 0.8, transform: [{ scale: 0.96 }] },
  tab: { minHeight: 60, gap: 4, paddingHorizontal: 4, paddingVertical: 8, alignItems: 'center', justifyContent: 'center' },
  tabText: { fontSize: 13, fontWeight: '600', textAlign: 'center' },
  indicator: { position: 'absolute', bottom: 0, height: 3, borderRadius: 3 },
  bold: { fontWeight: '800' },
  searchSection: { paddingHorizontal: 12, paddingVertical: 4 },
  searchRow: { flexDirection: 'row', alignItems: 'center', gap: 9 },
  field: { flex: 1, minHeight: 46, flexDirection: 'row', alignItems: 'center', paddingHorizontal: 13, gap: 8 },
  input: { flex: 1, minHeight: 44, padding: 0, fontWeight: '500' },
  clear: { width: 44, height: 44, marginRight: -10, alignItems: 'center', justifyContent: 'center' },
  cross: { fontSize: 25 },
  filter: { width: 46, height: 46, alignItems: 'center', justifyContent: 'center' },
  options: { flexDirection: 'row', justifyContent: 'center', gap: 6, paddingTop: 6, flexWrap: 'wrap' },
  option: { minHeight: 44, paddingHorizontal: 11, alignItems: 'center', justifyContent: 'center' },
  optionText: { fontSize: 13, fontWeight: '700' },
  results: { flexDirection: 'row', alignItems: 'center', justifyContent: 'space-between', padding: 6 },
  resultLabel: { fontSize: 18, fontWeight: '800', paddingHorizontal: 6 },
  link: { minHeight: 44, paddingHorizontal: 12, justifyContent: 'center' },
  empty: { padding: 16, fontSize: 15 },
  grid: { flexDirection: 'row', gap: 10, paddingHorizontal: 12, paddingBottom: 10 },
  expanded: { alignItems: 'flex-start' },
});
