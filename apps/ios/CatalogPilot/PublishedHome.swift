#if ZOOGET_HOME_LAYOUT
import SwiftUI

/// A closed set of display values. There are no remote actions, URLs, credentials or pricing fields.
struct PublishedHome: Decodable, Equatable {
    struct Theme: Codable, Equatable {
        enum Decoration: String, Codable { case snow, plain }
        let id, name, header, rail, canvas, ink, accent, tile: String
        let decoration: Decoration
        let radius: Int
    }
    enum Source: String, Codable { case all, manual, pantry, household, produce }
    struct Tab: Codable, Equatable {
        enum Icon: String, Codable { case all, produce, pantry, household, dairy, bakery, snacks, care }
        let id, en, ta, image: String
        let icon: Icon
        let source: Source
        let productIds: [String]
    }
    struct Block: Codable, Equatable {
        enum Kind: String, Codable { case search, tabs, campaign, banner, collections, shelf, grid, text, spacer }
        enum Align: String, Codable { case left, center, right }
        let id, en, ta, image, target, background, foreground: String
        let kind: Kind
        let source: Source
        let align: Align
        let productIds, tabIds: [String]
        let size, columns: Int
        let hidden: Bool
    }
    struct Layout: Codable, Equatable {
        let schema: Int
        let themeId, defaultTabId: String
        let themes: [Theme]
        let tabs: [Tab]
        let blocks: [Block]

        var theme: Theme? { themes.first { $0.id == themeId } }

        var valid: Bool {
            guard schema == 2, (1...20).contains(themes.count), (1...24).contains(tabs.count),
                  (1...64).contains(blocks.count), blocks.contains(where: { !$0.hidden }),
                  theme != nil, tabs.contains(where: { $0.id == defaultTabId }) else { return false }
            let tabIDs = Set(tabs.map(\.id))
            let whitespace = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{FEFF}"))
            func text(_ s: String, _ limit: Int, optional: Bool = false) -> Bool {
                s.unicodeScalars.count <= limit && (optional || !s.trimmingCharacters(in: whitespace).isEmpty) &&
                s.rangeOfCharacter(from: .newlines) == nil && !s.unicodeScalars.contains { $0.properties.generalCategory == .control }
            }
            func asset(_ s: String) -> Bool {
                s.isEmpty || (s.hasSuffix(".jpg") && s == s.lowercased() && UUID(uuidString: String(s.dropLast(4))) != nil)
            }
            func products(_ ids: [String]) -> Bool {
                ids.count <= 100 && Set(ids).count == ids.count &&
                ids.allSatisfy { $0 == $0.lowercased() && UUID(uuidString: $0) != nil }
            }
            for ids in [themes.map(\.id), tabs.map(\.id), blocks.map(\.id)] {
                guard ids.count == Set(ids).count,
                      ids.allSatisfy({ $0.range(of: #"\A[A-Za-z0-9_-]{1,48}\z"#, options: .regularExpression) != nil })
                else { return false }
            }
            for t in themes {
                guard text(t.name,40), (0...32).contains(t.radius),
                      [t.header, t.rail, t.canvas, t.ink, t.accent, t.tile].allSatisfy({ HomeColor($0) != nil })
                else { return false }
            }
            for tab in tabs {
                guard text(tab.en,40), text(tab.ta,40), products(tab.productIds), asset(tab.image) else { return false }
            }
            for b in blocks {
                let optional = b.kind != .text && (b.kind != .banner || !b.image.isEmpty)
                guard text(b.en,160,optional: optional), text(b.ta,160,optional: optional),
                      asset(b.image), products(b.productIds), (8...400).contains(b.size), (1...3).contains(b.columns),
                      Set(b.tabIds).count == b.tabIds.count, Set(b.tabIds).isSubset(of: tabIDs),
                      b.target.isEmpty || tabIDs.contains(b.target),
                      b.background.isEmpty || HomeColor(b.background) != nil,
                      b.foreground.isEmpty || HomeColor(b.foreground) != nil else { return false }
            }
            return blocks.filter { $0.kind == .tabs }.count <= 1 && blocks.filter { $0.kind == .search }.count <= 1
        }
    }

    let revision: Int
    let layout: Layout
    var valid: Bool { revision > 0 && revision <= Int32.max && layout.valid }

    // Generated from the very same default as the editor. It carries no product data.
    static let bundled: PublishedHome? = {
        guard let file = Bundle.main.url(forResource: "home-default", withExtension: "json"),
              let data = try? Data(contentsOf: file),
              let layout = try? JSONDecoder().decode(Layout.self, from: data), layout.valid else { return nil }
        return PublishedHome(revision: 0, layout: layout)
    }()
}

struct HomeColor {
    let color: Color
    let light: Bool
    init?(_ hex: String) {
        guard hex.utf8.count == 7, hex.first == "#", hex.dropFirst().allSatisfy(\.isHexDigit),
              let value = UInt32(hex.dropFirst(), radix: 16) else { return nil }
        let r = Double(value >> 16) / 255, g = Double(value >> 8 & 255) / 255, b = Double(value & 255) / 255
        color = Color(red: r, green: g, blue: b)
        func linear(_ x: Double) -> Double { x <= 0.04045 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4) }
        light = 0.2126 * linear(r) + 0.7152 * linear(g) + 0.0722 * linear(b) >= 0.211
    }
}
#endif
