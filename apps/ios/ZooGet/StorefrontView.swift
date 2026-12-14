import SwiftUI

struct StorefrontView: View {
    @AppStorage("zooget.language") private var language: Language = .english
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.scenePhase) private var scenePhase
    let model: StorefrontModel
    @State private var category: Category = .all
    @State private var search = ""
    @FocusState private var searchFocused: Bool
    @State private var basketPresented = false
    @State private var openOrdersAfterBasket = false
    @State private var accountPresented = false
    @State private var ordersPresented = false
    @State private var deliveryAddressPresented = false
    @State private var packDetailsProduct: Product?

    private var labels: StorefrontCopy { language.copy }

    private var visibleProducts: [Product] {
        Product.filtered(model.products, category: category, search: search)
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    header
                    deliveryHeader
                    searchField
                    categoryFilters
                    VStack(alignment: .leading, spacing: 12) {
                        catalogHeading
                        catalogResults
                    }
                }
                .padding(.horizontal, 18)
                .padding(.top, 10)
                .padding(.bottom, 16)
                .frame(maxWidth: 690)
                .frame(maxWidth: .infinity)
            }
            .scrollDismissesKeyboard(.interactively)
            .refreshable { await model.loadCatalog() }
            basketBar
        }
        .background(Brand.cream.ignoresSafeArea())
        .foregroundStyle(Brand.navy)
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            async let catalog: Void = model.loadCatalog()
            await model.reconcileRazorpayPayment()
            if model.locationStatus == nil, let saved = model.selectedDeliveryAddress {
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
                ordersPresented = true
            }
        }) {
            BasketView(model: model, language: language, openOrders: { openOrdersAfterBasket = true })
        }
        .sheet(isPresented: $accountPresented) {
            if let account = model.account {
                PhoneAccountView(model: account, language: language)
            }
        }
        .sheet(isPresented: $ordersPresented) {
            if let ordersSource {
                CustomerOrdersView(source: ordersSource, language: language)
            }
        }
        .sheet(isPresented: $deliveryAddressPresented) {
            DeliveryAddressView(model: model, language: language)
        }
        .sheet(item: $packDetailsProduct) { product in
            packDetails(for: product)
        }
    }

    private var header: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                wordmark
                Spacer(minLength: 4)
                accountControls
            }
            VStack(alignment: .leading, spacing: 6) {
                wordmark
                accountControls
            }
        }
    }

    private var accountControls: some View {
        HStack(spacing: 6) {
            languageButton
            ordersButton
            accountButton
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

    @ViewBuilder
    private var ordersButton: some View {
        if ordersSource != nil {
            toolbarButton(
                language.ordersTitle,
                icon: "list.bullet.rectangle",
                identifier: "open-orders"
            ) { ordersPresented = true }
        }
    }

    @ViewBuilder
    private var accountButton: some View {
        if model.account?.activeSession != nil {
            toolbarButton(
                language.phoneAccountCopy.account,
                icon: "person.crop.circle",
                identifier: "open-account"
            ) { accountPresented = true }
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
                .font(.footnote.weight(.bold))
                .padding(.horizontal, 12)
                .frame(minHeight: 44)
                .background(Brand.goldWash, in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("language-toggle")
    }

    private func toolbarButton(
        _ title: String, icon: String, identifier: String, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 18, weight: .semibold))
                .frame(width: 44, height: 44)
                .background(.white, in: Circle())
                .overlay { Circle().strokeBorder(Brand.line).allowsHitTesting(false) }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityIdentifier(identifier)
    }

    private var deliveryHeader: some View {
        VStack(alignment: .leading, spacing: 9) {
            if model.addressEnabled {
                let copy = language.deliveryAddressCopy
                let address = model.selectedDeliveryAddress
                Button {
                    deliveryAddressPresented = true
                } label: {
                    deliveryRow(
                        caption: address == nil ? labels.area : labels.deliverTo,
                        title: address?.addressLine ?? copy.setAddress,
                        actionIcon: "chevron.right"
                    )
                    .privacySensitive(address != nil)
                }
                .buttonStyle(.plain)
                .disabled(!model.canEditDeliveryAddress)
                .accessibilityIdentifier("open-delivery-address")
                .accessibilityHint(address == nil ? "" : copy.editAddress)
            } else if model.canCheckLocation {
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

    private var categoryFilters: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text(labels.categories)
                .font(.subheadline.weight(.bold))
                .accessibilityAddTraits(.isHeader)
            let columns = Array(repeating: GridItem(.flexible(), spacing: 8), count: typeSize.isAccessibilitySize ? 2 : 4)
            LazyVGrid(columns: columns, spacing: 8) {
                ForEach(Category.allCases) { option in
                    let selected = category == option
                    Button {
                        category = option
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
    private var catalogResults: some View {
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
                notice(labels.emptySearch)
            } else {
                let columns = typeSize.isAccessibilitySize
                    ? [GridItem(.flexible())]
                    : [GridItem(.adaptive(minimum: 140), spacing: 12, alignment: .top)]
                LazyVGrid(columns: columns, spacing: 12) {
                    ForEach(visibleProducts) { product in
                        productCard(product)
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

    private func productCard(_ product: Product) -> some View {
        let name = language.productName(product)
        let quantity = model.quantities[product.id] ?? 0
        return VStack(alignment: .leading, spacing: 9) {
            RoundedRectangle(cornerRadius: 11)
                .fill(Brand.cream)
                .aspectRatio(1.42, contentMode: .fit)
                .overlay {
                    StorefrontProductPhoto(
                        url: product.imageURL,
                        bundledAsset: samplePhoto(for: product),
                        fallbackSymbol: product.category.placeholderSymbol
                    )
                    .foregroundStyle(Brand.muted)
                    .clipShape(.rect(cornerRadius: 11))
                }
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(name)
                    .font(.subheadline.weight(.bold))
                Text(product.packSize)
                    .font(.footnote)
                    .foregroundStyle(Brand.muted)
                Text(language.price(product.pricePaise))
                    .font(.headline.weight(.heavy))
                    .monospacedDigit()
                if let printedMRP = product.printedMRPPaise {
                    Text(language.printedMRP(printedMRP))
                        .font(.footnote)
                        .foregroundStyle(Brand.muted)
                        .accessibilityIdentifier("printed-mrp-\(product.id)")
                }
                if let expiry = product.printedExpiry {
                    Text("\(product.expiryKind == .useBy ? labels.useBy : labels.expiry) \(expiry)")
                        .font(.footnote)
                        .foregroundStyle(Brand.muted)
                }
                if let bestBefore = product.printedBestBefore {
                    Text("\(labels.bestBefore) \(bestBefore)")
                        .font(.footnote)
                        .foregroundStyle(Brand.muted)
                }
            }
            if language.packLabel(product) != nil {
                Button {
                    packDetailsProduct = product
                } label: {
                    Text(labels.packDetails)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .font(.footnote.weight(.semibold))
                .accessibilityLabel("\(labels.packDetails), \(name)")
                .accessibilityIdentifier("pack-details-\(product.id)")
            }
            quantityControl(for: product, name: name, quantity: quantity)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.white, in: RoundedRectangle(cornerRadius: 17))
        .overlay { RoundedRectangle(cornerRadius: 17).strokeBorder(Brand.line).allowsHitTesting(false) }
    }

    private func packDetails(for product: Product) -> some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text(language.productName(product))
                        .font(.headline)
                        .accessibilityAddTraits(.isHeader)
                    if let label = language.packLabel(product) {
                        Text(verbatim: label)
                            .accessibilityIdentifier("pack-label")
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(20)
            }
            .background(Brand.cream)
            .foregroundStyle(Brand.navy)
            .navigationTitle(labels.packDetails)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(labels.close) { packDetailsProduct = nil }
                }
            }
        }
    }

    @ViewBuilder
    private func quantityControl(for product: Product, name: String, quantity: Int) -> some View {
        let add = "\(labels.add) \(name)"
        if quantity == 0 {
            Button {
                model.changeQuantity(for: product, by: 1)
            } label: {
                Label(labels.add, systemImage: "plus")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(Brand.Action(fill: Brand.goldWash))
            .disabled(model.checkoutLocked)
            .accessibilityLabel(add)
            .accessibilityIdentifier("add-\(product.id)")
        } else {
            HStack(spacing: 0) {
                quantityButton("minus", title: "\(labels.remove) \(name)", id: "quick-remove-\(product.id)") {
                    model.changeQuantity(for: product, by: -1)
                }
                Text(quantity.formatted())
                    .font(.callout.weight(.bold))
                    .monospacedDigit()
                    .frame(maxWidth: .infinity)
                    .accessibilityLabel("\(name), \(quantity)")
                    .accessibilityIdentifier("quick-quantity-\(product.id)")
                quantityButton("plus", title: add, id: "add-\(product.id)") {
                    model.changeQuantity(for: product, by: 1)
                }
                .disabled(quantity >= 99)
            }
            .background(Brand.goldWash, in: RoundedRectangle(cornerRadius: 12))
            .disabled(model.checkoutLocked)
        }
    }

    private func quantityButton(
        _ symbol: String, title: String, id: String, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .bold))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .tint(Brand.navy)
        .accessibilityLabel(title)
        .accessibilityIdentifier(id)
    }

    private func samplePhoto(for product: Product) -> String? {
        switch model.configuration {
        case .preview:
            break
        case let .connected(client) where client.baseURL.absoluteString == "https://ylmsejecbgavymaqscjt.supabase.co":
            break
        default:
            return nil
        }
        switch product.slug ?? product.id {
        case "tomato", "tomatoes": return "ProductTomato"
        case "staging-carrot-500g": return "ProductCarrot"
        case "staging-ponni-rice-1kg", "ponni-rice": return "ProductPonniRice"
        case "staging-dishwashing-bar-200g", "dishwashing-bar": return "ProductDishwashingBar"
        default: return nil
        }
    }

    private var basketBar: some View {
        let status: String
        if model.pilotQuoteEnabled {
            status = model.pilotPaymentConfigured ? language.pilotRazorpayCheckoutCopy.label : language.pilotQuoteCopy.unavailable
        } else if model.usesRazorpayCheckout {
            status = language.razorpayCheckoutCopy.label
        } else {
            status = model.stagingTestCheckoutEnabled ? language.stagingTestCheckoutCopy.label : labels.orderingPaused
        }
        return VStack(alignment: .leading, spacing: 7) {
            Text(status)
                .font(.caption.weight(.medium))
                .foregroundStyle(Brand.muted)
            basketButton
        }
        .padding(.horizontal, 18)
        .padding(.top, 8)
        .padding(.bottom, 3)
        .frame(maxWidth: 690, alignment: .leading)
        .frame(maxWidth: .infinity)
        .background(Brand.cream.ignoresSafeArea(edges: .bottom))
        .overlay(alignment: .top) { Rectangle().fill(Brand.line).frame(height: 1) }
    }

    private var basketButton: some View {
        let title = "\(labels.basket) (\(model.itemCount))"
        let subtotal = language.price(model.reservation?.subtotalPaise ?? model.subtotal)
        return Button {
            basketPresented = true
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
            .frame(minHeight: 46)
            .background(Brand.navy, in: RoundedRectangle(cornerRadius: 14))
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

private extension Category {
    var artwork: String {
        switch self {
        case .all: ""
        case .pantry: "CategoryPantry"
        case .produce: "CategoryProduce"
        case .household: "CategoryHousehold"
        }
    }

    var placeholderSymbol: String {
        switch self {
        case .all: "shippingbox"
        case .pantry: "takeoutbag.and.cup.and.straw"
        case .produce: "leaf"
        case .household: "sparkles"
        }
    }
}
