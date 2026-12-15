#if ZOOGET_HOME_LAYOUT
import Foundation

/// The only remote inputs are copy, ordering, palette and references into the current catalog.
/// Neither an app action nor a price can be supplied by a layout.
struct PublishedHome: Codable, Equatable {
    enum Theme: String, Codable { case winter, sunrise, leaf }
    enum Section: String, Codable, CaseIterable { case campaign, collections, featured, products }
    struct Layout: Codable, Equatable {
        let schema: Int
        let theme: Theme
        let bannerEn, bannerTa: String
        let sections: [Section]
        let featuredIds: [String]
    }

    let revision: Int
    let layout: Layout

    static let bundled = PublishedHome(revision: 0, layout: Layout(
        schema: 1, theme: .winter, bannerEn: "Winter sale", bannerTa: "குளிர்காலச் சலுகை",
        sections: Section.allCases, featuredIds: []
    ))

    var valid: Bool {
        let sections = layout.sections
        let ids = layout.featuredIds.compactMap(UUID.init(uuidString:))
        let whitespace = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{FEFF}"))
        return revision > 0 && layout.schema == 1 &&
            sections.contains(.products) && Set(sections).count == sections.count &&
            layout.featuredIds.count <= 12 && Set(ids).count == layout.featuredIds.count &&
            [layout.bannerEn, layout.bannerTa].allSatisfy {
                !$0.trimmingCharacters(in: whitespace).isEmpty && $0.unicodeScalars.count <= 60 &&
                    $0.rangeOfCharacter(from: .newlines) == nil &&
                    !$0.unicodeScalars.contains { $0.properties.generalCategory == .control }
            }
    }
}
#endif
