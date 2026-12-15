import SwiftUI

extension DeliveryWorkModel {
    var controlsBusy: Bool { isRefreshing || isConfirming || isUpdatingActivity || account.isBusy }
    var accessDenied: Bool { refreshFailure == .forbidden || refreshFailure == .sessionExpired }
}

extension View {
    func deliveryContent() -> some View {
        self
            .foregroundStyle(Brand.navy)
            .frame(maxWidth: 560)
            .padding(18)
            .frame(maxWidth: .infinity, alignment: .top)
    }

    func deliveryPanel() -> some View {
        self
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.white, in: .rect(cornerRadius: 20))
            .overlay { RoundedRectangle(cornerRadius: 20).strokeBorder(Brand.line).allowsHitTesting(false) }
    }
}

struct DeliveryRefreshButton: View {
    let model: DeliveryWorkModel

    var body: some View {
        Button {
            Task { await model.refresh() }
        } label: {
            Label("Refresh deliveries", systemImage: "arrow.clockwise")
        }
        .disabled(model.controlsBusy)
        .accessibilityIdentifier("delivery-refresh")
    }
}

struct DeliveryDashboardHero: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.locale) private var locale
    let model: DeliveryWorkModel
    let openActive: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .center, spacing: 13) {
                Image("DeliveryMark")
                    .resizable().scaledToFit()
                    .frame(width: 56, height: 56)
                    .clipShape(.rect(cornerRadius: 15))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: "ZooGet Delivery")
                        .font(.title3.bold())
                        .accessibilityAddTraits(.isHeader)
                    Text("Ramanathapuram city center")
                        .font(.subheadline)
                        .foregroundStyle(Brand.goldWash)
                }
            }
            if !model.isPaidPilot, model.refreshFailure == nil, let activity = model.activity {
                Divider().overlay(.white.opacity(0.28))
                let layout = typeSize >= .xLarge || locale.language.languageCode?.identifier == "ta"
                    ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
                    : AnyLayout(HStackLayout(spacing: 12))
                layout {
                    Label {
                        Text(activity.isAvailable ? LocalizedStringKey("Available") : "Unavailable")
                            .font(.headline)
                    } icon: {
                        Image(systemName: activity.isAvailable ? "checkmark.circle.fill" : "pause.circle.fill")
                            .foregroundStyle(Brand.gold)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Button {
                        Task { await model.setAvailable(!activity.isAvailable) }
                    } label: {
                        Text(activity.isAvailable ? LocalizedStringKey("Pause") : "I’m available")
                    }
                    .buttonStyle(Brand.Action(fill: activity.isAvailable ? Brand.goldWash : Brand.gold))
                    .disabled(model.controlsBusy || model.pendingActivity != nil)
                    .accessibilityHint("Tell the hub if you’re available. The hub assigns deliveries.")
                    .accessibilityIdentifier("delivery-availability")
                }
                Text("Only the hub can assign or reassign orders.")
                    .font(.footnote).foregroundStyle(Brand.cream)
            }
        }
        .foregroundStyle(.white)
        .padding(20)
        .background(Brand.navy, in: .rect(cornerRadius: 24))

        if model.hasLoaded, model.refreshFailure == nil {
            Button(action: openActive) {
                HStack(spacing: 15) {
                    Text(model.orders.count, format: .number)
                        .font(.largeTitle.bold()).monospacedDigit()
                        .foregroundStyle(Brand.navy)
                        .frame(minWidth: 56, minHeight: 56)
                        .padding(.horizontal, 3)
                        .background(Brand.goldWash, in: .rect(cornerRadius: 16))
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Active deliveries").font(.headline)
                        Text("View assignments")
                            .font(.subheadline).foregroundStyle(Brand.muted)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "arrow.right").font(.headline).accessibilityHidden(true)
                }
                .deliveryPanel()
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("delivery-active")
        }
    }
}

struct DeliveryActivityStatus: View {
    let model: DeliveryWorkModel

    @ViewBuilder var body: some View {
        if !model.isPaidPilot, !model.accessDenied {
            if model.isUpdatingActivity {
                ProgressView("Updating the hub…")
                    .frame(maxWidth: .infinity)
            } else if model.pendingActivity != nil {
                VStack(alignment: .leading, spacing: 10) {
                    Label("Check your last update", systemImage: "arrow.triangle.2.circlepath")
                        .font(.headline)
                    Text("The hub may have received it. Retry to check the same request.")
                        .font(.subheadline).foregroundStyle(Brand.muted)
                    Button("Retry update") { Task { await model.retryActivity() } }
                        .buttonStyle(Brand.Action())
                        .disabled(model.controlsBusy)
                        .accessibilityIdentifier("delivery-retry-activity")
                }
                .deliveryPanel()
            } else if let issue = model.activityFailure, model.refreshFailure == nil {
                VStack(alignment: .leading, spacing: 10) {
                    if issue == .staleOrder {
                        Label("This assignment changed. Refresh before continuing.", systemImage: "arrow.clockwise")
                    } else {
                        Label("Couldn’t verify the latest hub activity.", systemImage: "wifi.exclamationmark")
                    }
                    Button("Refresh deliveries") { Task { await model.refresh() } }
                        .buttonStyle(Brand.Action(fill: Brand.goldWash))
                        .disabled(model.controlsBusy)
                        .accessibilityIdentifier("delivery-retry-activity")
                }
                .font(.subheadline.weight(.medium))
                .deliveryPanel()
            }
        }
    }
}

struct DeliveryHistory: View {
    @Environment(\.locale) private var locale
    let model: DeliveryWorkModel

    private var formatter: DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.timeZone = TimeZone(identifier: "Asia/Kolkata")
        formatter.dateFormat = "d MMM yyyy, h:mm a"
        return formatter
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if let failure = model.refreshFailure {
                        DeliveryRefreshState(model: model, failure: failure)
                    } else if !model.hasLoaded {
                        ProgressView("Loading deliveries…").frame(maxWidth: .infinity)
                    } else if model.isPaidPilot {
                        DeliveryScreenState(
                            title: "History unavailable",
                            message: "For previous deliveries, check with your hub.",
                            symbol: "clock.arrow.circlepath"
                        ).deliveryPanel()
                    } else {
                        DeliveryActivityStatus(model: model)
                        if let activity = model.activity {
                            if activity.history.isEmpty {
                                DeliveryScreenState(
                                    title: "No completed deliveries",
                                    message: "Completed handoffs appear here after the hub confirms them.",
                                    symbol: "shippingbox"
                                ).deliveryPanel()
                            } else {
                                Text("Recent deliveries")
                                    .font(.headline)
                                    .accessibilityAddTraits(.isHeader)
                                let date = formatter
                                VStack(alignment: .leading, spacing: 14) {
                                    ForEach(activity.history, id: \.id) { entry in
                                        if entry.id != activity.history.first?.id { Divider() }
                                        HStack(spacing: 12) {
                                            Image(systemName: "checkmark")
                                                .font(.headline)
                                                .frame(width: 38, height: 38)
                                                .background(Brand.goldWash, in: Circle())
                                                .accessibilityHidden(true)
                                            VStack(alignment: .leading, spacing: 4) {
                                                Text(verbatim: entry.reference)
                                                    .font(.headline.monospaced())
                                                Text(verbatim: "\(date.string(from: entry.deliveredAt)) IST")
                                                    .font(.subheadline)
                                                    .foregroundStyle(Brand.muted)
                                            }
                                        }
                                        .accessibilityElement(children: .combine)
                                        .accessibilityIdentifier("delivery-history-\(entry.reference)")
                                    }
                                }
                                .deliveryPanel()
                                Text("Only the reference and handoff time are shown to protect customer privacy.")
                                    .font(.footnote)
                                    .foregroundStyle(Brand.muted)
                            }
                        } else if model.isRefreshing {
                            ProgressView("Loading deliveries…")
                        }
                    }
                }
                .deliveryContent()
            }
            .navigationTitle("History")
            .background(Brand.cream.ignoresSafeArea())
            .refreshable { await model.refresh() }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { DeliveryRefreshButton(model: model) }
            }
        }
    }
}

struct DeliveryEarnings: View {
    let model: DeliveryWorkModel
    let openHistory: () -> Void

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    VStack(alignment: .leading, spacing: 12) {
                        Image(systemName: "indianrupeesign.circle")
                            .font(.largeTitle.weight(.semibold))
                            .foregroundStyle(Brand.gold)
                            .accessibilityHidden(true)
                        Text("Earnings unavailable")
                            .font(.title2.bold()).accessibilityAddTraits(.isHeader)
                        Text("Rates and payout statements aren’t available in this app yet.")
                            .foregroundStyle(Brand.cream)
                    }
                    .foregroundStyle(.white)
                    .padding(20)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Brand.navy, in: .rect(cornerRadius: 22))
                    VStack(alignment: .leading, spacing: 12) {
                        Label("Payment questions", systemImage: "questionmark.circle")
                            .font(.headline).accessibilityAddTraits(.isHeader)
                        Text("Ask your hub manager about pay. Have the delivery reference and handoff time ready.")
                            .font(.subheadline).foregroundStyle(Brand.muted)
                        if !model.isPaidPilot, !model.accessDenied {
                            Button(action: openHistory) {
                                Label("View delivery history", systemImage: "clock.arrow.circlepath")
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(Brand.Action(fill: Brand.goldWash))
                            .accessibilityIdentifier("delivery-history")
                        }
                    }
                    .deliveryPanel()
                }
                .deliveryContent()
            }
            .navigationTitle("Earnings")
            .background(Brand.cream.ignoresSafeArea())
        }
    }
}

struct DeliveryProfile: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let model: DeliveryWorkModel

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if let session = model.account.activeSession {
                        VStack(alignment: .leading, spacing: 10) {
                            Label("Delivery partner", systemImage: "person.crop.circle.fill")
                                .font(.headline)
                                .foregroundStyle(Brand.goldWash)
                            Text(verbatim: session.email ?? session.phone)
                                .privacySensitive()
                                .font(.title3.weight(.semibold))
                                .foregroundStyle(.white)
                                .accessibilityIdentifier("delivery-profile-identity")
                            if !model.isPaidPilot {
                                Text("Staging account").font(.footnote).foregroundStyle(Brand.cream)
                            }
                        }
                        .padding(20)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Brand.navy, in: .rect(cornerRadius: 22))
                    }
                    VStack(alignment: .leading, spacing: 16) {
                        if model.hasLoaded, model.refreshFailure == nil {
                            Label("Ramanathapuram city center", systemImage: "mappin.and.ellipse")
                                .font(.body.weight(.medium))
                            Divider()
                        }
                        let layout = typeSize.isAccessibilitySize
                            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
                            : AnyLayout(HStackLayout(spacing: 12))
                        layout {
                            Label("Language", systemImage: "globe")
                                .font(.body.weight(.medium))
                                .frame(maxWidth: .infinity, alignment: .leading)
                            DeliveryLanguageButton()
                        }
                        if !model.isPaidPilot, !model.accessDenied {
                            Divider()
                            Label("Assignment alerts", systemImage: "bell")
                                .font(.body.weight(.medium))
                            Text("Keep the app open to see new assignments. Pull down to refresh your queue.")
                                .font(.subheadline).foregroundStyle(Brand.muted)
                        }
                    }
                    .deliveryPanel()
                    Button(role: .destructive) { Task { await model.account.signOut() } } label: {
                        Label("Sign out", systemImage: "rectangle.portrait.and.arrow.right")
                            .frame(maxWidth: .infinity, minHeight: 34)
                    }
                    .buttonStyle(Brand.Action(fill: Brand.goldWash))
                    .disabled(model.controlsBusy)
                    .accessibilityIdentifier("delivery-sign-out")
                    if let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
                       let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String {
                        Text(verbatim: "ZooGet Delivery \(version) (\(build))")
                            .font(.footnote)
                            .foregroundStyle(Brand.muted)
                            .frame(maxWidth: .infinity)
                    }
                }
                .deliveryContent()
            }
            .navigationTitle("Profile")
            .background(Brand.cream.ignoresSafeArea())
        }
    }
}
