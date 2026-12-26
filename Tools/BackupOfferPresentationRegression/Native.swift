import XCTest
import SwiftUI

extension Sheet: Identifiable {
    var id: String { switch self {
    case .backup(let id, _): "backup-" + id.uuidString
    case .editor: "editor"
    default: "security"
    } }
}
@MainActor @Observable final class NativeFixture {
    let home = Home()
    var mounted = false
    var angle = 0.0
    var ticks = 0
    var appeared = 0
    var dismissed = 0
    var chartStarts = 0
}
struct Fixture: View {
    @Bindable var model: NativeFixture
    @Bindable var home: Home
    var body: some View {
        Group {
            if model.mounted {
                NavigationStack {
                    VStack {
                        Text("Synthetic Home")
                        Circle().fill(.blue).frame(width: 50, height: 50)
                            .offset(x: model.angle)
                        Text("Background updates: \(model.ticks)")
                    }
                    .id(home.profile?.id)
                }
                // PRODUCTION_BACKUP_APPEARANCE
            } else { Color.clear }
        }
        // PRODUCTION_NOTICE_TASK
        .onChange(of: home.sheet?.id) { _, id in if let id { home.presentedSheetID = id } }
        .task(id: home.pendingBackupRetry) { [retry = home.pendingBackupRetry] in
            await home.retryBackupOffer(retry)
        }
        .task(id: home.balanceHistoryVisible ? home.profile?.id : nil) {
            if home.balanceHistoryVisible {
                XCTAssertNil(home.presentedSheetID)
                model.chartStarts += 1
            }
        }
        .sheet(item: $home.sheet, onDismiss: { model.dismissed += 1; home.dismiss() }) { sheet in
            Text(sheet == .editor ? "Import wallet" : "Back up your wallet")
                .presentationDetents([.medium])
                .onAppear { if case .backup = sheet { model.appeared += 1 } }
        }
        .task {
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(20)) } catch { return }
                model.ticks += 1
            }
        }
        .environment(\.scenePhase, .active)
    }
}
@MainActor final class NativeBackupTests: XCTestCase {
    func testPresentationWhileHomeLoopsAndAfterImportDismissal() async throws {
        let model = NativeFixture()
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        let host = UIHostingController(rootView: Fixture(model: model, home: model.home))
        window.rootViewController = host; window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKey() }
        withAnimation(.linear(duration: 10).repeatForever(autoreverses: true)) {
            model.mounted = true; model.angle = 20
        }
        try await wait { model.home.session.vault.db.calls == 1 }
        let first = model.home.profile!.id
        model.home.currentWallet?.pendingBackupOffer = nil
        model.home.session.vault.db.finish(first)
        try await wait { model.appeared == 1 }
        let tick = model.ticks
        try await wait { model.ticks > tick + 5 }
        XCTAssertTrue(model.home.shouldPreparePortfolio)
        XCTAssertEqual(model.chartStarts, 0)
        model.home.sheet = nil
        try await wait { model.dismissed == 1 && host.presentedViewController == nil && model.chartStarts == 1 }
        model.home.sheet = .editor
        try await wait { host.presentedViewController?.isBeingPresented == false && host.presentedViewController != nil }
        let second = UUID()
        model.home.select(second, offer: .cloudOnly)
        XCTAssertEqual(model.home.session.vault.db.calls, 1)
        model.home.sheet = nil
        try await wait { model.dismissed == 2 && model.home.session.vault.db.calls == 2 }
        XCTAssertEqual(model.chartStarts, 1)
        // Wallet observation can clear pending during the editor's dismissal
        // frame, immediately before the committed claim returns.
        model.home.currentWallet?.pendingBackupOffer = nil
        model.home.session.vault.db.finish(second)
        try await wait { model.appeared == 2 }
        XCTAssertEqual(model.home.backupStatus?.walletID, second)
        XCTAssertEqual(model.home.backupStatus?.cloud, .unconfirmed)
        let whilePresented = model.ticks
        try await wait { model.ticks > whilePresented + 5 }
        model.home.sheet = nil
        try await wait { model.dismissed == 3 && host.presentedViewController == nil }
        try await Task.sleep(for: .milliseconds(250))
        XCTAssertEqual(model.appeared, 2)
        XCTAssertEqual(model.home.session.vault.db.calls, 2)
        XCTAssertEqual(model.chartStarts, 2)

        // No wallet switch, foreground event, or user tap should be needed
        // after two transient write failures.
        model.home.sheet = .editor
        try await wait { host.presentedViewController?.isBeingPresented == false && host.presentedViewController != nil }
        let third = UUID()
        model.home.select(third, offer: .cloudOnly)
        let db = model.home.session.vault.db
        db.fails = true
        model.home.sheet = nil
        for attempt in 3...5 {
            try await wait { db.calls == attempt }
            db.fails = attempt < 5
            db.finish(third)
        }
        try await wait { model.appeared == 3 && host.presentedViewController?.isBeingPresented == false }
        XCTAssertEqual(model.home.sheet, .backup(third, .cloudOnly))
        model.home.sheet = nil
        try await wait { model.dismissed == 5 && host.presentedViewController == nil }
        XCTAssertEqual(model.appeared, 3)
        XCTAssertEqual(db.calls, 5)
    }
    private func wait(_ predicate: @MainActor () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !predicate() {
            if ContinuousClock.now > deadline { XCTFail("Native backup lifecycle timed out"); throw CocoaError(.coderInvalidValue) }
            try await Task.sleep(for: .milliseconds(20))
        }
    }
}
