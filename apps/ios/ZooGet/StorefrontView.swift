import SwiftUI

private enum StoreTab: Hashable { case home, categories, search, orders, account }

struct StorefrontView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    #if ZOOGET_WINTER_PREVIEW && DEBUG && targetEnvironment(simulator)
    @State private var tab = StoreTab.categories
    #else
    @State private var tab = StoreTab.home
    #endif
    @State private var ordersEntry = UUID()
    @State private var reviewProduct: Product?
    @State private var reorder: CustomerOrder?
    @State private var openBasketAfterReview = false
    @State private var favouritesPresented = false
    @AppStorage("zooget.language") private var language: Language = .english
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.scenePhase) private var scenePhase
    let model: StorefrontModel
    @State private var category: Category = .all
    @State private var search = ""
    @FocusState private var searchFocused: Bool
    @State private var basketPresented = false
    @State private var openOrdersAfterBasket = false
    @State private var deliveryAddressPresented = false
    @State private var outsideDeliveryArea = false
    @State private var packDetailsProduct: Product?
    #if ZOOGET_CATALOG_PILOT
    @State private var useNativeCatalog = false
    #endif
    #if ZOOGET_WINTER_CATALOG
    @State private var winterShown = true
    private var canPreviewWinter: Bool {
        guard case let .connected(client) = model.configuration else { return false }
        // The preview has its own in-memory basket. Only the shopping model owns a
        // reservation or a pending payment, so neither should hide the preview.
        return client.baseURL.absoluteString == "https://ylmsejecbgavymaqscjt.supabase.co" &&
            model.account?.activeSession != nil && !model.pilotPaymentConfigured
    }
    #endif

    private var labels: StorefrontCopy { language.copy }

    private var english: Bool { language == .english }
    private var favouritesTitle: String { english ? "Favourites" : "விருப்பமானவை" }
    private var categoriesTitle: String { english ? "Categories" : "வகைகள்" }
    private var showBasket: Bool {
        model.itemCount > 0 || model.checkoutLocked || !model.previousPilotPayments.isEmpty
    }

    var body: some View {
        TabView(selection: $tab) {
            home
                .tabItem { Label(english ? "Home" : "முகப்பு", systemImage: "house.fill") }
                .tag(StoreTab.home)
            #if !ZOOGET_HOME_LAYOUT
            categoryDestination
                .tabItem { Label(categoriesTitle, systemImage: "square.grid.2x2.fill") }
                .tag(StoreTab.categories)
            #endif
            searchPage
                .tabItem { Label(english ? "Search" : "தேடல்", systemImage: "magnifyingglass") }
                .tag(StoreTab.search)
            if let ordersSource {
                CustomerOrdersView(source: ordersSource, language: language, isTab: true,
                                   storefront: model, onBuyAgain: { reorder = $0 })
                    .id(ordersEntry)
                    .tabItem { Label(language.ordersTitle, systemImage: "shippingbox.fill") }
                    .tag(StoreTab.orders)
            }
            if let account = model.account, account.activeSession != nil {
                PhoneAccountView(
                    model: account, language: language, isTab: true,
                    onLanguageChange: { language = language.other },
                    onAddress: model.addressEnabled && model.canEditDeliveryAddress ? { deliveryAddressPresented = true } : nil,
                    onOrders: { tab = .orders },
                    onFavourites: { favouritesPresented = true }
                )
                .tabItem { Label(language.phoneAccountCopy.account, systemImage: "person.fill") }
                .tag(StoreTab.account)
            }
        }
        .tint(Brand.navy)
        .foregroundStyle(Brand.navy)
        #if ZOOGET_WINTER_CATALOG
        .onChange(of: tab) { previous, _ in
            // A Home shortcut opens its matching shop aisle for this visit only.
            if previous == .categories { winterShown = true }
        }
        #endif
        #if ZOOGET_HOME_LAYOUT
        .onChange(of: tab) { _, next in
            guard next == .home, scenePhase == .active, !model.isRefreshingCatalog else { return }
            Task { await model.loadCatalog() }
        }
        #endif
        .onChange(of: model.locationStatus, initial: true) { _, status in
            // Keep the current screen stable while the next pin is being checked.
            guard model.addressEnabled, status != .checking else { return }
            if status == .outside {
                outsideDeliveryArea = true
                if !basketPresented && !deliveryAddressPresented { tab = .home }
            } else {
                outsideDeliveryArea = false
            }
        }
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            async let catalog: Void = model.loadCatalog()
            await model.reconcileRazorpayPayment()
            if !deliveryAddressPresented, !basketPresented, model.locationStatus == nil,
               let saved = model.selectedDeliveryAddress {
                await model.validateDeliveryAddress(saved)
            }
            await catalog
        }
        .task(id: model.reservation?.id) {
            guard let reservation = model.reservation else { return }
            do {
                try await Task.sleep(for: .seconds(max(0, reservation.expiresAt.timeIntervalSinceNow)))
                model.expireReservation()
            } catch is CancellationError {
                // The current hold changed or the storefront closed.
            } catch {}
        }
        .sheet(isPresented: $basketPresented, onDismiss: {
            if openOrdersAfterBasket {
                openOrdersAfterBasket = false
                ordersEntry = UUID()
                tab = .orders
            } else if model.locationStatus == .outside {
                tab = .home
            }
        }) {
            BasketView(model: model, language: language, openOrders: { openOrdersAfterBasket = true })
        }
        .sheet(isPresented: $favouritesPresented, onDismiss: finishReview) {
            review(nil)
        }
        .sheet(item: $reorder, onDismiss: finishReview) { order in
            review(order)
        }
        .sheet(isPresented: $deliveryAddressPresented, onDismiss: {
            if model.locationStatus == .outside { tab = .home }
        }) {
            DeliveryAddressView(model: model, language: language)
        }
        .sheet(item: $packDetailsProduct) { product in
            productPage(product)
        }
    }

    // Treat the basket as a single destination. Wait for the previous presentation to finish.
    private func finishReview() {
        if openBasketAfterReview {
            openBasketAfterReview = false
            basketPresented = true
        }
    }

    /// Independent scroll positions and filters, shared catalog and basket.
    private func shop<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                content()
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .frame(maxWidth: 720, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
        .refreshable { await model.loadCatalog() }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if showBasket {
                basketBar.transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(reduceMotion ? nil : .snappy(duration: 0.22), value: showBasket)
        .background {
            Brand.cream.ignoresSafeArea()
            if tab == .home {
                LinearGradient(colors: [Brand.gold.opacity(outsideDeliveryArea ? 0.16 : 0.26), Brand.cream],
                               startPoint: .top, endPoint: .bottom)
                    .frame(height: 260)
                    .frame(maxHeight: .infinity, alignment: .top)
                    .ignoresSafeArea(edges: .top)
            }
        }
    }

    @ViewBuilder private var home: some View {
        #if ZOOGET_HOME_LAYOUT
        if model.account?.activeSession != nil, model.addressEnabled, !outsideDeliveryArea,
           !model.products.isEmpty, !model.catalogRefreshFailed, !useNativeCatalog, !typeSize.isAccessibilitySize {
            publishedStore
        } else {
            nativeHome
        }
        #else
        nativeHome
        #endif
    }

    #if ZOOGET_HOME_LAYOUT
    private var homeGradient: LinearGradient {
        let colors: [Color]
        switch model.publishedHome.layout.theme {
        case .winter: colors = [Color(red: 33/255, green: 95/255, blue: 175/255),
                                Color(red: 57/255, green: 133/255, blue: 211/255)]
        case .sunrise: colors = [Color(red: 160/255, green: 56/255, blue: 34/255),
                                 Color(red: 195/255, green: 76/255, blue: 36/255)]
        case .leaf: colors = [Color(red: 9/255, green: 83/255, blue: 61/255),
                              Color(red: 24/255, green: 116/255, blue: 86/255)]
        }
        return LinearGradient(colors: colors, startPoint: .top, endPoint: .bottom)
    }

    private var publishedStore: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                let layout = typeSize >= .xxLarge || !english
                    ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
                    : AnyLayout(HStackLayout(alignment: .center, spacing: 6))
                layout {
                    DeliveryLocationHeader(model: model, language: language, outside: false, onColor: true) {
                        deliveryAddressPresented = true
                    }
                    .redacted(reason: scenePhase == .active ? [] : .privacy)
                    .accessibilityHidden(scenePhase != .active)
                    headerActions.fixedSize(horizontal: true, vertical: false)
                }
                if model.locationStatus == .checking {
                    ProgressView(language.deliveryAddressCopy.checking).font(.footnote).tint(.white)
                } else if let status = model.locationStatus, status == .permissionDenied || status == .failed {
                    Label(status == .permissionDenied ? language.deliveryAddressCopy.moveMap :
                            language.deliveryAddressCopy.failed, systemImage: "info.circle")
                        .font(.footnote.weight(.medium)).accessibilityIdentifier("delivery-result")
                }
            }
            .foregroundStyle(.white)
            .frame(maxWidth: 560, alignment: .leading)
            .padding(.horizontal, 16).padding(.top, 6).padding(.bottom, 8)
            .frame(maxWidth: .infinity, alignment: .center)
            .background { homeGradient.ignoresSafeArea(edges: .top) }

            EmbeddedCatalog(model: model, language: language, category: .all,
                            active: scenePhase == .active && tab == .home && !basketPresented && !favouritesPresented
                                && !deliveryAddressPresented && packDetailsProduct == nil && reorder == nil,
                            onDetails: { packDetailsProduct = $0 },
                            fallback: { useNativeCatalog = true })
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            if showBasket { basketBar }
        }
        .background(.white)
    }
    #endif

    private var nativeHome: some View {
        shop {
            if model.addressEnabled {
                let layout = typeSize >= .xxLarge || !english
                    ? AnyLayout(VStackLayout(alignment: .leading, spacing: 5))
                    : AnyLayout(HStackLayout(alignment: .center, spacing: 8))
                layout {
                    DeliveryLocationHeader(model: model, language: language, outside: outsideDeliveryArea) {
                        deliveryAddressPresented = true
                    }
                    .redacted(reason: scenePhase == .active ? [] : .privacy)
                    .accessibilityHidden(scenePhase != .active)
                    headerActions.fixedSize(horizontal: true, vertical: false)
                }
                if outsideDeliveryArea {
                    DeliveryAreaNotice(model: model, language: language,
                                       open: { deliveryAddressPresented = true },
                                       onRecovery: { outsideDeliveryArea = false })
                        .redacted(reason: scenePhase == .active ? [] : .privacy)
                        .accessibilityHidden(scenePhase != .active)
                    Divider()
                } else if model.locationStatus == .checking {
                    ProgressView(language.deliveryAddressCopy.checking).font(.footnote)
                } else if let status = model.locationStatus, status == .permissionDenied || status == .failed {
                    Label(status == .permissionDenied ? language.deliveryAddressCopy.moveMap :
                            language.deliveryAddressCopy.failed, systemImage: "info.circle")
                        .font(.footnote.weight(.medium))
                        .accessibilityIdentifier("delivery-result")
                }
            } else {
                VStack(spacing: 12) {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 4) { wordmark; Spacer(minLength: 0); headerActions }
                        VStack(alignment: .leading, spacing: 6) { wordmark; headerActions }
                    }
                    deliveryHeader
                }
            }
            Button { tab = .search } label: {
                HStack(spacing: 12) {
                    Image(systemName: "magnifyingglass").fontWeight(.semibold)
                    Text(typeSize.isAccessibilitySize ? labels.shortSearch : labels.search)
                        .foregroundStyle(Brand.muted)
                    Spacer()
                }
                .padding(.horizontal, 16)
                .frame(minHeight: 52)
                .background(.white, in: .rect(cornerRadius: 18))
                .overlay { RoundedRectangle(cornerRadius: 18).strokeBorder(Brand.line) }
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("open-search")
            #if ZOOGET_HOME_LAYOUT
            if !model.products.isEmpty { categoryTiles(onHome: false) }
            catalogHeading
            catalogResults(Product.filtered(model.products, category: category, search: ""))
            #else
            if !model.products.isEmpty {
                if !outsideDeliveryArea { promotion }
                categoryTiles(onHome: true)
            }
            catalogHeading
            catalogResults(model.products)
            #endif
            if !showBasket { Text(checkoutCaption).font(.footnote).foregroundStyle(Brand.muted) }
        }
    }

    private var headerActions: some View {
        HStack(spacing: 0) {
            languageButton
            favouriteShortcut
            if !showBasket {
                Button { basketPresented = true } label: {
                    Image(systemName: "basket")
                        .font(.body.weight(.semibold))
                        .frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(labels.basket) (0)")
                .accessibilityIdentifier("open-basket")
            }
        }
    }

    private var favouriteShortcut: some View {
        Button { favouritesPresented = true } label: {
            Image(systemName: model.favouriteIDs.isEmpty ? "heart" : "heart.fill")
                .font(.body.weight(.semibold))
                .frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(favouritesTitle)
        .accessibilityIdentifier("open-favourites")
    }

    @ViewBuilder
    private var categoryDestination: some View {
        #if ZOOGET_WINTER_CATALOG
        if tab == .categories, canPreviewWinter, winterShown {
            WinterReview(language: language, profile: { tab = .account },
                         shop: { winterShown = false },
                         returnToCheckout: model.checkoutLocked || !model.previousPilotPayments.isEmpty ? {
                             winterShown = false
                             basketPresented = true
                         } : nil)
        } else {
            VStack(spacing: 0) {
                if tab == .categories, canPreviewWinter {
                    Button { winterShown = true } label: {
                        Label(english ? "Winter preview" : "குளிர்கால முன்னோட்டம்", systemImage: "snowflake")
                            .font(.subheadline.bold()).foregroundStyle(.white)
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .background(Color(red: 0.03, green: 0.30, blue: 0.58).ignoresSafeArea(edges: .top))
                    }
                    .accessibilityIdentifier("winter-open-preview")
                }
                shoppingCategories
            }
        }
        #else
        shoppingCategories
        #endif
    }

    @ViewBuilder
    private var shoppingCategories: some View {
        #if ZOOGET_CATALOG_PILOT
        if tab == .categories, !useNativeCatalog, !model.products.isEmpty,
           !model.catalogRefreshFailed, !typeSize.isAccessibilitySize,
           model.products.count <= EmbeddedCatalog.maxCatalogSize {
            #if ZOOGET_WINTER_PREVIEW && DEBUG && targetEnvironment(simulator)
            VStack(spacing: 0) {
                WinterPreview(language: language, hasFavourites: !model.favouriteIDs.isEmpty,
                              location: { deliveryAddressPresented = true },
                              favourites: { favouritesPresented = true }, profile: { tab = .account })
                EmbeddedCatalog(model: model, language: language, category: .all,
                                active: scenePhase == .active && !basketPresented && !favouritesPresented
                                    && packDetailsProduct == nil && !deliveryAddressPresented,
                                onDetails: { packDetailsProduct = $0 },
                                fallback: { useNativeCatalog = true })
            }
            .background(Color.white.ignoresSafeArea())
            .ignoresSafeArea(.container, edges: showBasket ? [] : .bottom)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if showBasket { basketBar }
            }
            .preferredColorScheme(.dark)
            .environment(\.colorScheme, .light)
            .toolbarColorScheme(.light, for: .tabBar)
            #else
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    pageHeading(categoriesTitle)
                    Spacer()
                    languageButton
                    favouriteShortcut
                }
                .padding(.horizontal, 16)
                .padding(.top, 12)
                categoryTiles(onHome: false).padding(.horizontal, 16)
                EmbeddedCatalog(model: model, language: language, category: category,
                                active: scenePhase == .active && !basketPresented && !favouritesPresented
                                    && packDetailsProduct == nil && !deliveryAddressPresented,
                                onDetails: { packDetailsProduct = $0 },
                                fallback: { useNativeCatalog = true })
            }
            .background(Brand.cream)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if showBasket { basketBar }
            }
            #endif
        } else {
            categories
        }
        #else
        categories
        #endif
    }

    private var categories: some View {
        shop {
            HStack {
                pageHeading(categoriesTitle)
                Spacer()
                favouriteShortcut
            }
            categoryTiles(onHome: false)
            pageHeading(language.category(category), font: .title2)
            catalogResults(Product.filtered(model.products, category: category, search: ""))
        }
    }

    private var searchPage: some View {
        shop {
            HStack {
                pageHeading(english ? "Search" : "தேடல்")
                Spacer()
                favouriteShortcut
            }
            searchField
            if search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Text(english ? "Search in English or Tamil" : "தமிழ் அல்லது ஆங்கிலத்தில் தேடுங்கள்")
                    .font(.subheadline).foregroundStyle(Brand.muted)
            }
            catalogResults(Product.filtered(model.products, category: .all, search: search))
        }
        .onAppear { searchFocused = true }
        .onDisappear { searchFocused = false }
    }

    private func pageHeading(_ title: String, font: Font = .largeTitle) -> some View {
        Text(title).font(font.weight(.heavy)).accessibilityAddTraits(.isHeader)
    }

    // Advertise a price difference only when a listed product has a validated, higher printed MRP.
    @ViewBuilder
    private var promotion: some View {
        if !model.catalogRefreshFailed, let deal = model.products.first(where: { ($0.printedMRPPaise ?? 0) > $0.pricePaise }),
           let mrp = deal.printedMRPPaise {
            let savings = language.price(mrp - deal.pricePaise)
            Button { packDetailsProduct = deal } label: {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(english ? "Save \(savings) on MRP" : "அதிகபட்ச விலையில் \(savings) சேமிப்பு")
                            .font(.title3.weight(.heavy))
                        Text("\(language.productName(deal)) · \(deal.packSize)").font(.subheadline)
                        HStack(spacing: 6) {
                            Text(language.price(deal.pricePaise)).monospacedDigit()
                            Image(systemName: "arrow.right")
                        }
                        .font(.subheadline.bold())
                        .foregroundStyle(Brand.cream)
                        .padding(.horizontal, 12).padding(.vertical, 5)
                        .background(Brand.navy, in: Capsule())
                    }
                    Spacer(minLength: 0)
                    if !typeSize.isAccessibilitySize {
                        StorefrontProductPhoto(url: deal.imageURL,
                                               bundledAsset: deal.samplePhoto(for: model.configuration),
                                               fallbackSymbol: deal.category.placeholderSymbol)
                            .frame(width: 94, height: 94)
                            .background(Brand.cream, in: Circle())
                            .clipShape(Circle())
                            .overlay { Circle().stroke(.white.opacity(0.6), lineWidth: 3) }
                    }
                }
                .padding(.leading, 18)
                .padding(.trailing, 12)
                .padding(.vertical, 12)
                .background(LinearGradient(colors: [Brand.goldWash, Brand.gold], startPoint: .topLeading,
                                           endPoint: .bottomTrailing), in: .rect(cornerRadius: 22))
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("featured-offer")
        }
    }

    private var ordersSource: CustomerOrdersModel.Source? {
        switch model.configuration {
        case .preview:
            return .sample
        case let .connected(client):
            guard let account = model.account, account.activeSession != nil else { return nil }
            return .connected(client, account)
        case .unavailable:
            return nil
        }
    }

    private var wordmark: some View {
        HStack(spacing: 8) {
            Image("StorePin").resizable().scaledToFit().frame(width: 25, height: 33)
            Image("Wordmark").resizable().scaledToFit().frame(width: 95)
        }
        .accessibilityHidden(true)
    }

    private var languageButton: some View {
        Button {
            language = language.other
        } label: {
            Text(language.alternateTitle)
                .foregroundStyle(Brand.navy)
                .font(.footnote.weight(.bold))
                .padding(.horizontal, 12)
                .frame(minHeight: 44)
                .background(Brand.goldWash, in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("language-toggle")
    }

    private var deliveryHeader: some View {
        VStack(alignment: .leading, spacing: 9) {
            if model.canCheckLocation {
                Button {
                    Task { await model.checkLocation() }
                } label: {
                    deliveryRow(caption: labels.area, title: labels.checkLocation, actionIcon: "location")
                }
                .buttonStyle(.plain)
                .disabled(model.locationStatus == .checking || model.checkoutLocked)
                .accessibilityIdentifier("delivery-check")
            }
            if let status = model.locationStatus {
                Text(language.locationStatus(status))
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(Brand.goldWash)
                    .accessibilityIdentifier("delivery-result")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .foregroundStyle(Brand.cream)
        .background(Brand.navy, in: RoundedRectangle(cornerRadius: 20))
    }

    private func deliveryRow(caption: String, title: String, actionIcon: String) -> some View {
        HStack(spacing: 11) {
            Image(systemName: "mappin.and.ellipse")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(Brand.navy)
                .frame(width: 40, height: 40)
                .background(Brand.gold, in: Circle())
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(caption)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Brand.goldWash)
                Text(title)
                    .font(.subheadline.weight(.bold))
            }
            Spacer(minLength: 2)
            Image(systemName: actionIcon)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(Brand.goldWash)
                .accessibilityHidden(true)
        }
        .frame(minHeight: 44)
        .contentShape(Rectangle())
    }

    private var catalogHeading: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(labels.catalog)
                .font(.title2.weight(.heavy))
                .accessibilityAddTraits(.isHeader)
            if case .preview = model.configuration {
                Text(labels.preview)
                    .font(.subheadline)
                    .foregroundStyle(Brand.muted)
            }
        }
    }

    private var searchField: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .font(.body.weight(.semibold))
                .foregroundStyle(Brand.navy)
                .accessibilityHidden(true)
            let placeholder = typeSize.isAccessibilitySize ? labels.shortSearch : labels.search
            TextField(labels.search, text: $search, prompt: Text(placeholder).foregroundStyle(Brand.muted))
                .font(.body)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .focused($searchFocused)
                .submitLabel(.search)
                .onSubmit { searchFocused = false }
                .accessibilityIdentifier("catalog-search")
            if !search.isEmpty {
                Button {
                    search = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(Brand.muted)
                        .frame(width: 44, height: 44)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(labels.clearSearch)
                .accessibilityIdentifier("clear-catalog-search")
            }
        }
        .padding(.horizontal, 14)
        .frame(minHeight: 52)
        .background(.white, in: RoundedRectangle(cornerRadius: 15))
        .overlay {
            RoundedRectangle(cornerRadius: 15)
                .strokeBorder(searchFocused ? Brand.navy : Brand.line)
                .allowsHitTesting(false)
        }
    }

    private func categoryTiles(onHome: Bool) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            if onHome { pageHeading(labels.categories, font: .title3) }
            let columns = Array(repeating: GridItem(.flexible(), spacing: 8), count: typeSize.isAccessibilitySize ? 2 : 4)
            LazyVGrid(columns: columns, spacing: 8) {
                ForEach(Category.allCases) { option in
                    let selected = !onHome && category == option
                    Button {
                        category = option
                        if onHome {
                            #if ZOOGET_WINTER_CATALOG
                            winterShown = false
                            #endif
                            tab = .categories
                        }
                        searchFocused = false
                    } label: {
                        VStack(spacing: 0) {
                            categoryArtwork(option)
                                .frame(height: 51)
                                .accessibilityHidden(true)
                            Text(language.category(option))
                                .font(.caption.weight(.bold))
                                .multilineTextAlignment(.center)
                                .padding(.horizontal, 3)
                                .padding(.vertical, 5)
                                .frame(maxWidth: .infinity, minHeight: 35)
                                .background(selected ? Brand.goldWash : .white)
                        }
                        .foregroundStyle(Brand.navy)
                        .background(Brand.cream)
                        .clipShape(.rect(cornerRadius: 13))
                        .overlay {
                            RoundedRectangle(cornerRadius: 13)
                                .strokeBorder(selected ? Brand.navy : Brand.line, lineWidth: selected ? 1.5 : 1)
                                .allowsHitTesting(false)
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .accessibilityIdentifier("category-\(option.rawValue)")
                }
            }
        }
    }

    @ViewBuilder
    private func categoryArtwork(_ option: Category) -> some View {
        if option == .all {
            Image(systemName: "square.grid.2x2.fill")
                .font(.system(size: 22, weight: .semibold))
                .foregroundStyle(Brand.navy)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Brand.goldWash)
        } else {
            GeometryReader { size in
                Image(option.artwork)
                    .resizable()
                    .scaledToFill()
                    .frame(width: size.size.width, height: size.size.height)
                    .clipped()
            }
        }
    }

    @ViewBuilder
    private func catalogResults(_ visibleProducts: [Product], inReview: Bool = false) -> some View {
        switch model.catalog {
        case .loading:
            ProgressView(labels.loading)
        case .unavailable:
            notice(labels.unavailable)
        case .failed:
            notice(labels.loadError)
            catalogRefreshButton(labels.retry)
        case let .ready(products):
            if model.catalogRefreshFailed {
                notice(labels.refreshError)
                catalogRefreshButton(labels.retry)
            }
            if products.isEmpty {
                notice(labels.emptyCatalog)
                catalogRefreshButton(labels.refreshCatalog)
            } else if visibleProducts.isEmpty {
                notice(inReview ? emptyFavourites : labels.emptySearch)
            } else {
                let columns = typeSize.isAccessibilitySize || visibleProducts.count == 1
                    ? [GridItem(.flexible())]
                    : [GridItem(.adaptive(minimum: 140), spacing: 12, alignment: .top)]
                LazyVGrid(columns: columns, spacing: 12) {
                    ForEach(visibleProducts) { product in
                        ShopProduct(model: model, language: language, product: product, fullRow: visibleProducts.count == 1) {
                            if inReview { reviewProduct = product } else { packDetailsProduct = product }
                        }
                    }
                }
            }
        }
    }

    private func catalogRefreshButton(_ title: String) -> some View {
        Button(title) { Task { await model.loadCatalog() } }
            .buttonStyle(Brand.Action(fill: Brand.goldWash))
            .disabled(model.isRefreshingCatalog)
            .accessibilityIdentifier("catalog-refresh")
    }

    private var emptyFavourites: String {
        if !model.favouriteIDs.isEmpty {
            return english ? "Your saved products are currently unavailable." : "நீங்கள் சேமித்த பொருட்கள் தற்போது கிடைக்கவில்லை."
        }
        return english ? "Tap a heart on a product to save it here." : "பொருளைச் சேமிக்க இதயக் குறியைத் தட்டுங்கள்."
    }

    private func productPage(_ product: Product) -> some View {
        NavigationStack {
            ScrollView {
                if let current = model.products.first(where: { $0.id == product.id }) {
                    ShopProduct(model: model, language: language, product: current)
                        .frame(maxWidth: 540)
                        .padding(16)
                } else {
                    notice(english ? "This product is no longer available." : "இந்தப் பொருள் தற்போது கிடைக்கவில்லை.")
                }
            }
            .background(Brand.cream.ignoresSafeArea())
            .foregroundStyle(Brand.navy)
            .navigationTitle(english ? "Product details" : "பொருள் விவரங்கள்")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(labels.close) { packDetailsProduct = nil; reviewProduct = nil }
                        .accessibilityIdentifier("close-product-details")
                }
            }
        }
        .tint(Brand.navy)
    }

    private func review(_ order: CustomerOrder?) -> some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if let order {
                        repeatItems(order)
                    } else {
                        let ids = model.favouriteIDs
                        catalogResults(model.products.filter { ids.contains($0.id) }, inReview: true)
                    }
                }
                .frame(maxWidth: 620)
                .padding(16)
                .frame(maxWidth: .infinity)
            }
            .accessibilityIdentifier(order == nil ? "saved-products" : "repeat-products")
            .refreshable { await model.loadCatalog() }
            .safeAreaInset(edge: .bottom) { if showBasket { basketBar } }
            .background(Brand.cream.ignoresSafeArea())
            .foregroundStyle(Brand.navy)
            .navigationTitle(order == nil ? favouritesTitle : (english ? "Buy again" : "மீண்டும் வாங்க"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(labels.close) { favouritesPresented = false; reorder = nil }
                        .accessibilityIdentifier(order == nil ? "close-favourites" : "close-buy-again")
                }
            }
        }
        .tint(Brand.navy)
        .task { if order != nil { await model.loadCatalog() } }
        .sheet(item: $reviewProduct) { productPage($0) }
    }

    @ViewBuilder
    private func repeatItems(_ order: CustomerOrder) -> some View {
        if model.isRefreshingCatalog {
            ProgressView(labels.loading)
        } else if case .ready = model.catalog, !model.catalogRefreshFailed {
            Text(english ? "Choose items at today’s prices. Your current basket is kept."
                         : "இன்றைய விலையில் பொருட்களைத் தேர்ந்தெடுங்கள். உங்கள் கூடையில் உள்ளவை மாறாது.")
                .font(.subheadline).foregroundStyle(Brand.muted)
            ForEach(order.items) { line in
                if let current = model.products.first(where: { UUID(uuidString: $0.id) == line.id }) {
                    ShopProduct(model: model, language: language, product: current, fullRow: true) { reviewProduct = current }
                } else {
                    let name = english ? line.nameEn : line.nameTa
                    Text(english ? "\(name) is unavailable" : "\(name) தற்போது கிடைக்கவில்லை")
                        .foregroundStyle(Brand.muted)
                        .accessibilityIdentifier("buy-again-unavailable")
                }
            }
        } else {
            notice(labels.loadError)
            catalogRefreshButton(labels.retry)
        }
    }

    private var checkoutCaption: String {
        if outsideDeliveryArea && !model.checkoutLocked {
            return english ? "Choose another location to check out" : "வாங்குவதற்கு வேறு இடத்தைத் தேர்ந்தெடுங்கள்"
        }
        let status: String
        if model.pilotQuoteEnabled {
            status = model.pilotPaymentConfigured ? language.pilotRazorpayCheckoutCopy.label : language.pilotQuoteCopy.unavailable
        } else if model.usesRazorpayCheckout {
            status = language.razorpayCheckoutCopy.label
        } else {
            status = model.stagingTestCheckoutEnabled ? language.stagingTestCheckoutCopy.label : labels.orderingPaused
        }
        return status
    }

    private var basketBar: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(checkoutCaption)
                .font(.caption.weight(.medium))
                .foregroundStyle(Brand.muted)
            basketButton
        }
        .padding(.horizontal, 18)
        .padding(.top, 8)
        .padding(.bottom, 8)
        .frame(maxWidth: 690, alignment: .leading)
        .frame(maxWidth: .infinity)
        .background(.ultraThinMaterial)
    }

    private var basketButton: some View {
        let title = "\(labels.basket) (\(model.itemCount))"
        let subtotal = language.price(model.reservation?.subtotalPaise ?? model.subtotal)
        return Button {
            if favouritesPresented || reorder != nil {
                openBasketAfterReview = true
                favouritesPresented = false
                reorder = nil
            } else {
                basketPresented = true
            }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "basket.fill")
                    .foregroundStyle(Brand.gold)
                ViewThatFits(in: .horizontal) {
                    HStack {
                        Text(title)
                        Spacer(minLength: 12)
                        Text(subtotal).monospacedDigit()
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(title)
                        Text(subtotal).monospacedDigit()
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Brand.goldWash)
            }
            .font(.subheadline.weight(.bold))
            .foregroundStyle(Brand.cream)
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .frame(minHeight: 52)
            .background(Brand.navy, in: RoundedRectangle(cornerRadius: 18))
            .shadow(color: Brand.navy.opacity(0.15), radius: 8, y: 4)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(title), \(labels.subtotal) \(subtotal)")
        .accessibilityIdentifier("open-basket")
    }

    private func notice(_ message: String) -> some View {
        Text(message)
            .font(.subheadline)
            .foregroundStyle(Brand.muted)
            .padding(.vertical, 8)
    }
}
