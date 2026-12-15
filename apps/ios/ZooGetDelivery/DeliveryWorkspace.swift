import MapKit
import SwiftUI

private enum PartnerTab { case dashboard, active, history, earnings, profile }

struct DeliveryWorkspace: View {
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.locale) private var locale
    @State private var model: DeliveryWorkModel
    @State private var tab = PartnerTab.dashboard
    @State private var dashboardPath: [UUID] = []
    @State private var activePath: [UUID] = []
    @State private var editingHandoff = false
    @State private var checkedSession = false

    init(client: DeliveryClient, account: PhoneAccountModel, ownerID: UUID) {
        _model = State(initialValue: DeliveryWorkModel(client: client, account: account, ownerID: ownerID))
    }

    var body: some View {
        TabView(selection: $tab) {
            queue(dashboard: true)
                .tabItem { Label("Dashboard", systemImage: "square.grid.2x2.fill") }
                .tag(PartnerTab.dashboard)
            queue(dashboard: false)
                .tabItem { Label("Active", systemImage: "shippingbox.fill") }
                .badge(model.refreshFailure == nil ? model.newAssignmentIDs.count : 0)
                .tag(PartnerTab.active)
            DeliveryHistory(model: model)
                .tabItem { Label("History", systemImage: "clock.arrow.circlepath") }
                .tag(PartnerTab.history)
            DeliveryEarnings(model: model, openHistory: { tab = .history })
                .tabItem { Label("Earnings", systemImage: "indianrupeesign.circle.fill") }
                .tag(PartnerTab.earnings)
            DeliveryProfile(model: model)
                .tabItem { Label("Profile", systemImage: "person.fill") }
                .tag(PartnerTab.profile)
        }
        .opacity(checkedSession ? 1 : 0)
        .allowsHitTesting(checkedSession)
        .accessibilityHidden(!checkedSession)
        .overlay {
            if !checkedSession {
                ProgressView("Loading deliveries…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Brand.cream.ignoresSafeArea())
            }
        }
        .onChange(of: tab) { _, _ in
            // Return to a queue, never a previous customer's open address or PIN form.
            dashboardPath.removeAll()
            activePath.removeAll()
            editingHandoff = false
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { checkedSession = false }
        }
        .onChange(of: model.newAssignmentIDs) { before, after in
            if scenePhase == .active, !after.subtracting(before).isEmpty {
                AccessibilityNotification.Announcement(String(localized: "New assignment", locale: locale)).post()
            }
        }
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            // Recheck assignments before revealing details on return from Maps or the app switcher.
            while model.controlsBusy {
                do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
            }
            guard !Task.isCancelled else { return }
            await model.refresh()
            guard !Task.isCancelled else { return }
            checkedSession = true
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(30)) } catch { return }
                guard !editingHandoff, !model.controlsBusy, !model.accessDenied else { continue }
                await model.refresh()
            }
        }
    }

    private func queue(dashboard: Bool) -> some View {
        NavigationStack(path: dashboard ? $dashboardPath : $activePath) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if dashboard, !model.accessDenied {
                        DeliveryDashboardHero(model: model, openActive: { tab = .active })
                    }
                    if !model.accessDenied {
                        DeliveryActivityStatus(model: model)
                        if case let .finished(orderID) = model.notice {
                            Label("Delivery \(orderID.deliveryReference) confirmed", systemImage: "checkmark.circle.fill")
                                .font(.subheadline.weight(.semibold))
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(16)
                                .background(Brand.goldWash, in: .rect(cornerRadius: 16))
                        } else if case let .assignmentEnded(orderID) = model.notice {
                            DeliveryAssignmentEnded(orderID: orderID)
                        }
                    }
                    if let failure = model.refreshFailure {
                        DeliveryRefreshState(model: model, failure: failure)
                    } else if !model.hasLoaded {
                        ProgressView("Loading deliveries…")
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 28)
                    } else if model.orders.isEmpty && model.pending == nil {
                        DeliveryScreenState(
                            title: "No assigned deliveries",
                            message: "Orders appear here when the hub assigns them to you.",
                            symbol: "shippingbox"
                        )
                        .deliveryPanel()
                        .accessibilityIdentifier("delivery-empty-queue")
                    } else if !model.newAssignmentIDs.isEmpty {
                        assignmentAlerts
                    }
                    if let pending = model.pending, !model.accessDenied,
                       model.refreshFailure != nil || !model.orders.contains(where: { $0.id == pending.orderID }) {
                        NavigationLink(value: pending.orderID) {
                            Label("Check handoff \(pending.orderID.deliveryReference)", systemImage: "arrow.clockwise")
                                .font(.subheadline.weight(.semibold))
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(16)
                                .background(Brand.goldWash, in: .rect(cornerRadius: 16))
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("delivery-pending-handoff")
                    }
                    if model.refreshFailure == nil, !model.orders.isEmpty {
                        if dashboard {
                            Text("Next assignment").font(.title3.bold()).accessibilityAddTraits(.isHeader)
                            if let next = model.orders.first(where: { $0.id == model.pending?.orderID }) ?? model.orders.first {
                                assignmentLink(next)
                            }
                        } else {
                            ForEach(model.orders) { order in assignmentLink(order) }
                        }
                    }
                }
                .deliveryContent()
            }
            .refreshable { await model.refresh() }
            .navigationTitle(dashboard ? LocalizedStringKey("Dashboard") : "My deliveries")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { DeliveryRefreshButton(model: model) }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu("Account", systemImage: "person.crop.circle") {
                        Button("Profile", systemImage: "person") { tab = .profile }
                        Button("Sign out", systemImage: "rectangle.portrait.and.arrow.right", role: .destructive) {
                            Task { await model.account.signOut() }
                        }
                    }
                    .disabled(model.controlsBusy)
                    .accessibilityIdentifier("delivery-account")
                }
            }
            .navigationDestination(for: UUID.self) { id in
                DeliveryDetail(editingHandoff: $editingHandoff, id: id, model: model)
            }
            .background(Brand.cream.ignoresSafeArea())
        }
    }

    private var assignmentAlerts: some View {
        HStack(spacing: 8) {
            Label("New assignments", systemImage: "bell.badge.fill")
                .font(.subheadline.bold())
                .accessibilityIdentifier("delivery-new-assignments")
            Text(model.newAssignmentIDs.count, format: .number).font(.headline.monospacedDigit())
            Spacer(minLength: 1)
            Button { model.dismissAssignmentAlerts() } label: {
                Image(systemName: "xmark").frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Dismiss alerts")
            .accessibilityIdentifier("delivery-dismiss-alerts")
        }
        .padding(.leading, 14)
        .padding(.vertical, 4)
        .background(Brand.goldWash, in: .rect(cornerRadius: 14))
    }

    private func assignmentLink(_ order: DeliveryOrder) -> some View {
        NavigationLink(value: order.id) {
            DeliveryCard(order: order, model: model)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("delivery-order-\(order.reference)")
    }
}

struct DeliveryRefreshState: View {
    let model: DeliveryWorkModel
    let failure: DeliveryClient.Failure

    var body: some View {
        VStack(spacing: 8) {
            if failure == .forbidden {
                DeliveryScreenState(
                    title: "Delivery partner access needed",
                    message: "Sign in with a delivery partner account assigned to the city-center hub.",
                    symbol: "lock.shield"
                )
                Button("Switch account") { Task { await model.account.signOut() } }
                    .buttonStyle(Brand.Action())
            } else if failure == .sessionExpired {
                DeliveryScreenState(
                    title: "Sign-in expired",
                    message: "Sign in again to view your assigned deliveries.",
                    symbol: "person.crop.circle.badge.exclamationmark"
                )
                Button("Sign in again") { Task { await model.account.signOut() } }
                    .buttonStyle(Brand.Action())
            } else {
                DeliveryScreenState(
                    title: "Couldn’t refresh deliveries",
                    message: "Check your connection and try again.",
                    symbol: "wifi.exclamationmark"
                )
                Button("Retry") { Task { await model.refresh() } }
                    .buttonStyle(Brand.Action())
            }
        }
        .disabled(model.controlsBusy)
        .frame(maxWidth: .infinity)
        .deliveryPanel()
    }
}

private struct DeliveryCard: View {
    let order: DeliveryOrder
    let model: DeliveryWorkModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 10) {
                Image(systemName: order.status == .outForDelivery ? "truck.box.fill" : "shippingbox.fill")
                    .font(.headline)
                    .foregroundStyle(Brand.gold)
                    .frame(width: 42, height: 42)
                    .background(Brand.navy, in: .rect(cornerRadius: 13))
                    .accessibilityHidden(true)
                Text(verbatim: order.reference).font(.headline.monospaced())
                Spacer(minLength: 0)
                if model.newAssignmentIDs.contains(order.id) {
                    Image(systemName: "bell.badge.fill").accessibilityLabel("New assignment")
                }
                Image(systemName: "chevron.right").font(.subheadline.weight(.semibold))
                    .foregroundStyle(Brand.muted)
                    .accessibilityHidden(true)
            }
            DeliveryBadges(order: order)
            if model.isDeliveryHeld(order.id) {
                if model.isRecallHeld(order.id) {
                    Label("Recall hold", systemImage: "exclamationmark.triangle.fill")
                } else if model.isLotDateHeld(order.id) {
                    Label("Date hold", systemImage: "exclamationmark.triangle.fill")
                } else {
                    Label("Delivery paused", systemImage: "pause.circle.fill")
                }
            } else if model.pending?.orderID == order.id {
                Label("Check handoff", systemImage: "arrow.clockwise")
            } else if model.activity?.pickedUpIDs.contains(order.id) == true {
                Label("Pickup confirmed", systemImage: "checkmark.circle")
            } else if model.activity?.assignments[order.id] != nil, model.pendingActivity == nil {
                Label("Confirm pickup at the hub", systemImage: "shippingbox")
            }
            HStack {
                Text("Items")
                Text(order.items.reduce(0) { $0 + $1.quantity }, format: .number)
                Spacer()
                Image(systemName: "clock").accessibilityLabel("Last updated")
                Text(order.updatedAt, style: .time)
            }
            .font(.footnote)
            .foregroundStyle(Brand.muted)
        }
        .font(.subheadline.weight(.semibold))
        .deliveryPanel()
        .contentShape(Rectangle())
    }
}

private struct DeliveryDetail: View {
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.locale) private var locale
    @Environment(\.dynamicTypeSize) private var typeSize
    @FocusState private var pinFocused: Bool
    @State private var pin = ""
    @State private var confirmPickup = false
    @State private var issuePresented = false
    @State private var actionRevision: String?
    @Binding var editingHandoff: Bool
    let id: UUID
    let model: DeliveryWorkModel

    private var savedHandoff: Bool { model.pending?.orderID == id }
    private var order: DeliveryOrder? { model.orders.first { $0.id == id } }
    private var assignment: DeliveryActivity.Assignment? { model.activity?.assignments[id] }
    private var held: Bool { model.isDeliveryHeld(id) }
    private var interacting: Bool { pinFocused || !pin.isEmpty || confirmPickup || issuePresented }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if let failure = model.refreshFailure {
                    DeliveryRefreshState(model: model, failure: failure)
                    if savedHandoff, !model.accessDenied, !held { confirmHandoff }
                } else if case let .finished(confirmedID) = model.notice, confirmedID == id {
                    DeliveryScreenState(
                        title: "Delivery confirmed",
                        message: "\(id.deliveryReference) is marked delivered.",
                        symbol: "checkmark.circle.fill"
                    )
                    .deliveryPanel()
                    .accessibilityIdentifier("delivery-confirmation")
                } else if case let .assignmentEnded(endedID) = model.notice, endedID == id {
                    DeliveryAssignmentEnded(orderID: id)
                } else {
                    DeliveryActivityStatus(model: model)
                    if held { holdNotice }
                    if let order {
                        DeliveryBadges(order: order)
                        if let assignment, !held, !savedHandoff { pickup(assignment) }
                        orderSummary(order)
                    } else if !savedHandoff {
                        DeliveryScreenState(
                            title: "Delivery unavailable",
                            message: "This order is no longer in your assigned deliveries.",
                            symbol: "shippingbox"
                        )
                    }
                    if !held, savedHandoff || order?.canConfirmDelivery == true {
                        confirmHandoff
                    }
                    if case let .handoff(failedID, failure) = model.notice, failedID == id {
                        Label(handoffMessage(failure), systemImage: "exclamationmark.circle")
                            .font(.footnote.weight(.semibold))
                            .accessibilityIdentifier("delivery-handoff-notice")
                    }
                    if let assignment, order != nil { issueActions(assignment) }
                }
            }
            .deliveryContent()
        }
        .navigationTitle(id.deliveryReference)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) { DeliveryRefreshButton(model: model) }
        }
        .background(Brand.cream.ignoresSafeArea())
        .refreshable { await model.refresh() }
        .scrollDismissesKeyboard(.interactively)
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { clearPrivateInput() }
        }
        .onChange(of: model.canSubmitHandoff(id)) { _, canSubmit in
            if !canSubmit { pin = ""; pinFocused = false }
        }
        .onChange(of: assignment?.revision) { _, _ in clearPrivateInput() }
        .onChange(of: interacting) { _, active in editingHandoff = active }
        .onDisappear { clearPrivateInput() }
        .alert("Confirm pickup?", isPresented: $confirmPickup) {
            Button("Cancel", role: .cancel) {}
            Button("Confirm pickup") {
                guard let actionRevision, assignment?.revision == actionRevision else { return }
                Task { await model.acknowledgePickup(id) }
            }
            .accessibilityIdentifier("delivery-confirm-pickup")
        } message: {
            Text("Confirm only after receiving the package for \(id.deliveryReference) at the hub.")
        }
        .sheet(isPresented: $issuePresented) {
            if let actionRevision, assignment?.revision == actionRevision, !model.accessDenied {
                DeliveryIssueForm(model: model, orderID: id, revision: actionRevision)
            }
        }
    }

    private func clearPrivateInput() {
        pin = ""
        pinFocused = false
        actionRevision = nil
        issuePresented = false
        confirmPickup = false
        editingHandoff = false
    }

    private var holdNotice: some View {
        VStack(alignment: .leading, spacing: 12) {
            if model.isRecallHeld(id) {
                Label("Fulfillment paused for a product recall.", systemImage: "exclamationmark.triangle.fill")
                    .accessibilityIdentifier("delivery-recall-hold")
            } else if model.isLotDateHeld(id) {
                Label("Delivery paused for a date check. Contact the hub before handing over this order.",
                      systemImage: "exclamationmark.triangle.fill")
                    .accessibilityIdentifier("delivery-lot-date-hold")
            } else {
                Label("Delivery paused. Check with the hub before handing over this order.",
                      systemImage: "exclamationmark.triangle.fill")
                    .accessibilityIdentifier("delivery-stock-hold")
            }
            refreshDeliveries
        }
        .font(.subheadline.weight(.semibold))
        .deliveryPanel()
    }

    private func pickup(_ assignment: DeliveryActivity.Assignment) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if assignment.pickedUpAt != nil {
                Label("Pickup confirmed", systemImage: "checkmark.circle.fill")
                    .font(.headline)
                    .accessibilityIdentifier("delivery-pickup-confirmed")
                if assignment.status == .packed {
                    Text("Wait for the hub to dispatch this order.")
                        .font(.subheadline).foregroundStyle(Brand.muted)
                }
            } else {
                Label("Pickup at the hub", systemImage: "shippingbox")
                    .font(.headline).accessibilityAddTraits(.isHeader)
                Text("Match the order reference on the package before confirming.")
                    .font(.subheadline).foregroundStyle(Brand.muted)
                Button {
                    pinFocused = false
                    pin = ""
                    actionRevision = assignment.revision
                    confirmPickup = true
                } label: {
                    Text("Confirm pickup").frame(maxWidth: .infinity, minHeight: 32)
                }
                .buttonStyle(Brand.Action())
                .disabled(!model.canAcknowledgePickup(id) || model.controlsBusy)
                .accessibilityIdentifier("delivery-acknowledge-pickup")
            }
        }
        .deliveryPanel()
    }

    private func issueActions(_ assignment: DeliveryActivity.Assignment) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if !assignment.issues.isEmpty {
                Text("Reported to the hub").font(.headline).accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("delivery-issue-reported")
                ForEach(assignment.issues, id: \.category) { issue in
                    Label(issue.category.title, systemImage: "checkmark.circle")
                        .font(.subheadline)
                        .accessibilityIdentifier("delivery-reported-\(issue.category.rawValue)")
                }
            }
            if assignment.issues.count < DeliveryIssueCategory.allCases.count {
                Button {
                    pinFocused = false
                    pin = ""
                    actionRevision = assignment.revision
                    issuePresented = true
                } label: {
                    Label("Report an issue", systemImage: "exclamationmark.bubble")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(Brand.Action(fill: Brand.goldWash))
                .disabled(!model.canReportIssue(id) || model.controlsBusy)
                .accessibilityIdentifier("delivery-report-issue")
            }
        }
        .deliveryPanel()
    }

    @ViewBuilder
    private func orderSummary(_ order: DeliveryOrder) -> some View {
        if !held, let latitude = order.latitude, let longitude = order.longitude {
            VStack(alignment: .leading, spacing: 13) {
                Label("Delivery address", systemImage: "mappin.and.ellipse")
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                if let address = order.deliveryAddress {
                    Text(verbatim: address.addressLine)
                        .font(.body.weight(.medium))
                        .privacySensitive()
                        .accessibilityIdentifier("delivery-address")
                    Text("Landmark")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(Brand.muted)
                    Text(verbatim: address.landmark)
                        .font(.subheadline)
                        .privacySensitive()
                        .accessibilityIdentifier("delivery-landmark")
                }
                Button {
                    guard !held, model.refreshFailure == nil, scenePhase == .active,
                          model.account.activeSession != nil, self.order?.latitude == latitude,
                          self.order?.longitude == longitude, !model.controlsBusy else { return }
                    let coordinate = CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
                    let destination = MKMapItem(placemark: MKPlacemark(coordinate: coordinate))
                    destination.name = "ZooGet \(order.reference)"
                    destination.openInMaps(launchOptions: [
                        MKLaunchOptionsDirectionsModeKey: MKLaunchOptionsDirectionsModeDriving
                    ])
                } label: {
                    Label("Open route in Maps", systemImage: "map")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(Brand.Action(fill: Brand.goldWash))
                .disabled(model.controlsBusy)
                .accessibilityIdentifier("delivery-open-route")
            }
            .deliveryPanel()
        }
        VStack(alignment: .leading, spacing: 12) {
            Text("Items")
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            let layout = typeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
                : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 12))
            ForEach(order.items) { item in
                let name = locale.language.languageCode?.identifier == "ta" ? item.nameTa : item.nameEn
                layout {
                    Text(verbatim: "\(item.quantity) × \(name)")
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text(verbatim: Self.price(item.quantity * item.unitPricePaise)).monospacedDigit()
                }
                .font(.subheadline)
                .accessibilityElement(children: .combine)
            }
            Divider()
            layout {
                Text("Subtotal").frame(maxWidth: .infinity, alignment: .leading)
                Text(verbatim: Self.price(order.subtotalPaise)).monospacedDigit()
            }
            .font(.subheadline.weight(.semibold))
            .accessibilityElement(children: .combine)
        }
        .deliveryPanel()
    }

    private var confirmHandoff: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(savedHandoff ? LocalizedStringKey("Check handoff") : "Confirm delivery")
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            if (savedHandoff || model.pending == nil) && !model.canSubmitHandoff(id) {
                Text("Refresh deliveries to check this assignment.")
                    .font(.subheadline)
                    .foregroundStyle(Brand.muted)
                refreshDeliveries
            } else if model.pending == nil || savedHandoff {
                Text(savedHandoff
                     ? LocalizedStringKey("Enter the same PIN to check your previous confirmation.")
                     : "Ask the customer for the six-digit PIN shown in their order.")
                    .font(.subheadline)
                    .foregroundStyle(Brand.muted)
                SecureField("6-digit PIN", text: $pin)
                    .keyboardType(.numberPad)
                    .autocorrectionDisabled()
                    .focused($pinFocused)
                    .privacySensitive()
                    .modifier(DeliveryInput())
                    .accessibilityIdentifier("delivery-pin")
                    .onChange(of: pin) { _, value in
                        pin = String(value.filter { "0123456789".contains($0) }.prefix(6))
                        if !pin.isEmpty { model.dismissHandoffNotice(for: id) }
                    }
                Button(action: submit) {
                    Group {
                        if model.isConfirming { ProgressView().accessibilityLabel("Confirming delivery") }
                        else { Text(savedHandoff ? LocalizedStringKey("Check handoff") : "Confirm delivery") }
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(Brand.Action())
                .disabled(model.controlsBusy || !model.canSubmitHandoff(id) || !DeliveryClient.isValidPIN(pin))
                .accessibilityIdentifier("delivery-confirm")
            } else {
                Text("Finish checking your previous handoff before confirming this delivery.")
                    .font(.footnote.weight(.semibold))
            }
        }
        .deliveryPanel()
    }

    private var refreshDeliveries: some View {
        Button("Refresh deliveries", systemImage: "arrow.clockwise") {
            Task { await model.refresh() }
        }
        .buttonStyle(Brand.Action(fill: Brand.goldWash))
        .disabled(model.controlsBusy)
    }

    private func submit() {
        guard scenePhase == .active, !model.controlsBusy, model.canSubmitHandoff(id) else { return }
        let submittedPIN = pin
        pin = ""
        pinFocused = false
        Task { await model.confirm(id, pin: submittedPIN) }
    }

    private func handoffMessage(_ failure: DeliveryClient.Failure) -> LocalizedStringKey {
        switch failure {
        case .invalidPIN: "That PIN doesn’t match. Ask the customer to check their PIN."
        case .lockedPIN: "Too many incorrect attempts. Try again in 15 minutes."
        case .forbidden, .staleOrder: "This delivery can no longer be confirmed here."
        case .sessionExpired: "Refresh your session and check this delivery again."
        case .recallHold: "Fulfillment paused for a product recall."
        case .lotDateHold: "Delivery paused for a date check. Contact the hub before handing over this order."
        case .invalidRequest: "This delivery could not be confirmed. Refresh and try again."
        case .requestFailed: "Couldn’t reach ZooGet. Check your connection and try again."
        }
    }

    private static func price(_ paise: Int) -> String {
        (Double(paise) / 100).formatted(.currency(code: "INR").locale(Locale(identifier: "en_IN")))
    }
}

private struct DeliveryAssignmentEnded: View {
    let orderID: UUID

    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: 4) {
                Text(orderID.deliveryReference).monospaced()
                Text("This order is no longer in your queue. Check Hub Operations for its status.")
            }
        } icon: {
            Image(systemName: "info.circle")
        }
        .font(.subheadline.weight(.semibold))
        .deliveryPanel()
        .accessibilityIdentifier("delivery-assignment-ended")
    }
}

struct DeliveryScreenState: View {
    let title: LocalizedStringKey
    let message: LocalizedStringKey
    let symbol: String

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.title2.weight(.semibold))
                .frame(width: 56, height: 56)
                .background(Brand.goldWash, in: Circle())
                .accessibilityHidden(true)
            Text(title)
                .font(.title3.weight(.bold))
                .accessibilityAddTraits(.isHeader)
            Text(message).font(.subheadline).foregroundStyle(Brand.muted)
        }
        .multilineTextAlignment(.center)
        .padding(20)
        .frame(maxWidth: .infinity)
        .foregroundStyle(Brand.navy)
    }
}

private struct DeliveryBadges: View {
    let order: DeliveryOrder

    private var status: LocalizedStringKey {
        switch order.status {
        case .confirmed: "Confirmed"
        case .picking: "Picking"
        case .packed: "Packed"
        case .outForDelivery: "Out for delivery"
        case .delivered: "Delivered"
        }
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) { badges }
            VStack(alignment: .leading, spacing: 8) { badges }
        }
        .font(.footnote.weight(.semibold))
    }

    @ViewBuilder
    private var badges: some View {
        Text(status)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Brand.goldWash, in: RoundedRectangle(cornerRadius: 8))
        if order.isTestOrder {
            Text("Test order")
                .foregroundStyle(Brand.muted)
        }
    }
}

private extension UUID {
    var deliveryReference: String { "#\(uuidString.prefix(8))" }
}

private extension DeliveryIssueCategory {
    var title: LocalizedStringKey {
        switch self {
        case .pickupDelay: "Pickup delay"
        case .addressIssue: "Address problem"
        case .customerUnreachable: "Customer unreachable"
        case .vehicleIssue: "Vehicle problem"
        case .safetyConcern: "Safety concern"
        }
    }
}

private struct DeliveryIssueForm: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var selected: DeliveryIssueCategory?
    let model: DeliveryWorkModel
    let orderID: UUID
    let revision: String

    private var reported: Set<DeliveryIssueCategory> {
        model.activity?.reportedIssues[orderID] ?? []
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text("Choose a reason. No customer details will be sent in the report.")
                        .font(.subheadline).foregroundStyle(Brand.muted)
                    VStack(spacing: 4) {
                        ForEach(DeliveryIssueCategory.allCases) { reason in
                            let disabled = reported.contains(reason)
                            Button {
                                selected = reason
                            } label: {
                                HStack(spacing: 10) {
                                    Text(reason.title)
                                        .multilineTextAlignment(.leading)
                                    Spacer(minLength: 6)
                                    if disabled {
                                        Text("Reported").font(.footnote)
                                    } else {
                                        Image(systemName: selected == reason ? "checkmark.circle.fill" : "circle")
                                            .font(.title3).accessibilityHidden(true)
                                    }
                                }
                                .font(.body.weight(.medium))
                                .frame(minHeight: 44)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .disabled(disabled)
                            .foregroundStyle(disabled ? Brand.muted : Brand.navy)
                            .accessibilityAddTraits(selected == reason ? .isSelected : [])
                            .accessibilityIdentifier("delivery-issue-\(reason.rawValue)")
                        }
                    }
                    .deliveryPanel()
                    Button {
                        guard let selected, !reported.contains(selected), scenePhase == .active,
                              model.canReportIssue(orderID),
                              model.activity?.assignments[orderID]?.revision == revision else { return }
                        dismiss()
                        Task { await model.reportIssue(orderID, category: selected) }
                    } label: {
                        Text("Send to hub").frame(maxWidth: .infinity, minHeight: 32)
                    }
                    .buttonStyle(Brand.Action())
                    .disabled(selected == nil || !model.canReportIssue(orderID) || model.controlsBusy)
                    .accessibilityIdentifier("delivery-submit-issue")
                }
                .deliveryContent()
            }
            .background(Brand.cream.ignoresSafeArea())
            .navigationTitle("Report an issue")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
        .onChange(of: scenePhase) { _, phase in if phase != .active { dismiss() } }
    }
}
