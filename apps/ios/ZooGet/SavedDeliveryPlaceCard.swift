import SwiftUI

extension SavedDeliveryPlace.Label {
    func title(_ language: Language) -> String {
        switch self {
        case .home: language == .english ? "Home" : "வீடு"
        case .work: language == .english ? "Work" : "வேலை"
        case .other: language == .english ? "Other" : "மற்றவை"
        }
    }

    var symbol: String {
        switch self {
        case .home: "house.fill"
        case .work: "briefcase.fill"
        case .other: "mappin.and.ellipse"
        }
    }
}

struct SavedDeliveryPlaceCard: View {
    let place: SavedDeliveryPlace
    let language: Language
    let isSelected: Bool
    let onSelect: () -> Void
    var onEdit: (() -> Void)? = nil
    var onRemove: (() -> Void)? = nil
    var onPin: (() -> Void)? = nil

    private var title: String { place.label.title(language) }
    private var english: Bool { language == .english }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button(action: onSelect) {
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: place.label.symbol)
                        .font(.headline)
                        .frame(width: 40, height: 40)
                        .background(Brand.goldWash, in: .rect(cornerRadius: 13))
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 5) {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text(title).font(.headline)
                            if place.isPinned {
                                Image(systemName: "pin.fill")
                                    .font(.footnote)
                                    .accessibilityLabel(english ? "Pinned" : "முதலில் உள்ளது")
                            }
                        }
                        Text(verbatim: place.destination.addressLine)
                            .font(.subheadline.weight(.medium))
                        Text(verbatim: place.destination.landmark)
                            .font(.footnote)
                            .foregroundStyle(Brand.muted)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .multilineTextAlignment(.leading)
                    .privacySensitive()
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "chevron.right")
                        .font(isSelected ? .title3 : .subheadline.bold())
                        .foregroundStyle(isSelected ? Brand.navy : Brand.muted)
                        .accessibilityHidden(true)
                }
                .padding(15)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(isSelected ? .isSelected : [])
            .accessibilityHint(english ? "Check delivery at this address" : "இந்த முகவரிக்கு விநியோகம் கிடைக்குமா எனச் சரிபார்")
            .accessibilityIdentifier("delivery-select-\(place.id.uuidString)")
            if onPin != nil || onEdit != nil || onRemove != nil {
                Divider().padding(.horizontal, 15)
                HStack(spacing: 8) {
                    if let onPin {
                        let label = place.isPinned
                            ? (english ? "Unpin" : "முன்னுரிமையை நீக்கு")
                            : (english ? "Pin to top" : "முதலில் வை")
                        Button(action: onPin) {
                            Label(label, systemImage: place.isPinned ? "pin.slash" : "pin")
                                .font(.footnote.weight(.semibold))
                                .frame(minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .accessibilityLabel("\(label), \(title)")
                        .accessibilityIdentifier("delivery-pin-\(place.id.uuidString)")
                    }
                    Spacer(minLength: 0)
                    if let onEdit {
                        Button(action: onEdit) {
                            Image(systemName: "pencil")
                                .frame(width: 44, height: 44)
                                .contentShape(Rectangle())
                        }
                        .accessibilityLabel("\(language.deliveryAddressCopy.editAddress), \(title)")
                        .accessibilityIdentifier("delivery-edit-\(place.id.uuidString)")
                    }
                    if let onRemove {
                        Button(role: .destructive, action: onRemove) {
                            Image(systemName: "trash")
                                .foregroundStyle(Color.red)
                                .frame(width: 44, height: 44)
                                .contentShape(Rectangle())
                        }
                        .accessibilityLabel("\(english ? "Remove address" : "முகவரியை நீக்கு"), \(title)")
                        .accessibilityIdentifier("delivery-remove-\(place.id.uuidString)")
                    }
                }
                .buttonStyle(.plain)
                .padding(.leading, 18)
                .padding(.trailing, 6)
                .padding(.vertical, 2)
            }
        }
        .foregroundStyle(Brand.navy)
        .background(.white, in: .rect(cornerRadius: 20))
        .overlay {
            RoundedRectangle(cornerRadius: 20)
                .strokeBorder(isSelected ? Brand.gold : Brand.line, lineWidth: isSelected ? 2 : 1)
                .allowsHitTesting(false)
        }
    }
}
