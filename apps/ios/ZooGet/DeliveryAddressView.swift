import MapKit
import SwiftUI

struct DeliveryAddressView: View {
    private enum Field { case address, landmark }

    @Environment(\.dismiss) private var dismiss
    @FocusState private var focusedField: Field?
    @State private var position: MapCameraPosition
    @State private var pin: CLLocationCoordinate2D
    @State private var addressLine: String
    @State private var landmark: String
    @State private var isLocating = false
    @State private var isChecking = false
    @State private var message: String?
    let model: StorefrontModel
    let language: Language

    init(model: StorefrontModel, language: Language) {
        let saved = model.selectedDeliveryAddress
        let center = saved?.coordinate ?? CLLocationCoordinate2D(latitude: 9.37, longitude: 78.83)
        _position = State(initialValue: Self.camera(at: center))
        _pin = State(initialValue: center)
        _addressLine = State(initialValue: saved?.addressLine ?? "")
        _landmark = State(initialValue: saved?.landmark ?? "")
        self.model = model
        self.language = language
    }

    private var copy: DeliveryAddressCopy { language.deliveryAddressCopy }
    private var destination: DeliveryDestination? {
        DeliveryDestination(addressLine: addressLine, landmark: landmark, coordinate: pin)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text(copy.pinHint)
                        .font(.callout)
                        .foregroundStyle(Brand.muted)
                    pinMap
                    Button {
                        Task { await locate() }
                    } label: {
                        if isLocating {
                            ProgressView(copy.locating)
                        } else {
                            Label(copy.useLocation, systemImage: "location")
                        }
                    }
                    .buttonStyle(Brand.Action(fill: Brand.goldWash))
                    .disabled(isLocating)
                    .accessibilityIdentifier("use-device-delivery-location")

                    addressField(copy.addressLine, text: $addressLine, field: .address, identifier: "delivery-address-line")
                    addressField(copy.landmark, text: $landmark, field: .landmark, identifier: "delivery-landmark")
                    if let note = message ?? validationMessage {
                        Label(note, systemImage: "info.circle")
                            .font(.footnote.weight(.medium))
                            .accessibilityIdentifier("delivery-address-feedback")
                    }
                    Button {
                        guard let destination else { return }
                        Task { await verify(destination) }
                    } label: {
                        if isChecking {
                            ProgressView(copy.checking)
                        } else {
                            Text(copy.confirm).frame(maxWidth: .infinity)
                        }
                    }
                    .buttonStyle(Brand.Action())
                    .disabled(isLocating || destination == nil)
                    .accessibilityIdentifier("confirm-delivery-address")
                }
                .disabled(isChecking)
                .frame(maxWidth: 580)
                .padding(20)
                .frame(maxWidth: .infinity)
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle(copy.title)
            .navigationBarTitleDisplayMode(.inline)
            .background(Brand.cream.ignoresSafeArea())
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(language.copy.close) { dismiss() }
                        .disabled(isChecking)
                        .accessibilityIdentifier("close-delivery-address")
                }
            }
        }
        .foregroundStyle(Brand.navy)
        .tint(Brand.navy)
        .interactiveDismissDisabled(isChecking)
    }

    private var pinMap: some View {
        Map(position: $position, interactionModes: [.pan, .zoom]) {}
            .onMapCameraChange(frequency: .continuous) { update in
                pin = update.camera.centerCoordinate
            }
            .overlay {
                Image(systemName: "mappin.circle.fill")
                    .font(.system(size: 34, weight: .bold))
                    .foregroundStyle(Brand.gold, Brand.navy)
                    .shadow(color: .black.opacity(0.24), radius: 2, y: 1)
                    .offset(y: -17)
                    .accessibilityHidden(true)
                    .allowsHitTesting(false)
            }
            .frame(height: 245)
            .clipShape(.rect(cornerRadius: 16))
            .accessibilityLabel(copy.mapLabel)
    }

    private var validationMessage: String? {
        guard !addressLine.isEmpty, !landmark.isEmpty, destination == nil else { return nil }
        return copy.invalid
    }

    private func addressField(_ title: String, text: Binding<String>, field: Field, identifier: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.subheadline.weight(.semibold)).accessibilityHidden(true)
            TextField(title, text: text, prompt: Text(""))
                .textContentType(field == .address ? .streetAddressLine1 : nil)
                .padding(13)
                .background(.white, in: RoundedRectangle(cornerRadius: 12))
                .overlay {
                    RoundedRectangle(cornerRadius: 12).strokeBorder(Brand.line).allowsHitTesting(false)
                }
                .focused($focusedField, equals: field)
                .submitLabel(field == .address ? .next : .done)
                .onSubmit { focusedField = field == .address ? .landmark : nil }
                .accessibilityIdentifier(identifier)
                .privacySensitive()
        }
    }

    private func locate() async {
        guard !isLocating else { return }
        focusedField = nil
        message = nil
        isLocating = true
        defer { isLocating = false }
        guard let current = await model.suggestedDeliveryCoordinate() else {
            message = copy.moveMap
            return
        }
        pin = current
        position = Self.camera(at: current)
    }

    private func verify(_ destination: DeliveryDestination) async {
        guard !isChecking else { return }
        focusedField = nil
        message = nil
        isChecking = true
        defer { isChecking = false }
        switch await model.validateDeliveryAddress(destination) {
        case .inside:
            dismiss()
        case .outside:
            message = copy.outside
        default:
            message = copy.failed
        }
    }

    private static func camera(at coordinate: CLLocationCoordinate2D) -> MapCameraPosition {
        .region(MKCoordinateRegion(
            center: coordinate,
            latitudinalMeters: 1050,
            longitudinalMeters: 1050
        ))
    }
}

struct DeliveryAddressLines: View {
    let addressLine: String
    let landmark: String
    let language: Language

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(addressLine).font(.subheadline.weight(.semibold))
            Text("\(language.deliveryAddressCopy.landmark) · \(landmark)").font(.footnote)
        }
        .privacySensitive()
    }
}

struct DeliveryAddressCopy {
    let title: String
    let setAddress: String
    let editAddress: String
    let addressLine: String
    let landmark: String
    let confirm: String
    let pinHint: String
    let mapLabel: String
    let locating: String
    let useLocation: String
    let checking: String
    let moveMap: String
    let outside: String
    let failed: String
    let invalid: String
}

extension Language {
    var deliveryAddressCopy: DeliveryAddressCopy {
        switch self {
        case .english:
            DeliveryAddressCopy(
                title: "Delivery address", setAddress: "Set delivery address", editAddress: "Edit delivery address",
                addressLine: "House number and street", landmark: "Nearby landmark", confirm: "Confirm delivery address",
                pinHint: "Move the map until the pin marks your drop-off spot.",
                mapLabel: "Delivery pin map", locating: "Finding location…", useLocation: "Use my location",
                checking: "Checking delivery area…", moveMap: "Move the map to set your pin.",
                outside: "This pin is outside the delivery area. Move it within Ramanathapuram city center.",
                failed: "We couldn’t check this address. Try again.",
                invalid: "Enter a house number and street (up to 160 characters) and a landmark (up to 120)."
            )
        case .tamil:
            DeliveryAddressCopy(
                title: "விநியோக முகவரி", setAddress: "விநியோக முகவரியைச் சேர்", editAddress: "விநியோக முகவரியை மாற்று",
                addressLine: "வீட்டு எண் மற்றும் தெரு", landmark: "அருகிலுள்ள அடையாளம்",
                confirm: "விநியோக முகவரியை உறுதிசெய்",
                pinHint: "பொருட்களைப் பெறும் இடத்தில் முள் இருக்குமாறு வரைபடத்தை நகர்த்தவும்.",
                mapLabel: "விநியோக இட வரைபடம்", locating: "இடம் தேடப்படுகிறது…", useLocation: "எனது இருப்பிடத்தைப் பயன்படுத்து",
                checking: "விநியோகப் பகுதி சரிபார்க்கப்படுகிறது…", moveMap: "முள்ளை வைக்க வரைபடத்தை நகர்த்தவும்.",
                outside: "இந்த இடம் விநியோகப் பகுதிக்கு வெளியே உள்ளது. இராமநாதபுரம் நகர மையத்திற்குள் முள்ளை நகர்த்தவும்.",
                failed: "முகவரியைச் சரிபார்க்க முடியவில்லை. மீண்டும் முயற்சிக்கவும்.",
                invalid: "வீட்டு எண், தெருவை 160 எழுத்துகளுக்குள்ளும் அடையாளத்தை 120 எழுத்துகளுக்குள்ளும் உள்ளிடவும்."
            )
        }
    }
}
