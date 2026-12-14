import SwiftUI

struct StorefrontView: View {
    @AppStorage("zooget.language") private var language: Language = .english
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.scenePhase) private var scenePhase
    let model: StorefrontModel
    @State private var category: Category = .all
    @State private var search = ""
    @State private var basketPresented = false
    @State private var openOrdersAfterBasket = false
    @State private var accountPresented = false
    @State private var ordersPresented = false
    @State private var deliveryAddressPresented = false

    private var labels: StorefrontCopy { language.copy }

    private var visibleProducts: [Product] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return model.products.filter { product in
            (category == .all || product.category == category) && (
                query.isEmpty || [product.nameEn, product.nameTa, product.packSize]
                    .contains { $0.localizedStandardContains(query) }
            )
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                header
                hero
                VStack(alignment: .leading, spacing: 12) {
                    catalogHeading
                    searchField
                    categoryFilters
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
        .safeAreaInset(edge: .bottom, spacing: 0) { basketBar }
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
    }

    private var header: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                wordmark
                Spacer(minLength: 4)
                ordersButton
                languageButton
                accountButton
            }
            VStack(alignment: .leading, spacing: 10) {
                wordmark
                accountControls
            }
        }
    }

    private var accountControls: some View {
        ViewThatFits(in: .horizontal) {
            HStack {
                ordersButton
                languageButton
                accountButton
            }
            VStack(alignment: .leading, spacing: 8) {
                ordersButton
                languageButton
                accountButton
            }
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
            Button(language.ordersTitle) { ordersPresented = true }
                .buttonStyle(Brand.Action(fill: Brand.goldWash))
                .accessibilityIdentifier("open-orders")
        }
    }

    @ViewBuilder
    private var accountButton: some View {
        if model.account?.activeSession != nil {
            let copy = language.phoneAccountCopy
            Button(copy.account) { accountPresented = true }
                .buttonStyle(Brand.Action(fill: Brand.goldWash))
                .accessibilityIdentifier("open-account")
        }
    }

    private var wordmark: some View {
        HStack(spacing: 8) {
            Image("StorePin").resizable().scaledToFit().frame(width: 29, height: 37)
            Image("Wordmark").resizable().scaledToFit().frame(width: 110)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("ZooGet")
        .accessibilityAddTraits(.isHeader)
    }

    private var languageButton: some View {
        Button(language.alternateTitle) { language = language.other }
            .buttonStyle(Brand.Action(fill: Brand.goldWash))
            .accessibilityIdentifier("language-toggle")
    }

    private var hero: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(labels.area, systemImage: "mappin.circle.fill")
                .font(.subheadline.weight(.bold))
                .foregroundStyle(Brand.gold)
            Text(labels.title)
                .font(.largeTitle.weight(.heavy))
                .accessibilityAddTraits(.isHeader)
            Text(labels.subtitle)
                .font(.callout)
            if model.addressEnabled {
                let copy = language.deliveryAddressCopy
                let address = model.selectedDeliveryAddress
                if let address {
                    DeliveryAddressLines(addressLine: address.addressLine, landmark: address.landmark, language: language)
                }
                Button(address == nil ? copy.setAddress : copy.editAddress) {
                    deliveryAddressPresented = true
                }
                .buttonStyle(Brand.Action())
                .disabled(!model.canEditDeliveryAddress)
                .accessibilityIdentifier("open-delivery-address")
            } else if model.canCheckLocation {
                Button(labels.checkLocation) { Task { await model.checkLocation() } }
                    .buttonStyle(Brand.Action())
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
        .padding(22)
        .frame(maxWidth: .infinity, alignment: .leading)
        .foregroundStyle(Brand.cream)
        .background(Brand.navy, in: RoundedRectangle(cornerRadius: 22))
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
                .foregroundStyle(Brand.muted)
                .accessibilityHidden(true)
            TextField(labels.search, text: $search)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .accessibilityIdentifier("catalog-search")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .frame(minHeight: 48)
        .background(.white, in: RoundedRectangle(cornerRadius: 12))
        .overlay {
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(Brand.muted, lineWidth: 1)
                .allowsHitTesting(false)
        }
    }

    private var categoryFilters: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 7) {
                ForEach(Category.allCases) { option in
                    let selected = category == option
                    Button {
                        category = option
                    } label: {
                        Text(language.category(option))
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(selected ? Brand.cream : Brand.navy)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10)
                            .frame(minHeight: 44)
                            .background(selected ? Brand.navy : .white, in: Capsule())
                            .overlay { Capsule().strokeBorder(Brand.line).allowsHitTesting(false) }
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .accessibilityIdentifier("category-\(option.rawValue)")
                }
            }
        }
        .scrollIndicators(.hidden)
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
                    : [GridItem(.adaptive(minimum: 146), spacing: 10, alignment: .top)]
                LazyVGrid(columns: columns, spacing: 10) {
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
        return VStack(alignment: .leading, spacing: 8) {
            Text(language.category(product.category))
                .font(.caption.weight(.bold))
                .foregroundStyle(Brand.muted)
            Text(name).font(.headline)
            Text(product.packSize).font(.subheadline).foregroundStyle(Brand.muted)
            Spacer(minLength: 0)
            Text(language.price(product.pricePaise)).font(.headline.weight(.heavy))
            Button {
                model.changeQuantity(for: product, by: 1)
            } label: {
                Text(quantity > 0 ? "\(labels.add) (\(quantity))" : labels.add)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(Brand.Action(fill: Brand.goldWash))
            .disabled(quantity >= 99 || model.checkoutLocked)
            .accessibilityLabel("\(labels.add) \(name)")
            .accessibilityIdentifier("add-\(product.id)")
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.white, in: RoundedRectangle(cornerRadius: 15))
        .overlay { RoundedRectangle(cornerRadius: 15).strokeBorder(Brand.line).allowsHitTesting(false) }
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
        return ViewThatFits(in: .horizontal) {
            HStack {
                Text(status)
                    .fixedSize(horizontal: true, vertical: false)
                Spacer(minLength: 10)
                basketButton
            }
            VStack(alignment: .leading, spacing: 8) {
                Text(status)
                basketButton
            }
        }
        .font(.footnote)
        .foregroundStyle(Brand.muted)
        .padding(.horizontal, 18)
        .padding(.vertical, 8)
        .frame(maxWidth: 690, alignment: .leading)
        .frame(maxWidth: .infinity)
        .background(Brand.cream.shadow(.drop(color: Brand.navy.opacity(0.08), radius: 4)))
    }

    private var basketButton: some View {
        Button {
            basketPresented = true
        } label: {
            Label("\(labels.basket) (\(model.itemCount))", systemImage: "basket")
                .fixedSize(horizontal: true, vertical: false)
        }
        .buttonStyle(Brand.Action())
        .accessibilityIdentifier("open-basket")
    }

    private func notice(_ message: String) -> some View {
        Text(message)
            .font(.subheadline)
            .foregroundStyle(Brand.muted)
            .padding(.vertical, 8)
    }
}
