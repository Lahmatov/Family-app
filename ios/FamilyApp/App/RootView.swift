import SwiftUI

struct RootView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Group {
            switch model.phase {
            case .launching:
                ProgressView()
            case .signedOut:
                SignInView().readableWidth()
            case .mfaEnrollment:
                MFAEnrollView().readableWidth()
            case let .mfaChallenge(factorId):
                MFAChallengeView(factorId: factorId).readableWidth()
            case .noFamily:
                NoFamilyView().readableWidth()
            case .ready:
                MainNavigation()
            case let .failed(error):
                ErrorStateView(error: error)
            }
        }
        .animation(.default, value: model.phase)
    }
}

struct ErrorStateView: View {
    @Environment(AppModel.self) private var model
    let error: AppError

    var body: some View {
        ContentUnavailableView {
            Label("error.title", systemImage: "exclamationmark.triangle")
        } description: {
            Text(error.localizedDescription)
        } actions: {
            Button("common.retry") { Task { await model.refresh() } }
                .buttonStyle(.borderedProminent)
            Button("settings.signOut", role: .destructive) { Task { await model.signOut() } }
        }
    }
}

/// Small helper: runs an async action, tracks progress, surfaces errors.
@MainActor
@Observable
final class AsyncAction {
    private(set) var isRunning = false
    var error: AppError?

    func run(_ operation: @MainActor () async throws -> Void) async {
        guard !isRunning else { return }
        isRunning = true
        defer { isRunning = false }
        do {
            try await operation()
            error = nil
        } catch {
            self.error = AppError(error)
        }
    }
}

extension View {
    func errorAlert(_ action: AsyncAction) -> some View {
        alert(
            "error.title",
            isPresented: Binding(get: { action.error != nil }, set: { if !$0 { action.error = nil } }),
            presenting: action.error
        ) { _ in
            Button("common.ok", role: .cancel) {}
        } message: { error in
            Text(error.localizedDescription)
        }
    }
}

/// A form's validation error: shown in red and spoken by VoiceOver when it appears or changes,
/// since a person who cannot see the form would otherwise not notice why nothing happened.
struct ValidationMessage: View {
    let key: String
    init(_ key: String) { self.key = key }

    var body: some View {
        Text(LocalizedStringKey(key))
            .foregroundStyle(.red)
            .task(id: key) { AccessibilityNotification.Announcement(String(localized: String.LocalizationValue(key))).post() }
    }
}

/// An irreversible delete waiting for the person to confirm it.
struct PendingDelete {
    let name: String
    /// What else goes with the item and that it cannot be undone.
    let message: LocalizedStringKey
    let perform: @MainActor () async -> Void
}

extension View {
    /// Asks "Delete “name”?" before running a pending delete; dismissing the dialog cancels it.
    func confirmDelete(_ pending: Binding<PendingDelete?>) -> some View {
        confirmationDialog(
            Text("common.delete.confirm \(pending.wrappedValue?.name ?? "")"),
            isPresented: Binding(get: { pending.wrappedValue != nil }, set: { if !$0 { pending.wrappedValue = nil } }),
            titleVisibility: .visible,
            presenting: pending.wrappedValue
        ) { item in
            Button("common.delete", role: .destructive) { Task { await item.perform() } }
        } message: { item in
            Text(item.message)
        }
    }
}

extension View {
    /// Keeps forms at a comfortable width on iPad and in landscape instead of stretching edge to edge.
    func readableWidth(_ width: CGFloat = 640) -> some View {
        frame(maxWidth: width)
            .frame(maxWidth: .infinity)
            .background(Color(.systemGroupedBackground).ignoresSafeArea())
    }
}
