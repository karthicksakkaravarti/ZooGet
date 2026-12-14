import type { Session } from '@supabase/supabase-js';
import { type CatalogProduct, type DeliveryAddress, type Language, catalogPackCopy, filterCatalogProducts, formatPrice, lotDateCopy, pilotCheckoutQuoteCopy, sampleCatalog } from '@zooget/core';
import * as Location from 'expo-location';
import { Location as AndroidLocation, LocationProfile } from 'expo-location/next';
import { StatusBar } from 'expo-status-bar';
import { type ReactNode, useCallback, useEffect, useState } from 'react';
import {
  ActivityIndicator,
  AppState,
  Image,
  Linking,
  Platform,
  Pressable,
  ScrollView,
  StyleSheet,
  Text,
  TextInput,
  View,
  useWindowDimensions,
} from 'react-native';
import { SafeAreaProvider, SafeAreaView } from 'react-native-safe-area-context';

import { AccountSheet, CustomerSignIn, type AccountDeletionAction } from './AccountSheet';
import { BasketSheet } from './BasketSheet';
import { OrdersSheet } from './OrdersSheet';
import { copy } from './copy';
import { checkoutCopy } from './checkoutCopy';
import { hasConfirmedCustomerPhone, openPilotAccountDeletionPage, stagingDeletionOwner } from './customerAuth';
import { useCustomerSession } from './customerSession';
import { removePurchasedItems, type PendingTestPayment } from './paymentJournal';
import { services } from './services';
import { colors, common } from './theme';
import { type VerifiedLocation, useBasketReservation } from './useBasketReservation';
import { usePilotCheckoutQuote } from './usePilotCheckoutQuote';
import { usePilotPayment } from './usePilotPayment';
import { useStagingPayment } from './useStagingPayment';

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

function hasPreciseLocation(permission: Location.LocationPermissionResponse) {
  if (!permission.granted) return false;
  if (Platform.OS === 'android') return permission.android?.accuracy === 'fine';
  if (Platform.OS === 'ios') return permission.ios?.accuracy === 'full';
  return false;
}

async function checkCoordinates(verifiedAddress: boolean): Promise<VerifiedLocation> {
  if (verifiedAddress && Platform.OS === 'android') {
    if (!AndroidLocation.hasLocationServicesEnabled()) throw new Error('Location services are off');
    const position = await AndroidLocation.getPosition({ maxCachedAge: 0, timeout: 12, profile: LocationProfile.OTHER_NAVIGATION });
    // The Android provider may return a last known fix after timing out.
    if (!position || Date.now() - position.timestamp > 15_000) throw new Error('A current drop-off position is unavailable');
    return position.coordinates;
  }
  const { coords } = await Location.getCurrentPositionAsync({ accuracy: Location.Accuracy.High });
  return coords;
}

type StorefrontProps = {
  language: Language;
  session: Session | null;
  onChangeLanguage: () => void;
  accountDeletion?: AccountDeletionAction;
  accountRecovery: ReactNode;
};

function Storefront({ language, session, onChangeLanguage, accountDeletion, accountRecovery }: StorefrontProps) {
  const [category, setCategory] = useState<Category>('all');
  const [search, setSearch] = useState('');
  const [expandedPackProduct, setExpandedPackProduct] = useState<string | null>(null);
  const [location, setLocation] = useState<LocationStatus>('idle');
  const [verifiedLocation, setVerifiedLocation] = useState<VerifiedLocation | null>(null);
  const [deliveryAddress, setDeliveryAddress] = useState<DeliveryAddress | null>(null);
  const [catalog, setCatalog] = useState(initialCatalog);
  const [loadAttempt, setLoadAttempt] = useState(0);
  const [basket, setBasket] = useState<Record<string, number>>({});
  const [basketOpen, setBasketOpen] = useState(false);
  const [accountOpen, setAccountOpen] = useState(false);
  const [ordersOwner, setOrdersOwner] = useState<string | null>(null);
  const addressEnabled = services.kind === 'connected' && services.deliveryAddressEnabled;
  const pilotQuoteEnabled = services.kind === 'connected' && services.pilotCheckoutQuoteEnabled;

  const { width, fontScale } = useWindowDimensions();
  const singleColumn = width < 350 || fontScale > 1.35;
  const t = copy[language];
  const packCopy = catalogPackCopy[language];
  const dates = lotDateCopy[language];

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
    if (!addressEnabled || !verifiedLocation) return;
    let active = true;
    const listener = AppState.addEventListener('change', (state) => {
      if (state !== 'active') return;
      Location.getForegroundPermissionsAsync().then((permission) => {
        if (!active || hasPreciseLocation(permission)) return;
        setVerifiedLocation(null);
        setDeliveryAddress(null);
        setLocation('locationPermission');
      }).catch(() => undefined);
    });
    return () => {
      active = false;
      listener.remove();
    };
  }, [addressEnabled, verifiedLocation]);

  const products = catalog.status === 'ready' ? catalog.products : [];
  const visibleProducts = filterCatalogProducts(products, { category, search, includePackSize: true });
  const basketLines = products.flatMap((product) => {
    const quantity = basket[product.id] ?? 0;
    return quantity ? [{ product, quantity }] : [];
  });
  const subtotal = basketLines.reduce((total, line) => total + line.quantity * line.product.pricePaise, 0);
  const checkout = useBasketReservation(
    session,
    verifiedLocation,
    basketLines.map(({ product, quantity }) => ({ productId: product.id, quantity })),
    deliveryAddress,
  );
  const checkoutQuote = usePilotCheckoutQuote(session, checkout.state.kind === 'held' ? checkout.state.reservation : null);
  const restoreBasket = useCallback((quantities: PendingTestPayment['quantities']) => setBasket(quantities), []);
  function settlePayment(attempt: Pick<PendingTestPayment, 'id' | 'quantities'>, confirmed: boolean) {
    checkout.complete(attempt.id);
    if (confirmed) {
      setBasket((current) => removePurchasedItems(current, attempt.quantities));
      setLoadAttempt((version) => version + 1);
    }
  }
  const held = checkout.state.kind === 'held' ? checkout.reservation : null;
  const quoteState = checkoutQuote?.state;
  const acceptedQuote = quoteState?.kind === 'ready' && quoteState.quote.acceptedAt !== null ? quoteState.quote : null;
  const pilotPayment = usePilotPayment(session, held, acceptedQuote, language, restoreBasket, settlePayment);
  const stagingPayment = useStagingPayment(
    session,
    held,
    language,
    restoreBasket,
    settlePayment,
  );
  const payment = pilotPayment.configured ? pilotPayment : stagingPayment;
  const locked = checkout.locked || payment.locked;
  const itemCount = (payment.pending ? Object.values(payment.pending.quantities) :
    (checkout.reservation?.items ?? basketLines).map(({ quantity }) => quantity))
    .reduce((total, quantity) => total + quantity, 0);

  async function checkLocation() {
    if (location === 'checking' || locked) return;
    if (services.kind === 'preview') {
      setLocation('locationPreview');
      return;
    }
    if (services.kind !== 'connected') return;

    setVerifiedLocation(null);
    setDeliveryAddress(null);
    setLocation('checking');
    try {
      const permission = await Location.requestForegroundPermissionsAsync();
      if (!permission.granted || (addressEnabled && !hasPreciseLocation(permission))) {
        setLocation('locationPermission');
        return;
      }
      const { latitude, longitude } = await checkCoordinates(addressEnabled);
      const inside = await services.storefront.checkServiceability(latitude, longitude);
      if (inside) setVerifiedLocation({ latitude, longitude });
      setLocation(inside ? 'locationIn' : 'locationOut');
    } catch {
      setLocation('locationError');
    }
  }

  function changeQuantity(id: string, change: number) {
    if (locked) return;
    payment.resetResult();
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
      return <ActivityIndicator accessibilityLabel={t.loading} color={colors.ink} />;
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
          const label = language === 'ta' ? product.labelTa : product.labelEn;
          const expanded = expandedPackProduct === product.id;
          return (
            <View key={product.id} style={[styles.card, singleColumn && styles.fullWidthCard]}>
              <Text style={styles.categoryText}>{t.category[product.category]}</Text>
              <View style={styles.productDetails}>
                <Text style={styles.productName}>{name}</Text>
                <Text style={common.muted}>{product.packSize}</Text>
              </View>
              {(product.printedExpiry || product.printedBestBefore) && (
                <View style={styles.lotDates}>
                  {product.expiryKind && product.printedExpiry && (
                    <Text style={styles.lotDate} accessibilityLanguage={language}>
                      <Text style={styles.lotDateLabel}>{dates[product.expiryKind]}</Text> {product.printedExpiry}
                    </Text>
                  )}
                  {product.printedBestBefore && (
                    <Text style={styles.lotDate} accessibilityLanguage={language}>
                      <Text style={styles.lotDateLabel}>{dates.bestBefore}</Text> {product.printedBestBefore}
                    </Text>
                  )}
                </View>
              )}
              <View>
                <Text style={styles.price}>{formatPrice(product.pricePaise, language)}</Text>
                {product.printedMrpPaise !== undefined && (
                  <Text style={styles.printedMrp}>{packCopy.printedMrp} {formatPrice(product.printedMrpPaise, language)}</Text>
                )}
              </View>
              {label && (
                <View>
                  <Pressable
                    accessibilityRole="button"
                    accessibilityLabel={packCopy.detailsFor(name)}
                    accessibilityState={{ expanded }}
                    onPress={() => setExpandedPackProduct(current => current === product.id ? null : product.id)}
                    style={common.quietButton}
                  >
                    <Text style={styles.packDetailsButton}>{packCopy.details}</Text>
                  </Pressable>
                  {expanded && <Text accessibilityLanguage={language} style={common.muted}>{label}</Text>}
                </View>
              )}
              <Pressable
                accessibilityRole="button"
                accessibilityLabel={`${t.add} ${name}`}
                disabled={quantity === 99 || locked}
                onPress={() => changeQuantity(product.id, 1)}
                style={[common.button, styles.addButton, (quantity === 99 || locked) && common.disabled]}
              >
                <Text style={common.buttonText}>{quantity ? `${t.add} (${quantity})` : t.add}</Text>
              </Pressable>
            </View>
          );
        })}
      </View>
    );
  }

  if (accountRecovery) return accountRecovery;

  return (
    <SafeAreaView style={styles.screen}>
      <StatusBar style="dark" />
      <ScrollView contentContainerStyle={styles.content} keyboardShouldPersistTaps="handled">
        <View style={styles.topbar}>
          <View accessible accessibilityRole="header" accessibilityLabel="ZooGet" style={styles.brand}>
            <Image source={require('../assets/zooget-mark.png')} style={styles.brandMark} />
            <Image source={require('../assets/zooget-wordmark.png')} style={styles.wordmark} />
          </View>
          <View style={styles.headerActions}>
            {services.kind === 'connected' && session && (
              <Pressable
                accessibilityRole="button"
                onPress={() => setOrdersOwner(session.user.id)}
                style={styles.headerButton}
              >
                <Text style={common.quietButtonText}>{t.orders}</Text>
              </Pressable>
            )}
            {services.kind === 'connected' && (
              <Pressable
                accessibilityRole="button"
                disabled={checkout.locked || payment.working}
                onPress={() => setAccountOpen(true)}
                style={[styles.headerButton, (checkout.locked || payment.working) && common.disabled]}
              >
                <Text style={common.quietButtonText}>{t.account}</Text>
              </Pressable>
            )}
            <Pressable
              accessibilityRole="button"
              accessibilityLabel={language === 'en' ? 'தமிழ்' : 'English'}
              onPress={onChangeLanguage}
              style={[styles.headerButton, styles.languageButton]}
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
              disabled={location === 'checking' || locked}
              onPress={checkLocation}
              style={[styles.locationButton, (location === 'checking' || locked) && common.disabled]}
            >
              <Text style={styles.locationButtonText}>{location === 'checking' ? t.checking : t.checkLocation}</Text>
            </Pressable>
          )}
          {location !== 'idle' && location !== 'checking' && (
            <Text accessibilityLiveRegion="polite" style={styles.heroCopy}>
              {location === 'locationPermission' && addressEnabled ? checkoutCopy[language].preciseLocation : t[location]}
            </Text>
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
        <Text style={[common.muted, styles.basketNotice]}>
          {pilotQuoteEnabled ? pilotCheckoutQuoteCopy[language][pilotPayment.configured ? 'title' : 'unavailable'] :
            payment.configured ? checkoutCopy[language].testMode : t.orderingPaused}
        </Text>
        <Pressable
          accessibilityRole="button"
          onPress={() => setBasketOpen(true)}
          style={[common.button, styles.basketButton]}
        >
          <Text style={common.buttonText}>{t.basket} ({itemCount})</Text>
        </Pressable>
      </View>

      <BasketSheet
        language={language}
        visible={basketOpen}
        lines={basketLines}
        subtotal={subtotal}
        signedIn={Boolean(session)}
        checkout={checkout}
        checkoutQuote={checkoutQuote}
        payment={stagingPayment}
        pilotPayment={pilotPayment}
        addressEnabled={addressEnabled}
        address={deliveryAddress}
        locationReady={Boolean(verifiedLocation)}
        checkingLocation={location === 'checking'}
        locationMessage={location === 'locationPermission' ? checkoutCopy[language].preciseLocation :
          location === 'locationOut' || location === 'locationError' ? t[location] : undefined}
        onCheckLocation={checkLocation}
        onEditAddress={() => setDeliveryAddress(null)}
        onConfirmAddress={setDeliveryAddress}
        onClose={() => setBasketOpen(false)}
        onRemove={(id) => changeQuantity(id, -1)}
        onOpenOrders={() => {
          setBasketOpen(false);
          if (session) setOrdersOwner(session.user.id);
        }}
      />

      {session && session.user.id === ordersOwner && (
        <OrdersSheet
          key={session.user.id}
          language={language}
          accessToken={session.access_token}
          onClose={() => setOrdersOwner(null)}
        />
      )}

      {accountOpen && session && services.kind === 'connected' && (
        <AccountSheet
          auth={services.auth}
          language={language}
          signedInAs={session.user.email || session.user.phone || t.account}
          onClose={() => setAccountOpen(false)}
          accountDeletion={accountDeletion}
        />
      )}
    </SafeAreaView>
  );
}

function CustomerApp() {
  const [language, setLanguage] = useState<Language>('en');
  const connected = services.kind === 'connected' ? services : null;
  const canRehearseDeletion = connected?.stagingAccountDeletionEnabled ?? false;
  const { session, retainedSession, restoring, deletionRecovery, openDeletion, retryDeletion } = useCustomerSession(
    connected?.auth ?? null, connected?.stagingEmailSignIn ?? false, canRehearseDeletion,
  );
  const deletionOwner = canRehearseDeletion ? stagingDeletionOwner(session) : null;
  const deletionCopy = copy[language].accountDeletion;
  const accountRecovery = deletionRecovery && (
    <SafeAreaView style={[styles.screen, styles.restoring]}>
      <View style={styles.recoveryContent}>
        {deletionRecovery === 'checking'
          ? <ActivityIndicator color={colors.ink} accessibilityLabel={deletionCopy.checking} />
          : <>
              <Text style={common.body} accessibilityRole={deletionRecovery === 'retry' ? 'alert' : undefined}>
                {deletionCopy[deletionRecovery]}
              </Text>
              <Pressable accessibilityRole="button" onPress={retryDeletion} style={common.button}>
                <Text style={common.buttonText}>{deletionCopy.check}</Text>
              </Pressable>
            </>}
      </View>
    </SafeAreaView>
  );
  const storefrontSession = deletionRecovery ? retainedSession : session;
  const changeLanguage = () => setLanguage((current) => current === 'en' ? 'ta' : 'en');
  if (accountRecovery && !storefrontSession) return accountRecovery;
  if (connected && restoring) {
    return <SafeAreaView style={[styles.screen, styles.restoring]}>
      <ActivityIndicator color={colors.ink} accessibilityLabel={copy[language].pending} />
    </SafeAreaView>;
  }
  if (connected && !storefrontSession) {
    return <CustomerSignIn auth={connected.auth} language={language} stagingEmail={connected.stagingEmailSignIn}
      onChangeLanguage={changeLanguage} />;
  }
  const pilotDeletionPage = connected?.pilotDeletionPage;
  let accountDeletion: AccountDeletionAction | undefined;
  if (deletionOwner) {
    accountDeletion = { kind: 'staging', open: () => openDeletion(deletionOwner, language) };
  } else if (pilotDeletionPage && hasConfirmedCustomerPhone(session)) {
    accountDeletion = {
      kind: 'pilot', open: () => openPilotAccountDeletionPage(session, pilotDeletionPage, language, (url) => Linking.openURL(url)),
    };
  }
  return <Storefront key={storefrontSession?.user.id ?? services.kind} language={language} session={storefrontSession}
    onChangeLanguage={changeLanguage} accountRecovery={accountRecovery} accountDeletion={accountDeletion} />;
}

export default function App() {
  return <SafeAreaProvider><CustomerApp /></SafeAreaProvider>;
}

const styles = StyleSheet.create({
  screen: { flex: 1, backgroundColor: colors.background },
  restoring: { justifyContent: 'center', alignItems: 'center' },
  recoveryContent: { gap: 16, maxWidth: 420, padding: 24 },
  content: { width: '100%', maxWidth: 680, alignSelf: 'center', padding: 18, gap: 23 },
  topbar: { flexDirection: 'row', alignItems: 'center', justifyContent: 'space-between', flexWrap: 'wrap', gap: 6 },
  brand: { flexDirection: 'row', alignItems: 'center', gap: 7 },
  brandMark: { width: 28, height: 36, resizeMode: 'contain' },
  wordmark: { width: 110, height: 30, resizeMode: 'contain' },
  headerActions: { flexDirection: 'row', flexWrap: 'wrap', justifyContent: 'flex-end', gap: 4 },
  headerButton: { minHeight: 44, justifyContent: 'center', paddingHorizontal: 10 },
  languageButton: { borderRadius: 12, backgroundColor: colors.pale },
  hero: { backgroundColor: colors.ink, padding: 22, borderRadius: 20, gap: 12 },
  heroLocation: { color: colors.accent, fontSize: 14, fontWeight: '700' },
  heroTitle: { color: colors.background, fontSize: 30, lineHeight: 38, fontWeight: '800' },
  heroCopy: { color: colors.background, fontSize: 15, lineHeight: 22 },
  locationButton: {
    minHeight: 44,
    borderRadius: 12,
    alignSelf: 'flex-start',
    justifyContent: 'center',
    paddingHorizontal: 12,
    paddingVertical: 8,
    backgroundColor: colors.accent,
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
  selectedChip: { borderColor: colors.ink, backgroundColor: colors.ink },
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
  categoryText: { color: colors.muted, fontSize: 12, fontWeight: '700' },
  productDetails: { flex: 1, gap: 2 },
  productName: { color: colors.ink, fontSize: 16, fontWeight: '700' },
  price: { color: colors.ink, fontSize: 16, fontWeight: '800' },
  printedMrp: { color: colors.muted, fontSize: 13, lineHeight: 18 },
  lotDates: { rowGap: 3 },
  lotDate: { color: colors.ink, fontSize: 13, lineHeight: 18 },
  lotDateLabel: { fontWeight: '700' },
  packDetailsButton: { color: colors.ink, fontSize: 14, fontWeight: '700', textDecorationLine: 'underline' },
  addButton: { backgroundColor: colors.pale },
  catalogError: { alignItems: 'flex-start' },
  basketBar: {
    width: '100%',
    maxWidth: 680,
    alignSelf: 'center',
    flexDirection: 'row',
    alignItems: 'center',
    flexWrap: 'wrap',
    paddingHorizontal: 18,
    paddingVertical: 8,
    borderTopWidth: 1,
    borderTopColor: colors.border,
    gap: 10,
  },
  basketNotice: { flexGrow: 1, flexShrink: 1, flexBasis: 160 },
  basketButton: { minWidth: 112 },
});
