#if ZOOGET_WINTER_CATALOG || (ZOOGET_WINTER_PREVIEW && DEBUG && targetEnvironment(simulator))
import SwiftUI

/// Artwork and offers are independent of the merchant catalog.
struct WinterPreview: View {
    let language: Language
    let hasFavourites: Bool
    let location, favourites, profile: () -> Void
    private var english: Bool { language == .english }

    var body: some View {
        HStack(spacing: 6) {
            Button(action: location) {
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 4) {
                        Image("StorePin").resizable().scaledToFit().frame(width: 11, height: 13)
                        Text(english ? "ZooGet in" : "ZooGet").font(.system(size: 12, weight: .heavy, design: .rounded))
                        #if ZOOGET_WINTER_CATALOG
                        Text(english ? "PREVIEW" : "முன்னோட்டம்")
                            .font(.system(size: 9, weight: .heavy)).foregroundStyle(Brand.navy)
                            .padding(.horizontal, 6).padding(.vertical, 2).background(Brand.goldWash, in: Capsule())
                        #endif
                    }
                    Text(english ? "15 minutes" : "15 நிமிடங்களில்")
                        .font(.system(size: 24, weight: .black, design: .rounded))
                    HStack(spacing: 5) {
                        Text(english ? "Home" : "வீடு").fontWeight(.bold)
                        Text("·")
                        Text(english ? "Ramanathapuram" : "இராமநாதபுரம்")
                        #if !ZOOGET_WINTER_CATALOG
                        Image(systemName: "chevron.down").font(.system(size: 10, weight: .bold))
                        #endif
                    }.font(.system(size: 13, weight: .medium))
                }
                .lineLimit(1).minimumScaleFactor(0.8)
                .foregroundStyle(.white)
            }
            .accessibilityIdentifier("winter-location")
            Spacer(minLength: 0)
            #if ZOOGET_WINTER_CATALOG
            Button(action: location) {
                Text(english ? "Shop catalog ›" : "கடை ›")
                    .font(.system(size: 12, weight: .bold)).foregroundStyle(Brand.navy)
                    .padding(.horizontal, 10).padding(.vertical, 9).background(.white, in: Capsule())
                    .frame(minHeight: 44)
            }
            .accessibilityIdentifier("winter-shop-catalog")
            #endif
            Button(action: favourites) {
                Image(systemName: hasFavourites ? "heart.fill" : "heart")
                    .font(.system(size: 19, weight: .semibold))
                    .foregroundStyle(hasFavourites ? Brand.gold : Color.white)
                    .frame(width: 38, height: 38)
                    .background(Color.white.opacity(0.17), in: Circle())
                    .overlay(Circle().stroke(.white.opacity(0.42), lineWidth: 0.8))
                    .frame(width: 44, height: 44)
            }
            .accessibilityIdentifier("open-favourites")
            .accessibilityLabel(english ? "Favourites" : "விருப்பமானவை")
            Button(action: profile) {
                Image(systemName: "person.fill").font(.system(size: 19, weight: .bold))
                    .foregroundStyle(.white).frame(width: 38, height: 38)
                    .background(Brand.navy, in: Circle()).frame(width: 44, height: 44)
            }
            .accessibilityIdentifier("winter-account")
            .accessibilityLabel(english ? "Account" : "கணக்கு")
        }
        .buttonStyle(.plain)
        .padding(.leading, 15).padding(.trailing, 11).padding(.top, 2).padding(.bottom, 9)
        .background {
            LinearGradient(colors: [Color(red: 0.13, green: 0.38, blue: 0.69),
                                    Color(red: 57/255, green: 133/255, blue: 211/255)],
                           startPoint: .top, endPoint: .bottom).ignoresSafeArea(edges: .top)
        }
    }

    // Prices, savings and the header's sample ETA are for visual review only.
    static let catalog: String = {
        let samples: [(String, String, String, String, String, Int, Int)] = [
            ("tea", "Nilgiri tea", "நீலகிரி தேநீர்", "250 g", "pantry", 149, 199),
            ("tomatoes", "Tomatoes", "தக்காளி", "500 g", "produce", 28, 40),
            ("carrot", "Carrots", "கேரட்", "500 g", "produce", 32, 40),
            ("bananas", "Robusta bananas", "வாழைப்பழம்", "6 pcs", "produce", 48, 60),
            ("ponni-rice", "Ponni rice", "பொன்னி அரிசி", "1 kg", "pantry", 79, 100),
            ("toor-dal", "Toor dal", "துவரம் பருப்பு", "500 g", "pantry", 80, 100),
            ("chips", "Potato crisps", "உருளைக்கிழங்கு சிப்ஸ்", "100 g", "pantry", 30, 50),
            ("cookies", "Chocolate cookies", "சாக்லேட் பிஸ்கட்", "150 g", "pantry", 60, 80),
            ("dishwashing-bar", "Dishwashing bar", "பாத்திர சோப்பு", "200 g", "household", 25, 30),
            ("cleaner", "Surface cleaner", "தரை சுத்திகரிப்பான்", "500 mL", "household", 90, 120),
            ("milk", "Fresh milk", "பால்", "500 mL", "pantry", 27, 30),
            ("butter", "Salted butter", "வெண்ணெய்", "100 g", "pantry", 56, 70),
            ("bread", "Whole wheat bread", "கோதுமை ரொட்டி", "400 g", "pantry", 42, 50),
            ("croissant", "Butter croissant", "வெண்ணெய் குரோசான்", "2 pcs", "pantry", 64, 80),
            ("shampoo", "Daily shampoo", "ஷாம்பு", "200 mL", "household", 120, 150),
            ("handwash", "Handwash refill", "கை கழுவும் திரவம்", "200 mL", "household", 49, 70),
            ("coffee", "Filter coffee", "பில்டர் காபி", "200 g", "pantry", 159, 199)
        ]
        let rows: [[String: Any]] = samples.map { id, en, ta, pack, category, price, mrp in
            ["id": id, "slug": id, "name_en": en, "name_ta": ta, "pack_size": pack,
             "category": category, "price_paise": price * 100, "printed_mrp_paise": mrp * 100,
             "aliases_en": [String](), "aliases_ta": [String](), "label_en": NSNull(),
             "label_ta": NSNull(), "expiry_kind": NSNull(), "printed_expiry": NSNull(),
             "printed_best_before": NSNull()]
        }
        guard let data = try? JSONSerialization.data(withJSONObject: rows) else { return "[]" }
        return String(decoding: data, as: UTF8.self)
    }()
}
#endif
