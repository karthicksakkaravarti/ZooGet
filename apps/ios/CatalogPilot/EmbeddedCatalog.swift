#if ZOOGET_CATALOG_PILOT
import SwiftUI

/// An isolated shopping surface. The native app owns the session, navigation and basket.
struct EmbeddedCatalog: View {
    // The first embedded grid renders all cards. Keep larger inventories on the native lazy grid.
    static let maxCatalogSize = 60
    let model: StorefrontModel
    let language: Language
    let category: Category
    let active: Bool
    let onDetails: (Product) -> Void
    let fallback: () -> Void
    var winterPreview = false

    @State private var surfaceID = UUID().uuidString
    @State private var ready = false

    private func currentProduct(_ id: String, in snapshot: CatalogSnapshot) -> Product? {
        guard active, !model.checkoutLocked, !model.catalogRefreshFailed,
              let product = model.products.first(where: { $0.id == id }),
              category == .all || category == product.category,
              snapshot.session == model.account?.sessionID,
              snapshot.rows.contains(CatalogRow(product)) else { return nil }
        return product
    }

    var body: some View {
        let snapshot = CatalogSnapshot(model: model, language: language, category: category, active: active,
                                       winterPreview: winterPreview)
        ZStack {
            CatalogSurface(snapshot: snapshot, surfaceID: surfaceID, onReady: { ready = true },
                           onFailure: fallback, refresh: {
                guard active, !model.isRefreshingCatalog, !model.checkoutLocked,
                      snapshot.session == model.account?.sessionID else { return }
                Task { await model.loadCatalog() }
            }, details: { id in
                guard let product = currentProduct(id, in: snapshot) else { return }
                onDetails(product)
            }, favourite: { id in
                guard let product = currentProduct(id, in: snapshot) else { return }
                model.toggleFavourite(product)
            }) { id, delta in
                guard delta == 1 || delta == -1, let product = currentProduct(id, in: snapshot) else { return }
                let count = model.quantities[id] ?? 0
                guard (0...99).contains(count + delta) else { return }
                model.changeQuantity(for: product, by: delta)
            }
            .opacity(ready ? 1 : 0)
            .accessibilityHidden(!ready)
            if !ready { ProgressView(language.copy.loading) }
        }
        .task(id: surfaceID) {
            do { try await Task.sleep(for: .seconds(8)) } catch { return }
            if !ready { fallback() }
        }
    }
}

// An allowlist keeps private fields, order data and credentials out of JavaScript props.
private struct CatalogRow: Codable, Equatable {
    let id, slug, nameEn, nameTa, packSize, category: String
    let aliasesEn, aliasesTa: [String]
    let pricePaise: Int
    let printedMrpPaise: Int?
    let imageUrl, labelEn, labelTa, printedExpiry, printedBestBefore, expiryKind: String?

    init(_ p: Product) {
        id = p.id
        slug = p.slug ?? p.id
        nameEn = p.nameEn
        nameTa = p.nameTa
        aliasesEn = p.aliasesEn
        aliasesTa = p.aliasesTa
        packSize = p.packSize
        category = p.category.rawValue
        pricePaise = p.pricePaise
        printedMrpPaise = p.printedMRPPaise
        imageUrl = p.imageURL?.absoluteString
        labelEn = p.labelEn
        labelTa = p.labelTa
        printedExpiry = p.printedExpiry
        printedBestBefore = p.printedBestBefore
        expiryKind = p.expiryKind?.rawValue
    }
}

private struct CatalogSnapshot: Equatable {
    let session: UUID?
    let rows: [CatalogRow]
    let language: String
    let locked, allowSampleArt: Bool
    let winterPreview: Bool
    let quantities: [String: Int]
    let favouriteIDs: [String]
    #if ZOOGET_HOME_LAYOUT
    let publication: PublishedHome?
    let refreshing: Bool
    #endif

    @MainActor
    init(model: StorefrontModel, language: Language, category: Category, active: Bool, winterPreview: Bool) {
        session = model.account?.sessionID
        #if ZOOGET_HOME_LAYOUT
        publication = model.publishedHome
        refreshing = model.isRefreshingCatalog
        #endif
        if case .preview = model.configuration { self.winterPreview = winterPreview }
        else { self.winterPreview = false }
        rows = Product.filtered(model.products, category: category, search: "").map(CatalogRow.init)
        self.language = language.rawValue
        locked = !active || model.checkoutLocked || model.catalogRefreshFailed
        allowSampleArt = model.products.contains { $0.samplePhoto(for: model.configuration) != nil }
        let saved = model.favouriteIDs
        favouriteIDs = rows.map(\.id).filter { saved.contains($0) }
        let counts = model.quantities
        quantities = rows.reduce(into: [:]) { $0[$1.id] = counts[$1.id] }
    }
}

private struct CatalogSurface: UIViewRepresentable {
    let snapshot: CatalogSnapshot
    let surfaceID: String
    let onReady: () -> Void
    let onFailure: () -> Void
    let refresh: () -> Void
    let details: (String) -> Void
    let favourite: (String) -> Void
    let change: (String, Int) -> Void

    final class Coordinator {
        var previous: CatalogSnapshot?
        #if ZOOGET_HOME_LAYOUT
        var design: [String: Any]?
        #endif
        var revision = UUID().uuidString
    }

    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeUIView(context: Context) -> ZGCatalogView { ZGCatalogView(frame: .zero) }

    func updateUIView(_ view: ZGCatalogView, context: Context) {
        let coordinator = context.coordinator
        guard snapshot != coordinator.previous else { return }
        // Retain the revision on quantity and favourite updates so rapid taps reach the native model.
        if let old = coordinator.previous,
           old.rows != snapshot.rows || old.locked != snapshot.locked || old.language != snapshot.language ||
           old.session != snapshot.session || old.winterPreview != snapshot.winterPreview {
            coordinator.revision = UUID().uuidString
        }
        #if ZOOGET_HOME_LAYOUT
        if coordinator.previous?.publication != snapshot.publication {
            coordinator.revision = UUID().uuidString
            guard let publication = snapshot.publication, let data = try? JSONEncoder().encode(publication.layout),
                  let layout = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                DispatchQueue.main.async { onFailure() }
                return
            }
            coordinator.design = layout
        }
        #endif
        coordinator.previous = snapshot
        let revision = coordinator.revision
        view.onReady = { surface, version in
            guard surface == surfaceID, version == revision else { return }
            onReady()
        }
        view.onFailure = { surface in if surface == surfaceID { onFailure() } }
        #if ZOOGET_HOME_LAYOUT
        view.onRefresh = { surface, version in
            guard surface == surfaceID, version == revision, !snapshot.locked else { return }
            refresh()
        }
        #endif
        view.onDetails = { surface, version, id in
            guard surface == surfaceID, version == revision, !snapshot.locked else { return }
            details(id)
        }
        view.onFavourite = { surface, version, id in
            guard surface == surfaceID, version == revision, !snapshot.locked else { return }
            favourite(id)
        }
        view.onDelta = { surface, version, id, delta in
            guard surface == surfaceID, version == revision, !snapshot.locked else { return }
            change(id, delta)
        }
        guard let data = try? JSONEncoder().encode(snapshot.rows),
              let rows = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            DispatchQueue.main.async { onFailure() }
            return
        }
        var properties: [String: Any] = [
            "surfaceID": surfaceID, "revision": revision, "language": snapshot.language,
            "products": rows, "quantities": snapshot.quantities,
            "favouriteIDs": snapshot.favouriteIDs,
            "winterPreview": snapshot.winterPreview,
            "locked": snapshot.locked, "allowSampleArt": snapshot.allowSampleArt
        ]
        #if ZOOGET_HOME_LAYOUT
        properties["homeLayout"] = coordinator.design
        properties["homeRevision"] = snapshot.publication?.revision
        properties["homeRefreshing"] = snapshot.refreshing
        #endif
        view.apply(properties: properties)
    }

    static func dismantleUIView(_ view: ZGCatalogView, coordinator: Coordinator) {
        view.invalidate()
    }
}
#endif
