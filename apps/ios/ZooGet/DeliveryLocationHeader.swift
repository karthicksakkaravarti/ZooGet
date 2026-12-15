import SwiftUI

struct DeliveryLocationHeader: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let model: StorefrontModel
    let language: Language
    let outside: Bool
    var onColor = false
    let open: () -> Void

    private var english: Bool { language == .english }
    private var title: String {
        if outside { return english ? "Outside our area" : "எல்லைக்கு வெளியே" }
        if let place = model.selectedDeliveryPlace {
            return place.label == .other ? (english ? "Delivery address" : "விநியோக முகவரி") : place.label.title(language)
        }
        return english ? "Set location" : "இடத்தைத் தேர்ந்தெடு"
    }

    var body: some View {
        Button(action: open) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 5) {
                    Image("StorePin").resizable().scaledToFit()
                        .frame(width: 13, height: 17)
                    Image("Wordmark").renderingMode(onColor ? .template : .original).resizable().scaledToFit().frame(width: 54)
                    if model.locationStatus == .inside {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.caption)
                            .accessibilityLabel(english ? "Delivery available" : "விநியோகம் கிடைக்கும்")
                    }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(model.locationStatus == .inside
                                    ? (english ? "ZooGet delivery available" : "ZooGet விநியோகம் கிடைக்கும்") : "ZooGet")
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(title)
                        .font(.title3.weight(.heavy))
                        .fixedSize(horizontal: false, vertical: true)
                    Image(systemName: "chevron.down").font(.footnote.bold()).accessibilityHidden(true)
                }
                if outside {
                    Text(english ? "Change location" : "இடத்தை மாற்று")
                } else if let place = model.selectedDeliveryPlace {
                    Text(verbatim: place.destination.addressLine)
                        .lineLimit(typeSize.isAccessibilitySize ? nil : 1)
                        .privacySensitive()
                } else {
                    Text(language.copy.area).lineLimit(typeSize.isAccessibilitySize ? nil : 2)
                }
            }
            .font(.subheadline)
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!model.canEditDeliveryAddress)
        .accessibilityHint(language.deliveryAddressCopy.editAddress)
        .accessibilityIdentifier("open-delivery-address")
    }
}

struct DeliveryAreaNotice: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var rechecking: UUID?
    @State private var feedback: String?
    let model: StorefrontModel
    let language: Language
    let open: () -> Void
    let onRecovery: () -> Void

    private var english: Bool { language == .english }

    var body: some View {
        VStack(spacing: 16) {
            VStack(spacing: 9) {
                Text(english ? "We don’t deliver here yet" : "இந்த இடத்திற்கு இன்னும் விநியோகம் இல்லை")
                    .font(.title.weight(.heavy))
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("outside-delivery-title")
                Text(english ? "Choose a location in Ramanathapuram city center." :
                        "இராமநாதபுரம் நகர மையத்தில் ஓர் இடத்தைத் தேர்ந்தெடுங்கள்.")
                    .font(.callout)
                    .foregroundStyle(Brand.muted)
            }
            .fixedSize(horizontal: false, vertical: true)
            .multilineTextAlignment(.center)
            Image("DeliveryArea").resizable().scaledToFit()
                .frame(maxWidth: 308)
                .accessibilityHidden(true)
            Button(action: open) {
                Label(english ? "Choose another location" : "வேறு இடத்தைத் தேர்ந்தெடு",
                      systemImage: "location.fill")
                    .frame(maxWidth: .infinity, minHeight: 34)
            }
            .buttonStyle(Brand.Action())
            .disabled(!model.canEditDeliveryAddress)
            .accessibilityIdentifier("change-outside-location")
        }
        .padding(.horizontal, 10).padding(.vertical, 12)
        if !model.savedDeliveryPlaces.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text(english ? "Your saved addresses" : "சேமித்த முகவரிகள்")
                    .font(.title3.bold())
                    .accessibilityAddTraits(.isHeader)
                ForEach(model.savedDeliveryPlaces.prefix(2)) { place in
                    SavedDeliveryPlaceCard(place: place, language: language, isSelected: false) {
                        guard rechecking == nil else { return }
                        rechecking = place.id
                        feedback = nil
                        Task {
                            let result = await model.selectDeliveryPlace(place.id)
                            rechecking = nil
                            if result == .inside { onRecovery() }
                            else if result == .outside { feedback = language.deliveryAddressCopy.outside }
                            else { feedback = language.deliveryAddressCopy.failed }
                        }
                    }
                    .disabled(rechecking != nil || !model.canEditDeliveryAddress)
                    .overlay(alignment: .trailing) {
                        if rechecking == place.id {
                            ProgressView().padding(10).background(.white, in: Circle())
                                .padding(.trailing, 5)
                                .accessibilityLabel(language.deliveryAddressCopy.checking)
                        }
                    }
                }
                if let feedback {
                    Label(feedback, systemImage: "info.circle").font(.footnote.weight(.medium))
                }
                Button(action: open) {
                    Label(english ? "View all addresses" : "எல்லா முகவரிகளையும் பார்",
                          systemImage: "list.bullet")
                        .font(.subheadline.bold()).frame(maxWidth: .infinity, minHeight: 44)
                }
                .disabled(!model.canEditDeliveryAddress)
                .accessibilityIdentifier("view-saved-places")
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: rechecking)
        }
    }
}
