#if ZOOGET_WINTER_CATALOG
import SwiftUI

/// Keep the sample storefront available when the embedded screen cannot mount.
/// All product actions use the same isolated model and sheets as WinterReview.
struct WinterNativeFallback: View {
    let model: StorefrontModel
    let language: Language
    let details: (Product) -> Void
    @Environment(\.dynamicTypeSize) private var size
    @State private var aisle = "all"
    @State private var query = ""
    @State private var sort = SortOrder.standard
    @FocusState private var searching: Bool

    private enum SortOrder { case standard, offers, price, deals }
    private let sky = Color(red: 57/255, green: 133/255, blue: 211/255)
    private let ocean = Color(red: 6/255, green: 73/255, blue: 146/255)
    private let ice = Color(red: 0.83, green: 0.93, blue: 1)
    private let lemon = Color(red: 1, green: 0.85, blue: 0.35)
    private var english: Bool { language == .english }
    private var large: Bool { size >= .xxLarge }
    private var showSale: Bool { aisle == "all" && search.isEmpty && sort == .standard }
    private var search: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
    private let tabs = ["all", "produce", "dairy", "snacks", "pantry", "household", "bakery", "care"]

    private func title(_ key: String, short: Bool = false) -> String {
        switch key {
        case "produce": english ? (short ? "Fresh" : "Fruits & Veg") : "பழம் & காய்கறி"
        case "pantry": english ? (short ? "Staples" : "Rice & Dals") : "அரிசி & பருப்பு"
        case "household": english ? (short ? "Home" : "Home Care") : "வீட்டுப் பொருட்கள்"
        case "snacks": english ? (short ? "Snacks" : "Snacks & Treats") : "தின்பண்டங்கள்"
        case "dairy": english ? (short ? "Dairy" : "Dairy & Butter") : "பால் பொருட்கள்"
        case "bakery": english ? (short ? "Bakery" : "Fresh Bakery") : "பேக்கரி"
        case "care": english ? (short ? "Beauty" : "Personal Care") : "பராமரிப்பு"
        case "coffee": english ? "Tea & Coffee" : "தேநீர் & காபி"
        default: english ? "All" : "அனைத்தும்"
        }
    }

    private func department(_ product: Product) -> String {
        switch product.slug ?? product.id {
        case "chips", "cookies": "snacks"
        case "milk", "butter": "dairy"
        case "bread", "croissant": "bakery"
        case "coffee", "tea": "coffee"
        case "shampoo", "handwash": "care"
        default: product.category.rawValue
        }
    }

    private func saving(_ product: Product) -> Int {
        guard let mrp = product.printedMRPPaise, mrp > product.pricePaise else { return 0 }
        return (mrp - product.pricePaise) * 100 / mrp
    }

    private func discount(_ key: String) -> String {
        let percent = model.products.filter { department($0) == key }.map(saving).max() ?? 0
        return english ? "Up to \(percent)% off" : "\(percent)% வரை"
    }

    private var results: [Product] {
        let filtered = model.products.filter { product in
            let key = department(product)
            return (aisle == "all" || aisle == key) && (sort != .deals || saving(product) >= 20) &&
                (search.isEmpty || [product.nameEn, product.nameTa, product.packSize, title(key)]
                    .contains { $0.localizedCaseInsensitiveContains(search) })
        }
        switch sort {
        case .price: return filtered.sorted { $0.pricePaise < $1.pricePaise }
        case .offers: return filtered.sorted { saving($0) > saving($1) }
        default: return filtered
        }
    }

    private func select(_ key: String) {
        searching = false
        query = ""
        sort = .standard
        aisle = key
    }

    var body: some View {
        if case .preview = model.configuration {
            VStack(spacing: 0) {
                if !size.isAccessibilitySize { controls }
                ScrollView {
                    VStack(spacing: 0) {
                        if size.isAccessibilitySize { controls }
                        if showSale { campaign }
                        products
                    }
                    .padding(.bottom, 112)
                    .frame(maxWidth: 560)
                    .frame(maxWidth: .infinity)
                }
                .scrollDismissesKeyboard(.interactively)
                .accessibilityIdentifier("winter-store")
                // At larger text sizes the search field lives in this scroll view.
                // Keep its identity while typing so the keyboard stays focused.
                .id(size.isAccessibilitySize ? "large" : "\(aisle)-\(sort)-\(search.isEmpty)")
            }
            .buttonStyle(.plain)
            .foregroundStyle(Brand.navy)
            .background(.white)
        }
    }

    private var controls: some View {
        VStack(spacing: 4) {
            HStack(spacing: 9) {
                HStack {
                    Image(systemName: "magnifyingglass").accessibilityHidden(true)
                    TextField(english ? "Search for “milk”" : "பொருட்களைத் தேடுங்கள்", text: $query)
                        .focused($searching).submitLabel(.search).autocorrectionDisabled()
                        .accessibilityIdentifier("winter-search")
                        .onChange(of: query) { _, value in
                            if !value.isEmpty { aisle = "all"; sort = .standard }
                        }
                    if !query.isEmpty {
                        Button { select("all") } label: {
                            Image(systemName: "xmark.circle.fill").frame(width: 44, height: 44)
                        }
                        .accessibilityLabel(english ? "Clear" : "நீக்கு")
                        .accessibilityIdentifier("winter-clear")
                    }
                }
                .padding(.leading, 14).frame(minHeight: 46).background(ice, in: Capsule())
                Menu {
                    Button(english ? "Best offers" : "சிறந்த சலுகைகள்") { sort = .offers }
                    Button(english ? "Lowest price" : "குறைந்த விலை") { sort = .price }
                    Button(english ? "20% off or more" : "20% அல்லது அதிகம்") { sort = .deals }
                    Button(english ? "Reset" : "மீட்டமை") { sort = .standard }
                } label: {
                    Image(systemName: "slider.horizontal.3").frame(width: 46, height: 46)
                        .background(sort == .standard ? ice : lemon, in: Circle())
                }
                .accessibilityLabel(english ? "Sort and filter" : "வடிகட்டி")
                .accessibilityIdentifier("winter-filters")
            }
            .font(.callout.weight(.medium)).padding(.horizontal, 12)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 0) {
                    ForEach(tabs, id: \.self) { key in
                        Button { select(key) } label: {
                            VStack(spacing: 4) {
                                Image(uiImage: Self.image("icons/" + key)).renderingMode(.template)
                                    .resizable().frame(width: 22, height: 22).accessibilityHidden(true)
                                Text(title(key, short: true)).font(.caption.weight(aisle == key ? .heavy : .medium))
                                Capsule().fill(aisle == key ? Color.white : .clear).frame(width: 40, height: 3)
                            }
                            .padding(.horizontal, 8).padding(.top, 8).frame(minWidth: 68)
                            .contentShape(Rectangle())
                        }
                        .accessibilityIdentifier("winter-tab-\(key)")
                        .accessibilityAddTraits(aisle == key ? .isSelected : [])
                    }
                }.foregroundStyle(.white)
            }
        }
        .padding(.top, 3).background(sky)
    }

    private var campaign: some View {
        VStack(spacing: 0) {
            VStack(spacing: 0) {
                Image(uiImage: Self.image("wave")).resizable().aspectRatio(4.6, contentMode: .fit)
                    .accessibilityHidden(true)
                    .overlay {
                        if english {
                            Image(uiImage: Self.image("winter-sale")).resizable().scaledToFit().padding(.top, 10)
                                .accessibilityLabel("Winter sale")
                        } else {
                            Text("குளிர்காலச் சலுகை").font(.headline.bold()).foregroundStyle(Brand.goldWash)
                                .padding(.top, 10).minimumScaleFactor(0.65)
                        }
                    }
                let layout = large ? AnyLayout(VStackLayout(spacing: 10)) : AnyLayout(HStackLayout(spacing: 10))
                layout {
                    if let tea = model.products.first(where: { $0.id == "tea" }) { featured(tea) }
                    VStack(spacing: 10) { offerTile("produce"); offerTile("snacks") }
                    VStack(spacing: 10) { offerTile("pantry"); offerTile("household") }
                }
                .padding(.horizontal, 12)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        ForEach(["dairy", "bakery", "care"], id: \.self) { key in
                            Button { select(key) } label: {
                                HStack(spacing: 12) {
                                    artwork(key).frame(width: 52, height: 50).rotationEffect(.degrees(-7))
                                    VStack(alignment: .leading) {
                                        Text(discount(key)).font(.subheadline.bold())
                                        Text(title(key)).font(.footnote)
                                    }
                                    Spacer()
                                    Image(systemName: "chevron.right").font(.footnote.bold())
                                }
                                .padding(.horizontal, 12).frame(minWidth: 254, minHeight: 54)
                                .background(ice, in: .rect(cornerRadius: 13))
                            }.accessibilityIdentifier("winter-banner-\(key)")
                        }
                    }.padding(.horizontal, 12).padding(.top, 14).padding(.bottom, 4)
                }
            }
            .background(ocean)
            Image(uiImage: Self.image("fringe")).resizable().aspectRatio(10.6, contentMode: .fit)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 10) {
                Text(english ? "Frequently bought" : "அடிக்கடி வாங்குபவை")
                    .font(.headline.bold()).accessibilityAddTraits(.isHeader)
                LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: large ? 1 : 3), spacing: 10) {
                    ForEach(["bakery", "care", "coffee", "dairy", "produce", "pantry"], id: \.self) { key in
                        Button { select(key) } label: {
                            VStack(spacing: 5) {
                                artwork(key).frame(height: 58).frame(maxWidth: .infinity).padding(4)
                                    .background(.white, in: .rect(cornerRadius: 12))
                                Text(title(key)).font(.caption.bold()).multilineTextAlignment(.center).padding(.bottom, 4)
                            }
                            .padding(4).background(["bakery", "coffee", "pantry"].contains(key) ? Brand.goldWash : ice,
                                                   in: .rect(cornerRadius: 15))
                        }.accessibilityIdentifier("winter-aisle-\(key)")
                    }
                }
            }.padding(12)
        }
    }

    private func featured(_ tea: Product) -> some View {
        Button { details(tea) } label: {
            VStack(spacing: 4) {
                Text(english ? "Winter\nspecial" : "சிறப்பு\nசலுகை").font(.headline.bold())
                if let mrp = tea.printedMRPPaise {
                    Text(language.price(mrp)).strikethrough().font(.caption.bold())
                        .padding(.horizontal, 5).background(Brand.navy, in: .rect(cornerRadius: 4))
                }
                Text(language.price(tea.pricePaise)).font(.title3.bold()).foregroundStyle(Brand.navy)
                    .padding(.horizontal, 9).padding(.vertical, 2).background(lemon, in: .rect(cornerRadius: 6))
                Text(language.productName(tea)).font(.caption.bold())
                artwork("tea").frame(height: 106).rotationEffect(.degrees(-5))
            }
            .foregroundStyle(.white).multilineTextAlignment(.center).padding(.horizontal, 4).padding(.top, 10)
            .frame(maxWidth: .infinity).background(.white.opacity(0.25), in: .rect(cornerRadius: 16))
        }.accessibilityIdentifier("winter-feature-tea")
    }

    private func offerTile(_ key: String) -> some View {
        Button { select(key) } label: {
            VStack(spacing: 4) {
                Text(discount(key)).font(.caption2.bold()).padding(.horizontal, 6).padding(.vertical, 2)
                    .background(lemon, in: .rect(cornerRadius: 5))
                Text(title(key)).font(.footnote.bold()).foregroundStyle(.white)
                    .multilineTextAlignment(.center).minimumScaleFactor(0.8)
                artwork(key).frame(height: 74)
            }
            .padding(.horizontal, 4).frame(maxWidth: .infinity, minHeight: 118)
            .background(.white.opacity(0.24), in: .rect(cornerRadius: 16))
        }.accessibilityIdentifier("winter-deal-\(key)")
    }

    private var products: some View {
        let visible = results
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(showSale ? (english ? "Shop all products" : "அனைத்துப் பொருட்கள்") :
                     (search.isEmpty && aisle != "all" ? title(aisle) : (english ? "Results" : "முடிவுகள்")))
                    .font(.headline.bold()).accessibilityAddTraits(.isHeader)
                Spacer()
                if !showSale {
                    Button(english ? "View all" : "அனைத்தும்") { select("all") }
                        .foregroundStyle(ocean).font(.subheadline.bold()).frame(minHeight: 44)
                }
            }
            if visible.isEmpty { Text(language.copy.emptySearch).foregroundStyle(Brand.muted) }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: large ? 280 : 140), spacing: 12, alignment: .top)], spacing: 12) {
                ForEach(visible) { product in
                    ShopProduct(model: model, language: language, product: product) { details(product) }
                }
            }
        }.padding(14)
    }

    private static func image(_ name: String) -> UIImage {
        UIImage(named: "assets/assets/winter-preview/\(name).png") ?? UIImage()
    }

    // Atlas coordinates match the React Native department artwork in src/winter/art.tsx.
    private static let images: [String: UIImage] = {
        let rects: [String: CGRect] = [
            "tea": CGRect(x: 74, y: 27, width: 301, height: 383),
            "produce": CGRect(x: 423, y: 69, width: 402, height: 339),
            "pantry": CGRect(x: 832, y: 21, width: 373, height: 396),
            "household": CGRect(x: 53, y: 445, width: 324, height: 389),
            "snacks": CGRect(x: 426, y: 451, width: 383, height: 378),
            "dairy": CGRect(x: 841, y: 440, width: 389, height: 394),
            "bakery": CGRect(x: 12, y: 876, width: 409, height: 358),
            "care": CGRect(x: 448, y: 858, width: 365, height: 378),
            "coffee": CGRect(x: 866, y: 869, width: 329, height: 369)
        ]
        let atlas = image("market").cgImage
        return rects.compactMapValues { rect in
            guard let crop = atlas?.cropping(to: rect) else { return nil }
            return UIImage(cgImage: crop)
        }
    }()

    private func artwork(_ key: String) -> some View {
        Image(uiImage: Self.images[key] ?? UIImage()).resizable().scaledToFit().accessibilityHidden(true)
    }
}
#endif
