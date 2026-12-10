import { type CatalogProduct, type Language, formatPrice, sampleCatalog } from '@zooget/core';
import * as Location from 'expo-location';
import { StatusBar } from 'expo-status-bar';
import { useEffect, useState } from 'react';
import {
  ActivityIndicator,
  AppState,
  Modal,
  Pressable,
  ScrollView,
  StyleSheet,
  Text,
  TextInput,
  View,
  useWindowDimensions,
} from 'react-native';
import { SafeAreaProvider, SafeAreaView } from 'react-native-safe-area-context';

import { AccountSheet } from './AccountSheet';
import { copy } from './copy';
import { services } from './services';
import { colors, common } from './theme';

const categories = ['all', 'pantry', 'produce', 'household'] as const;
type Category = (typeof categories)[number];
type Catalog =
  | { status: 'loading' | 'error' | 'unavailable' }
  | { status: 'ready'; products: readonly CatalogProduct[] };
type LocationStatus =
  | 'idle'
  | 'checking'
  | 'locationPreview'
  | 'locationPermission'
  | 'locationIn'
  | 'locationOut'
  | 'locationError';

function productName(product: CatalogProduct, language: Language) {
  return language === 'ta' ? product.nameTa : product.nameEn;
}

function initialCatalog(): Catalog {
  if (services.kind === 'preview') return { status: 'ready', products: sampleCatalog };
  return { status: services.kind === 'connected' ? 'loading' : 'unavailable' };
}

function Storefront() {
  const [language, setLanguage] = useState<Language>('en');
  const [category, setCategory] = useState<Category>('all');
  const [search, setSearch] = useState('');
  const [location, setLocation] = useState<LocationStatus>('idle');
  const [catalog, setCatalog] = useState(initialCatalog);
  const [loadAttempt, setLoadAttempt] = useState(0);
  const [basket, setBasket] = useState<Record<string, number>>({});
  const [basketOpen, setBasketOpen] = useState(false);
  const [accountOpen, setAccountOpen] = useState(false);
  const [signedPhone, setSignedPhone] = useState<string | null>(null);

  const { width, fontScale } = useWindowDimensions();
  const singleColumn = width < 350 || fontScale > 1.35;
  const t = copy[language];

  useEffect(() => {
    if (services.kind !== 'connected') return;

    let active = true;
    services.storefront.getCatalog().then(
      (products) => active && setCatalog({ status: 'ready', products }),
      () => active && setCatalog({ status: 'error' }),
    );
    return () => { active = false; };
  }, [loadAttempt]);

  useEffect(() => {
    if (services.kind !== 'connected') return;

    const { auth } = services;
    const { data: { subscription } } = auth.onAuthStateChange((_event, session) => {
      setSignedPhone(session?.user.phone ?? null);
    });
    const listener = AppState.addEventListener('change', (state) => {
      if (state === 'active') {
        void auth.startAutoRefresh();
      } else {
        void auth.stopAutoRefresh();
      }
    });
    return () => {
      subscription.unsubscribe();
      listener.remove();
      void auth.stopAutoRefresh();
    };
  }, []);

  const products = catalog.status === 'ready' ? catalog.products : [];
  const query = search.trim().toLocaleLowerCase();
  const visibleProducts = products.filter((product) => {
    const matchesCategory = category === 'all' || product.category === category;
    const matchesSearch = [product.nameEn, product.nameTa, product.packSize].some(
      (label) => label.toLocaleLowerCase().includes(query),
    );
    return matchesCategory && matchesSearch;
  });
  const basketLines = products.flatMap((product) => {
    const quantity = basket[product.id] ?? 0;
    return quantity ? [{ product, quantity }] : [];
  });
  const itemCount = basketLines.reduce((total, line) => total + line.quantity, 0);
  const subtotal = basketLines.reduce((total, line) => total + line.quantity * line.product.pricePaise, 0);

  async function checkLocation() {
    if (location === 'checking') return;
    if (services.kind === 'preview') {
      setLocation('locationPreview');
      return;
    }
    if (services.kind !== 'connected') return;

    setLocation('checking');
    try {
      const permission = await Location.requestForegroundPermissionsAsync();
      if (!permission.granted) {
        setLocation('locationPermission');
        return;
      }
      const { coords } = await Location.getCurrentPositionAsync({ accuracy: Location.Accuracy.High });
      const inside = await services.storefront.checkServiceability(coords.latitude, coords.longitude);
      setLocation(inside ? 'locationIn' : 'locationOut');
    } catch {
      setLocation('locationError');
    }
  }

  function changeQuantity(id: string, change: number) {
    setBasket((current) => {
      const quantity = Math.max(0, Math.min(99, (current[id] ?? 0) + change));
      if (!quantity) {
        const next = { ...current };
        delete next[id];
        return next;
      }
      return { ...current, [id]: quantity };
    });
  }

  function renderCatalog() {
    if (catalog.status === 'loading') {
      return <ActivityIndicator accessibilityLabel={t.loading} color={colors.accent} />;
    }
    if (catalog.status === 'unavailable') return <Text style={common.error}>{t.notConfigured}</Text>;
    if (catalog.status === 'error') {
      return (
        <View style={styles.catalogError}>
          <Text accessibilityRole="alert" style={common.error}>{t.loadError}</Text>
          <Pressable
            accessibilityRole="button"
            onPress={() => {
              setCatalog({ status: 'loading' });
              setLoadAttempt((attempt) => attempt + 1);
            }}
            style={common.quietButton}
          >
            <Text style={common.quietButtonText}>{t.tryAgain}</Text>
          </Pressable>
        </View>
      );
    }
    if (!products.length) return <Text style={common.muted}>{t.emptyCatalog}</Text>;
    if (!visibleProducts.length) return <Text style={common.muted}>{t.emptySearch}</Text>;

    return (
      <View style={styles.grid}>
        {visibleProducts.map((product) => {
          const name = productName(product, language);
          const quantity = basket[product.id] ?? 0;
          return (
            <View key={product.id} style={[styles.card, singleColumn && styles.fullWidthCard]}>
              <Text style={styles.categoryText}>{t.category[product.category]}</Text>
              <View style={styles.productDetails}>
                <Text style={styles.productName}>{name}</Text>
                <Text style={common.muted}>{product.packSize}</Text>
              </View>
              <Text style={styles.price}>{formatPrice(product.pricePaise, language)}</Text>
              <Pressable
                accessibilityRole="button"
                accessibilityLabel={`${t.add} ${name}`}
                disabled={quantity === 99}
                onPress={() => changeQuantity(product.id, 1)}
                style={[common.button, quantity === 99 && common.disabled]}
              >
                <Text style={common.buttonText}>{quantity ? `${t.add} (${quantity})` : t.add}</Text>
              </Pressable>
            </View>
          );
        })}
      </View>
    );
  }

  return (
    <SafeAreaView style={styles.screen}>
      <StatusBar style="dark" />
      <ScrollView contentContainerStyle={styles.content} keyboardShouldPersistTaps="handled">
        <View style={styles.topbar}>
          <Text accessibilityRole="header" style={styles.brand}>ZooGet</Text>
          <View style={styles.headerActions}>
            {services.kind === 'connected' && (
              <Pressable accessibilityRole="button" onPress={() => setAccountOpen(true)} style={styles.headerButton}>
                <Text style={common.quietButtonText}>{signedPhone ? t.account : t.signIn}</Text>
              </Pressable>
            )}
            <Pressable
              accessibilityRole="button"
              accessibilityLabel={language === 'en' ? 'தமிழ்' : 'English'}
              onPress={() => setLanguage(language === 'en' ? 'ta' : 'en')}
              style={styles.headerButton}
            >
              <Text style={common.quietButtonText}>{language === 'en' ? 'தமிழ்' : 'English'}</Text>
            </Pressable>
          </View>
        </View>

        <View style={styles.hero}>
          <Text style={styles.heroLocation}>{t.location}</Text>
          <Text accessibilityRole="header" style={styles.heroTitle}>{t.title}</Text>
          <Text style={styles.heroCopy}>{t.subtitle}</Text>
          {services.kind !== 'unavailable' && (
            <Pressable
              accessibilityRole="button"
              accessibilityState={{ busy: location === 'checking' }}
              disabled={location === 'checking'}
              onPress={checkLocation}
              style={[styles.locationButton, location === 'checking' && common.disabled]}
            >
              <Text style={styles.locationButtonText}>{location === 'checking' ? t.checking : t.checkLocation}</Text>
            </Pressable>
          )}
          {location !== 'idle' && location !== 'checking' && (
            <Text accessibilityLiveRegion="polite" style={styles.heroCopy}>{t[location]}</Text>
          )}
        </View>

        <View style={styles.catalogSection}>
          <View style={styles.catalogHeading}>
            <Text accessibilityRole="header" style={common.title}>{t.shop}</Text>
            {services.kind === 'preview' && <Text style={common.muted}>{t.preview}</Text>}
          </View>
          <TextInput
            accessibilityLabel={t.search}
            autoCorrect={false}
            onChangeText={setSearch}
            placeholder={t.search}
            placeholderTextColor={colors.muted}
            returnKeyType="search"
            style={common.input}
            value={search}
          />
          <View style={styles.categories}>
            {categories.map((option) => {
              const selected = category === option;
              return (
                <Pressable
                  key={option}
                  accessibilityRole="button"
                  accessibilityState={{ selected }}
                  onPress={() => setCategory(option)}
                  style={[styles.chip, selected && styles.selectedChip]}
                >
                  <Text style={[styles.chipText, selected && styles.selectedChipText]}>
                    {option === 'all' ? t.all : t.category[option]}
                  </Text>
                </Pressable>
              );
            })}
          </View>
          {renderCatalog()}
        </View>
      </ScrollView>

      <View style={styles.basketBar}>
        <Text style={common.muted}>{t.orderingPaused}</Text>
        <Pressable
          accessibilityRole="button"
          onPress={() => setBasketOpen(true)}
          style={common.button}
        >
          <Text style={common.buttonText}>{t.basket} ({itemCount})</Text>
        </Pressable>
      </View>

      <Modal
        animationType="slide"
        presentationStyle="pageSheet"
        visible={basketOpen}
        onRequestClose={() => setBasketOpen(false)}
      >
        <SafeAreaView style={common.sheetBackground}>
          <ScrollView contentContainerStyle={common.sheetContent}>
            <View style={common.sheetHeader}>
              <Text accessibilityRole="header" style={common.title}>{t.basket}</Text>
              <Pressable accessibilityRole="button" onPress={() => setBasketOpen(false)} style={common.quietButton}>
                <Text style={common.quietButtonText}>{t.close}</Text>
              </Pressable>
            </View>

            {!basketLines.length && <Text style={common.body}>{t.emptyBasket}</Text>}
            {basketLines.map(({ product, quantity }) => {
              const name = productName(product, language);
              return (
                <View key={product.id} style={styles.basketLine}>
                  <View style={styles.productDetails}>
                    <Text style={styles.productName}>{name}</Text>
                    <Text style={common.muted}>{product.packSize} × {quantity}</Text>
                    <Text style={styles.price}>{formatPrice(product.pricePaise * quantity, language)}</Text>
                  </View>
                  <Pressable
                    accessibilityRole="button"
                    accessibilityLabel={`${t.remove} ${name}`}
                    onPress={() => changeQuantity(product.id, -1)}
                    style={common.quietButton}
                  >
                    <Text style={common.quietButtonText}>{t.remove}</Text>
                  </Pressable>
                </View>
              );
            })}
            {basketLines.length > 0 && (
              <View style={styles.subtotal}>
                <Text style={common.body}>{t.subtotal}</Text>
                <Text style={styles.price}>{formatPrice(subtotal, language)}</Text>
              </View>
            )}
            <Text style={common.muted}>{t.orderingPaused}</Text>
          </ScrollView>
        </SafeAreaView>
      </Modal>

      {accountOpen && services.kind === 'connected' && (
        <AccountSheet
          auth={services.auth}
          language={language}
          signedPhone={signedPhone}
          onClose={() => setAccountOpen(false)}
        />
      )}
    </SafeAreaView>
  );
}

export default function App() {
  return <SafeAreaProvider><Storefront /></SafeAreaProvider>;
}

const styles = StyleSheet.create({
  screen: { flex: 1, backgroundColor: colors.background },
  content: { width: '100%', maxWidth: 680, alignSelf: 'center', padding: 18, gap: 23 },
  topbar: { flexDirection: 'row', alignItems: 'center', justifyContent: 'space-between', flexWrap: 'wrap', gap: 6 },
  brand: { color: colors.ink, fontSize: 27, fontWeight: '800', letterSpacing: -0.8 },
  headerActions: { flexDirection: 'row', flexWrap: 'wrap', justifyContent: 'flex-end', gap: 4 },
  headerButton: { minHeight: 44, justifyContent: 'center', paddingHorizontal: 8 },
  hero: { backgroundColor: colors.ink, padding: 22, borderRadius: 20, gap: 12 },
  heroLocation: { color: '#D3E8CA', fontSize: 14, fontWeight: '700' },
  heroTitle: { color: colors.surface, fontSize: 30, lineHeight: 38, fontWeight: '800' },
  heroCopy: { color: '#E3EDE2', fontSize: 15, lineHeight: 22 },
  locationButton: {
    minHeight: 44,
    borderRadius: 12,
    alignSelf: 'flex-start',
    justifyContent: 'center',
    paddingHorizontal: 12,
    paddingVertical: 8,
    backgroundColor: colors.pale,
  },
  locationButtonText: { color: colors.ink, fontSize: 14, fontWeight: '700' },
  catalogSection: { gap: 12 },
  catalogHeading: { gap: 2 },
  categories: { flexDirection: 'row', flexWrap: 'wrap', gap: 6 },
  chip: {
    minHeight: 44,
    justifyContent: 'center',
    borderRadius: 18,
    paddingHorizontal: 12,
    paddingVertical: 6,
    borderWidth: 1,
    borderColor: colors.border,
    backgroundColor: colors.surface,
  },
  selectedChip: { borderColor: colors.accent, backgroundColor: colors.accent },
  chipText: { color: colors.ink, fontSize: 14, fontWeight: '600' },
  selectedChipText: { color: colors.surface },
  grid: { flexDirection: 'row', flexWrap: 'wrap', justifyContent: 'space-between', gap: 8 },
  card: {
    width: '48%',
    gap: 8,
    padding: 12,
    backgroundColor: colors.surface,
    borderWidth: 1,
    borderColor: colors.border,
    borderRadius: 16,
  },
  fullWidthCard: { width: '100%' },
  categoryText: { color: colors.accent, fontSize: 12, fontWeight: '700' },
  productDetails: { flex: 1, gap: 2 },
  productName: { color: colors.ink, fontSize: 16, fontWeight: '700' },
  price: { color: colors.ink, fontSize: 16, fontWeight: '800' },
  catalogError: { alignItems: 'flex-start' },
  basketBar: {
    width: '100%',
    maxWidth: 680,
    alignSelf: 'center',
    paddingHorizontal: 18,
    paddingVertical: 8,
    borderTopWidth: 1,
    borderTopColor: colors.border,
    gap: 6,
  },
  basketLine: {
    flexDirection: 'row',
    borderBottomWidth: 1,
    borderBottomColor: colors.border,
    alignItems: 'center',
    paddingVertical: 10,
    gap: 12,
  },
  subtotal: { flexDirection: 'row', flexWrap: 'wrap', justifyContent: 'space-between', gap: 8 },
});
