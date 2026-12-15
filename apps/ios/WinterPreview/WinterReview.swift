#if ZOOGET_WINTER_CATALOG
import SwiftUI

/// Only the signed-in staging Categories tab can present this component. Callbacks stay on
/// an independent in-memory model without a Supabase client or any checkout capability.
struct WinterReview: View {
    let language: Language
    let profile: () -> Void
    let shop: () -> Void
    let returnToCheckout: (() -> Void)?
    @Environment(\.scenePhase) private var phase
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var nativePreview = false
    @State private var sample = StorefrontModel(winterSamples: StorefrontClient.winterProducts(from: WinterPreview.catalog))
    @State private var details: Product?
    @State private var favourites = false
    @State private var basket = false
    private var english: Bool { language == .english }
    private var active: Bool { phase == .active && details == nil && !basket && !favourites }

    var body: some View {
        VStack(spacing: 0) {
            WinterPreview(language: language, hasFavourites: !sample.favouriteIDs.isEmpty,
                          location: shop, favourites: { favourites = true }, profile: profile)
            if let returnToCheckout {
                Button(action: returnToCheckout) {
                    HStack(spacing: 8) {
                        Image(systemName: "basket.fill")
                        Text(english ? "Return to test checkout" : "சோதனைக் கட்டணத்திற்குத் திரும்பு")
                        Image(systemName: "chevron.right").font(.caption.bold())
                    }
                    .font(.subheadline.bold()).foregroundStyle(Brand.navy)
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .background(Brand.goldWash)
                }
                .accessibilityIdentifier("winter-return-checkout")
            }
            if nativePreview || typeSize.isAccessibilitySize {
                WinterNativeFallback(model: sample, language: language, details: { details = $0 })
            } else {
                EmbeddedCatalog(model: sample, language: language, category: .all, active: active,
                                onDetails: { details = $0 }, fallback: { nativePreview = true }, winterPreview: true)
            }
        }
        .background(Color.white.ignoresSafeArea())
        .ignoresSafeArea(.container, edges: sample.itemCount == 0 ? .bottom : [])
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if sample.itemCount > 0 {
                Button { basket = true } label: {
                    HStack {
                        Image(systemName: "basket.fill").foregroundStyle(Brand.gold)
                        Text(english ? "Preview Basket (\(sample.itemCount))" : "முன்னோட்டக் கூடை (\(sample.itemCount))")
                        Spacer()
                        Text(language.price(sample.subtotal)).monospacedDigit()
                        Image(systemName: "chevron.right")
                    }
                    .font(.subheadline.bold()).foregroundStyle(.white).padding(.horizontal, 16)
                    .frame(minHeight: 52).background(Brand.navy, in: .rect(cornerRadius: 16))
                }
                .accessibilityIdentifier("open-basket")
                .padding(.horizontal, 14).padding(.vertical, 6).background(.ultraThinMaterial)
            }
        }
        .sheet(isPresented: $basket) {
            BasketView(model: sample, language: language, openOrders: {}, openSearch: nil)
                .safeAreaInset(edge: .top) { previewNotice }
        }
        .sheet(item: $details) { item in
            previewSheet(english ? "Product details" : "பொருள் விவரங்கள்", close: { details = nil }) {
                ShopProduct(model: sample, language: language, product: item)
            }
        }
        .sheet(isPresented: $favourites) {
            previewSheet(english ? "Preview favourites" : "விருப்பமானவை", close: { favourites = false }) {
                if sample.favouriteIDs.isEmpty {
                    Text(english ? "Tap a heart to save a sample product." : "பொருளைச் சேமிக்க இதயத்தைத் தட்டுங்கள்.")
                }
                ForEach(sample.products.filter { sample.favouriteIDs.contains($0.id) }) { item in
                    ShopProduct(model: sample, language: language, product: item)
                }
            }
        }
    }

    private var previewNotice: some View {
        Text(english ? "Preview only · Sample prices · Checkout off" : "முன்னோட்டம் மட்டும் · மாதிரி விலைகள்")
            .font(.footnote.bold()).foregroundStyle(Brand.navy).padding(10)
            .frame(maxWidth: .infinity).background(Brand.goldWash)
    }

    private func previewSheet<Content: View>(_ title: String, close: @escaping () -> Void,
                                             @ViewBuilder content: () -> Content) -> some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 14) { content() }.padding(16)
            }
            .safeAreaInset(edge: .top) { previewNotice }
            .background(Brand.cream.ignoresSafeArea())
            .foregroundStyle(Brand.navy)
            .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(language.copy.close, action: close)
                }
            }
        }.tint(Brand.navy)
    }
}
#endif
