import MapKit
import SwiftUI

struct DeliveryAddressDraft: Hashable {
    static let cityCenter = CLLocationCoordinate2D(latitude: 9.37, longitude: 78.83)

    private let id = UUID()
    let place: SavedDeliveryPlace?
    let coordinate: CLLocationCoordinate2D
    let searchTitle: String?

    init(place: SavedDeliveryPlace? = nil, result: DeliverySearchResult? = nil,
         coordinate: CLLocationCoordinate2D? = nil) {
        self.place = place
        self.coordinate = place?.destination.coordinate ?? result?.coordinate ?? coordinate ?? Self.cityCenter
        searchTitle = result?.title
    }

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

struct DeliveryAddressEditor: View {
    private enum Field { case address, landmark }
    private enum Action { case locate, save }

    @Environment(\.dynamicTypeSize) private var typeSize
    @FocusState private var focusedField: Field?
    @State private var pin: DeliveryPin
    @State private var addressLine: String
    @State private var landmark: String
    @State private var label: SavedDeliveryPlace.Label
    @State private var expanded = false
    @State private var action: Action?
    @State private var feedback: String?

    let model: StorefrontModel
    let language: Language
    let draft: DeliveryAddressDraft
    let finish: () -> Void

    init(model: StorefrontModel, language: Language, draft: DeliveryAddressDraft, finish: @escaping () -> Void) {
        self.model = model
        self.language = language
        self.draft = draft
        self.finish = finish
        _pin = State(initialValue: DeliveryPin(draft.coordinate))
        _addressLine = State(initialValue: draft.place?.destination.addressLine ?? "")
        _landmark = State(initialValue: draft.place?.destination.landmark ?? "")
        _label = State(initialValue: draft.place?.label ?? .home)
    }

    private var english: Bool { language == .english }
    private var copy: DeliveryAddressCopy { language.deliveryAddressCopy }
    private var destination: DeliveryDestination? {
        DeliveryDestination(addressLine: addressLine, landmark: landmark, coordinate: pin.coordinate)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if let title = draft.searchTitle {
                    Label(title, systemImage: "magnifyingglass")
                        .font(.subheadline.weight(.semibold))
                        .privacySensitive()
                }
                Text(copy.pinHint).font(.subheadline).foregroundStyle(Brand.muted)
                map
                if action == .locate {
                    ProgressView(copy.locating).frame(maxWidth: .infinity)
                } else {
                    Button {
                        focusedField = nil
                        feedback = nil
                        action = .locate
                    } label: {
                        Label(copy.useLocation, systemImage: "location.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(Brand.Action(fill: Brand.goldWash))
                    .disabled(!model.canEditDeliveryAddress)
                    .accessibilityIdentifier("use-device-delivery-location")
                }
                addressField(copy.addressLine, text: $addressLine, field: .address, identifier: "delivery-address-line")
                addressField(copy.landmark, text: $landmark, field: .landmark, identifier: "delivery-landmark")
                labelPicker
                if let feedback {
                    DeliveryAddressFeedback(message: feedback, language: language,
                                            showSettings: model.locationStatus == .permissionDenied)
                } else if !addressLine.isEmpty, !landmark.isEmpty, destination == nil {
                    DeliveryAddressFeedback(message: copy.invalid, language: language)
                }
            }
            .disabled(action != nil)
            .padding(18)
            .frame(maxWidth: 590)
            .frame(maxWidth: .infinity)
        }
        .safeAreaInset(edge: .bottom) { confirmation }
        .scrollDismissesKeyboard(.interactively)
        .background(Brand.cream.ignoresSafeArea())
        .navigationTitle(draft.place == nil ? copy.title : copy.editAddress)
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(action != nil)
        .interactiveDismissDisabled(action != nil)
        .task(id: action) {
            guard let action else { return }
            await perform(action)
        }
        .fullScreenCover(isPresented: $expanded) {
            FullDeliveryMap(coordinate: pin.coordinate, language: language) { coordinate in
                pin = DeliveryPin(coordinate)
                feedback = nil
            }
        }
    }

    private var map: some View {
        DeliveryPinMap(pin: $pin, language: language)
            .containerRelativeFrame(.vertical) { height, _ in
                min(240, max(158, height * 0.34))
            }
            .clipShape(.rect(cornerRadius: 18))
            .overlay(alignment: .topTrailing) {
                Button {
                    focusedField = nil
                    expanded = true
                } label: {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .font(.headline)
                        .frame(width: 44, height: 44)
                        .background(.white, in: Circle())
                        .shadow(color: .black.opacity(0.13), radius: 4, y: 1)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(english ? "Expand map" : "வரைபடத்தை விரிவாக்கு")
                .accessibilityIdentifier("expand-delivery-map")
                .padding(10)
            }
    }

    private var confirmation: some View {
        Button {
            focusedField = nil
            feedback = nil
            action = .save
        } label: {
            Group {
                if action == .save { ProgressView(copy.checking) }
                else { Text(copy.confirm) }
            }
            .frame(maxWidth: .infinity, minHeight: 34)
        }
        .buttonStyle(Brand.Action())
        .disabled(action != nil || !model.canEditDeliveryAddress || destination == nil)
        .accessibilityIdentifier("confirm-delivery-address")
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .frame(maxWidth: 590)
        .frame(maxWidth: .infinity)
        .background(.white)
    }

    private var labelPicker: some View {
        let layout = typeSize >= .xLarge || !english
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(spacing: 8))
        return VStack(alignment: .leading, spacing: 8) {
            Text(english ? "Save as" : "முகவரி வகை")
                .font(.subheadline.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            layout {
                ForEach(SavedDeliveryPlace.Label.allCases, id: \.self) { option in
                    let selected = option == label
                    Button {
                        focusedField = nil
                        label = option
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: option.symbol).accessibilityHidden(true)
                            Text(option.title(language))
                        }
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 6)
                        .frame(maxWidth: .infinity, minHeight: 46)
                        .foregroundStyle(selected ? .white : Brand.navy)
                        .background(selected ? Brand.navy : .white, in: .rect(cornerRadius: 14))
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .accessibilityIdentifier("delivery-label-\(option.rawValue)")
                }
            }
        }
    }

    private func addressField(_ title: String, text: Binding<String>, field: Field, identifier: String) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(title).font(.subheadline.weight(.semibold)).accessibilityHidden(true)
            TextField(title, text: text, prompt: Text(""))
                .textContentType(field == .address ? .streetAddressLine1 : nil)
                .padding(14)
                .background(.white, in: .rect(cornerRadius: 14))
                .overlay {
                    RoundedRectangle(cornerRadius: 14)
                        .strokeBorder(focusedField == field ? Brand.gold : Brand.line)
                        .allowsHitTesting(false)
                }
                .focused($focusedField, equals: field)
                .submitLabel(field == .address ? .next : .done)
                .onSubmit { focusedField = field == .address ? .landmark : nil }
                .accessibilityIdentifier(identifier)
                .privacySensitive()
        }
    }

    private func perform(_ requested: Action) async {
        defer { action = nil }
        switch requested {
        case .locate:
            guard let coordinate = await model.suggestedDeliveryCoordinate() else {
                feedback = model.locationStatus == .permissionDenied ? copy.denied : copy.locationFailed
                return
            }
            if !Task.isCancelled { pin = DeliveryPin(coordinate) }
        case .save:
            guard let destination else { return }
            let status = await model.saveDeliveryPlace(destination, label: label, editing: draft.place?.id)
            guard !Task.isCancelled else { return }
            switch status {
            case .inside, .outside: finish()
            default: feedback = model.deliveryPlaceStorageFailed ? copy.storageFailed : copy.failed
            }
        }
    }
}

private struct DeliveryPin {
    var coordinate: CLLocationCoordinate2D
    var camera: MapCameraPosition

    init(_ coordinate: CLLocationCoordinate2D) {
        self.coordinate = coordinate
        camera = .region(MKCoordinateRegion(center: coordinate, latitudinalMeters: 850, longitudinalMeters: 850))
    }

    mutating func nudge(east: Double = 0, north: Double = 0) {
        let start = MKMapPoint(coordinate)
        let scale = MKMapPointsPerMeterAtLatitude(coordinate.latitude)
        let point = MKMapPoint(x: start.x + east * scale, y: start.y - north * scale)
        guard CLLocationCoordinate2DIsValid(point.coordinate) else { return }
        self = DeliveryPin(point.coordinate)
    }
}

private struct DeliveryPinMap: View {
    @Binding var pin: DeliveryPin
    let language: Language

    private var english: Bool { language == .english }

    var body: some View {
        Map(position: $pin.camera, interactionModes: [.pan, .zoom]) {}
            .onMapCameraChange(frequency: .continuous) { update in
                pin.coordinate = update.camera.centerCoordinate
            }
            .overlay {
                Image(systemName: "mappin.and.ellipse")
                    .font(.system(size: 38, weight: .bold))
                    .foregroundStyle(Brand.navy, Brand.gold)
                    .shadow(color: .white, radius: 2)
                    .shadow(color: .black.opacity(0.25), radius: 2, y: 1)
                    .offset(y: -14)
                    .accessibilityHidden(true)
                    .allowsHitTesting(false)
            }
            .privacySensitive()
            .accessibilityLabel(language.deliveryAddressCopy.mapLabel)
            .accessibilityHint(language.deliveryAddressCopy.pinHint)
            .accessibilityAction(named: Text(english ? "Move 10 meters north" : "10 மீட்டர் வடக்கே நகர்த்து")) {
                pin.nudge(north: 10)
            }
            .accessibilityAction(named: Text(english ? "Move 10 meters south" : "10 மீட்டர் தெற்கே நகர்த்து")) {
                pin.nudge(north: -10)
            }
            .accessibilityAction(named: Text(english ? "Move 10 meters east" : "10 மீட்டர் கிழக்கே நகர்த்து")) {
                pin.nudge(east: 10)
            }
            .accessibilityAction(named: Text(english ? "Move 10 meters west" : "10 மீட்டர் மேற்கே நகர்த்து")) {
                pin.nudge(east: -10)
            }
            .accessibilityIdentifier("delivery-pin-map")
    }
}

private struct FullDeliveryMap: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var pin: DeliveryPin
    let language: Language
    let usePin: (CLLocationCoordinate2D) -> Void

    init(coordinate: CLLocationCoordinate2D, language: Language, usePin: @escaping (CLLocationCoordinate2D) -> Void) {
        _pin = State(initialValue: DeliveryPin(coordinate))
        self.language = language
        self.usePin = usePin
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                DeliveryPinMap(pin: $pin, language: language)
                VStack(spacing: 12) {
                    Text(language.deliveryAddressCopy.pinHint)
                        .font(.subheadline)
                        .foregroundStyle(Brand.muted)
                    Button {
                        usePin(pin.coordinate)
                        dismiss()
                    } label: {
                        Text(language == .english ? "Use this pin" : "இந்த இடத்தைப் பயன்படுத்து")
                            .frame(maxWidth: .infinity, minHeight: 34)
                    }
                    .buttonStyle(Brand.Action())
                    .accessibilityIdentifier("apply-delivery-pin")
                }
                .padding(18)
            }
            .navigationTitle(language.deliveryAddressCopy.mapLabel)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(language.copy.close) { dismiss() }
                        .accessibilityIdentifier("close-delivery-pin")
                }
            }
            .background(Brand.cream.ignoresSafeArea())
        }
        .tint(Brand.navy)
        .opacity(scenePhase == .active ? 1 : 0)
        .accessibilityHidden(scenePhase != .active)
    }
}
