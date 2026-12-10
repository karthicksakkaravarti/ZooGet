import SwiftUI

struct BasketView: View {
    @Environment(\.dismiss) private var dismiss
    let model: StorefrontModel
    let language: Language

    private var labels: StorefrontCopy { language.copy }

    var body: some View {
        NavigationStack {
            List {
                if model.basket.isEmpty {
                    Text(labels.emptyBasket)
                        .foregroundStyle(Brand.muted)
                }
                ForEach(model.basket) { line in
                    basketRow(line)
                }
                if !model.basket.isEmpty {
                    LabeledContent(labels.subtotal, value: language.price(model.subtotal))
                        .font(.body.weight(.semibold))
                        .accessibilityIdentifier("basket-subtotal")
                }
                Text(labels.orderingPaused)
                    .font(.footnote)
                    .foregroundStyle(Brand.muted)
            }
            .scrollContentBackground(.hidden)
            .background(Brand.cream)
            .foregroundStyle(Brand.navy)
            .navigationTitle(labels.basket)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(labels.close) { dismiss() }
                        .accessibilityIdentifier("close-basket")
                }
            }
        }
        .tint(Brand.navy)
    }

    private func basketRow(_ line: BasketLine) -> some View {
        let name = language.productName(line.product)
        return VStack(alignment: .leading, spacing: 6) {
            Text(name).font(.headline)
            Text(line.product.packSize).font(.subheadline).foregroundStyle(Brand.muted)
            HStack {
                Text(language.price(line.product.pricePaise * line.quantity))
                    .font(.headline)
                Spacer()
                Button {
                    model.changeQuantity(for: line.product, by: -1)
                } label: {
                    Image(systemName: "minus")
                }
                .buttonStyle(Brand.Action(fill: Brand.goldWash))
                .accessibilityLabel("\(labels.remove) \(name)")
                .accessibilityIdentifier("remove-\(line.product.id)")
                Text(line.quantity, format: .number)
                    .monospacedDigit()
                    .accessibilityIdentifier("quantity-\(line.product.id)")
                Button {
                    model.changeQuantity(for: line.product, by: 1)
                } label: {
                    Image(systemName: "plus")
                }
                .buttonStyle(Brand.Action(fill: Brand.goldWash))
                .disabled(line.quantity >= 99)
                .accessibilityLabel("\(labels.add) \(name)")
            }
        }
        .padding(.vertical, 4)
    }
}
