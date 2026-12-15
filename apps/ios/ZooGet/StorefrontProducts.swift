import SwiftUI

extension Category {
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

extension Product {
    func samplePhoto(for configuration: StorefrontConfiguration) -> String? {
        switch configuration {
        case .preview:
            break
        case let .connected(client) where client.baseURL.absoluteString == "https://ylmsejecbgavymaqscjt.supabase.co":
            break
        default:
            return nil
        }
        switch slug ?? id {
        case "tomato", "tomatoes": return "ProductTomato"
        case "staging-carrot-500g": return "ProductCarrot"
        case "staging-ponni-rice-1kg", "ponni-rice": return "ProductPonniRice"
        case "staging-dishwashing-bar-200g", "dishwashing-bar": return "ProductDishwashingBar"
        default: return nil
        }
    }
}

struct ShopProduct: View {
    let model: StorefrontModel
    let language: Language
    let product: Product
    var fullRow = false
    var openDetails: (() -> Void)?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize

    private var labels: StorefrontCopy { language.copy }
    private var name: String { language.productName(product) }
    private var saved: Bool { model.favouriteIDs.contains(product.id) }
    private var quantity: Int { model.quantities[product.id] ?? 0 }

    var body: some View {
        if let openDetails, !fullRow, !typeSize.isAccessibilitySize {
            compactCard(openDetails)
        } else {
            expandedCard
        }
    }

    private func compactCard(_ open: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            VStack(spacing: 0) {
                ZStack(alignment: .topTrailing) {
                    Button(action: open) {
                        Color.clear.aspectRatio(0.94, contentMode: .fit)
                            .overlay { productPhoto }
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(name)
                    .accessibilityIdentifier("product-details-\(product.id)")
                    .overlay(alignment: .bottomLeading) {
                        if quantity > 0 {
                            Text(product.packSize)
                                .font(.caption.weight(.semibold))
                                .padding(.horizontal, 6).padding(.vertical, 3)
                                .background(.white.opacity(0.96), in: .rect(cornerRadius: 7))
                                .padding(5)
                                .allowsHitTesting(false)
                                .transition(reduceMotion ? .identity : .opacity)
                        }
                    }
                    favourite
                }
                HStack(spacing: 3) {
                    if quantity == 0 {
                        Text(product.packSize)
                            .font(.caption.weight(.semibold))
                            .minimumScaleFactor(0.85)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.leading, 6)
                    }
                    stepper
                }
                .background(.white)
            }
            .background(Brand.cream)
            .clipShape(.rect(cornerRadius: 15))
            .overlay { RoundedRectangle(cornerRadius: 15).strokeBorder(Brand.navy.opacity(0.08)).allowsHitTesting(false) }
            VStack(alignment: .leading, spacing: 3) {
                Text(language.price(product.pricePaise))
                    .font(.headline.weight(.heavy)).monospacedDigit()
                Text(name).font(.subheadline.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
                packInformation
                if language.packLabel(product) != nil { packButton(open) }
            }
            .padding(.horizontal, 2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .animation(reduceMotion ? nil : .snappy(duration: 0.22), value: quantity > 0)
    }

    private var expandedCard: some View {
        Group {
            if fullRow, !typeSize.isAccessibilitySize, let openDetails {
                HStack(alignment: .top, spacing: 14) {
                    VStack(spacing: 2) {
                        openPhoto(openDetails, includeName: false)
                        if language.packLabel(product) != nil { packButton(openDetails) }
                    }
                    .frame(width: 126)
                    VStack(alignment: .leading, spacing: 10) {
                        Text(name).font(.headline)
                        priceAndPack
                        stepper
                    }
                }
            } else {
                VStack(alignment: .leading, spacing: openDetails == nil ? 16 : 9) {
                    if let openDetails {
                        openPhoto(openDetails, includeName: true)
                    } else {
                        photo.overlay(alignment: .topTrailing) { favourite }
                        Text(name).font(.title.bold()).accessibilityAddTraits(.isHeader)
                    }
                    priceAndPack
                    if let label = language.packLabel(product) {
                        if let openDetails {
                            packButton(openDetails)
                        } else {
                            Divider()
                            Text(labels.packDetails).font(.headline).accessibilityAddTraits(.isHeader)
                            Text(verbatim: label).accessibilityIdentifier("pack-label")
                        }
                    }
                    stepper
                }
            }
        }
        .padding(openDetails == nil ? 16 : 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.white, in: .rect(cornerRadius: 20))
        .overlay { RoundedRectangle(cornerRadius: 20).strokeBorder(Brand.line).allowsHitTesting(false) }
    }

    private func openPhoto(_ action: @escaping () -> Void, includeName: Bool) -> some View {
        ZStack(alignment: .topTrailing) {
            Button(action: action) {
                VStack(alignment: .leading, spacing: 9) {
                    photo
                    if includeName { Text(name).font(.subheadline.bold()) }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(name)
            .accessibilityIdentifier("product-details-\(product.id)")
            favourite
        }
    }

    private func packButton(_ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(labels.packDetails, systemImage: "info.circle")
                .frame(maxWidth: .infinity, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .font(.footnote.weight(.semibold))
        .accessibilityLabel("\(labels.packDetails), \(name)")
        .accessibilityIdentifier("pack-details-\(product.id)")
    }

    private var stepper: some View {
        quantityControl(for: product, name: name, quantity: quantity)
            .animation(reduceMotion ? nil : .snappy(duration: 0.2), value: quantity)
            .sensoryFeedback(.selection, trigger: quantity)
    }

    private var favourite: some View {
        Button { model.toggleFavourite(product) } label: {
            Image(systemName: saved ? "heart.fill" : "heart")
                .font(.body.weight(.semibold))
                .foregroundStyle(Brand.navy)
                .frame(width: 34, height: 34)
                .background(saved ? Brand.gold : Color.white.opacity(0.96), in: Circle())
                .shadow(color: Brand.navy.opacity(0.08), radius: 4, y: 2)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(language == .english ? "Favourite, \(name)" : "விருப்பம், \(name)")
        .accessibilityAddTraits(saved ? .isSelected : [])
        .accessibilityIdentifier("favourite-\(product.id)")
    }

    private var productPhoto: some View {
        StorefrontProductPhoto(url: product.imageURL,
                               bundledAsset: product.samplePhoto(for: model.configuration),
                               fallbackSymbol: product.category.placeholderSymbol)
            .foregroundStyle(Brand.muted)
    }

    private var photo: some View {
        RoundedRectangle(cornerRadius: 14)
            .fill(Brand.cream)
            .aspectRatio(openDetails == nil ? 1.25 : 1.32, contentMode: .fit)
            .overlay { productPhoto.clipShape(.rect(cornerRadius: 14)) }
            .accessibilityHidden(true)
    }

    private var priceAndPack: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(product.packSize)
                .font(.footnote.weight(.medium))
                .foregroundStyle(Brand.muted)
            Text(language.price(product.pricePaise))
                .font(openDetails == nil ? .title2.bold() : .headline.bold())
                .monospacedDigit()
            packInformation
        }
    }

    private var packInformation: some View {
        Group {
            if let printedMRP = product.printedMRPPaise {
                Text(language.printedMRP(printedMRP))
                    .accessibilityIdentifier("printed-mrp-\(product.id)")
            }
            if let expiry = product.printedExpiry {
                Text("\(product.expiryKind == .useBy ? labels.useBy : labels.expiry) \(expiry)")
            }
            if let bestBefore = product.printedBestBefore {
                Text("\(labels.bestBefore) \(bestBefore)")
            }
        }
        .font(.footnote)
        .foregroundStyle(Brand.muted)
    }

    @ViewBuilder
    private func quantityControl(for product: Product, name: String, quantity: Int) -> some View {
        let add = "\(labels.add) \(name)"
        if quantity == 0 {
            Button {
                model.changeQuantity(for: product, by: 1)
            } label: {
                Text(language == .english ? "ADD" : labels.add)
                    .font(.subheadline.weight(.heavy))
                    .foregroundStyle(Brand.cartDeep)
                    .padding(.horizontal, 10)
                    .frame(minWidth: 56, maxWidth: fullRow || openDetails == nil || typeSize.isAccessibilitySize ? .infinity : nil,
                           minHeight: 44)
                    .background(.white, in: .rect(cornerRadius: 13))
                    .overlay { RoundedRectangle(cornerRadius: 13).strokeBorder(Brand.cartGreen, lineWidth: 1.5) }
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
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
                    .contentTransition(.numericText())
                    .frame(maxWidth: .infinity)
                    .accessibilityLabel("\(name), \(quantity)")
                    .accessibilityIdentifier("quick-quantity-\(product.id)")
                quantityButton("plus", title: add, id: "add-\(product.id)") {
                    model.changeQuantity(for: product, by: 1)
                }
                .disabled(quantity >= 99)
            }
            .foregroundStyle(.white)
            .background(Brand.cartGreen, in: RoundedRectangle(cornerRadius: 13))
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
        .tint(.white)
        .accessibilityLabel(title)
        .accessibilityIdentifier(id)
    }
}
