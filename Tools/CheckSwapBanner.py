#!/usr/bin/env python3
"""Focused gesture check using production SwiftUI code, with no wallet or network.

Simulator use requires a specific unresolved runtime concern or user request.
An explicit runtime is mandatory; this script creates and removes only its own
simulator, leaving all existing devices and apps untouched.
"""
import argparse
import json
from pathlib import Path
import subprocess
import tempfile


def declaration(text, signature):
    start = text.index(signature)
    opening = text.index('{', start)
    depth = 1
    end = opening + 1
    while depth:
        depth += (text[end] == '{') - (text[end] == '}')
        end += 1
    return text[start:end]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--runtime', required=True, help='Installed iOS simulator runtime identifier')
    args = parser.parse_args()
    runtimes = json.loads(subprocess.check_output(['xcrun', 'simctl', 'list', 'runtimes', '-j'], text=True))['runtimes']
    runtime = next(r for r in runtimes if r['identifier'] == args.runtime and r['isAvailable'])
    phones = [d for d in runtime['supportedDeviceTypes'] if d['productFamily'] == 'iPhone']
    device_type = next((d['identifier'] for d in phones if d['name'] == 'iPhone 17'), phones[0]['identifier'])
    root = Path(__file__).resolve().parents[1]
    view = (root / 'OathAtmosphere/Swap/OathSwapActivityView.swift').read_text()
    model = (root / 'OathAtmosphere/Swap/OathSwapActivityModel.swift').read_text()
    production_style = declaration(view, 'private struct OathSwapActivityBannerStyle:')
    production_glass = declaration(view, 'struct OathSwapActivityGlass:')
    # Exercise the actual identity guards, not a second implementation of them.
    production_methods = '\n'.join(declaration(model, name) for name in [
        'struct Banner:', 'struct Sheet:', 'func openDetails(', 'func openBanner(', 'func dismissBanner('
    ])
    assert 'else { model.openBanner(banner.id) }' in view and 'model.banner?.id == banner.id' in view
    assert '.buttonStyle(OathSwapActivityBannerStyle { model.dismissBanner(banner.id) })' in view
    assert '.id(banner.id)' in view
    with tempfile.TemporaryDirectory(prefix='oath-banner-gesture-') as folder:
        directory = Path(folder)
        (directory / 'App').mkdir()
        (directory / 'Tests').mkdir()
        fixture = '''
@MainActor @Observable final class FixtureActivity {
    var banner: Banner? = .init(transferID: "fixture")
    var sheet: Sheet?
    func presentNext() {} // No queued transfers in this isolated fixture.
    PRODUCTION_METHODS
    static func verifyIdentityGuards() {
        let model = FixtureActivity()
        let stale = model.banner!.id
        model.banner = .init(transferID: "next")
        let current = model.banner!.id
        model.openBanner(stale)
        precondition(model.sheet == nil)
        model.dismissBanner(stale)
        precondition(model.banner?.id == current)
        model.openBanner(current)
        precondition(model.banner == nil && model.sheet?.transferID == "next")
        model.sheet = nil
        model.banner = .init(transferID: "last")
        model.dismissBanner(model.banner!.id)
        precondition(model.banner == nil && model.sheet == nil)
    }
}
@main struct BannerFixtureApp: App {
    init() { FixtureActivity.verifyIdentityGuards() }
    var body: some Scene { WindowGroup { BannerFixture() } }
}
struct BannerFixture: View {
    @State private var model = FixtureActivity()
    var body: some View {
        NavigationStack {
            VStack {
                Spacer()
                Button("Show banner") { model.banner = .init(transferID: "fixture") }
                    .accessibilityIdentifier("show")
                Text("Background stays interactive").padding()
                Spacer()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .navigationTitle("Swap")
            .navigationBarTitleDisplayMode(.inline)
        }
        .overlay(alignment: .top) {
            if let banner = model.banner {
                Button { model.openBanner(banner.id) } label: {
                    HStack {
                        Image(systemName: "arrow.left.arrow.right.circle.fill").font(.largeTitle)
                        VStack(alignment: .leading) {
                            Text("Swap 10 USDT → 9.9 USDC").font(.footnote.bold())
                            Text("Confirming").font(.caption)
                        }
                        Spacer()
                    }
                    .padding(.horizontal, 16).padding(.vertical, 13).contentShape(Rectangle())
                }
                .buttonStyle(OathSwapActivityBannerStyle { model.dismissBanner(banner.id) })
                .modifier(OathSwapActivityGlass())
                .padding(.horizontal, 16).padding(.top, 8).frame(maxWidth: 560)
                .accessibilityIdentifier("banner")
                .id(banner.id)
                .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.smooth(duration: 0.3), value: model.banner?.id)
        .sheet(item: $model.sheet) { _ in
            Text("Transaction details").accessibilityIdentifier("details")
        }
    }
}
'''.replace('PRODUCTION_METHODS', production_methods)
        (directory / 'App/Main.swift').write_text('import SwiftUI\nimport Observation\n' + production_style + '\n' + production_glass + '\n' + fixture)
        (directory / 'Tests/BannerTests.swift').write_text('''import XCTest
@MainActor final class BannerTests: XCTestCase {
    func testSwipeDismissesAndOnlyTapOpensDetails() {
        let app = XCUIApplication()
        app.launch()
        let banner = app.buttons["banner"]
        XCTAssertTrue(banner.waitForExistence(timeout: 10))
        // Short drags end inside the original button, reproducing the release bug.
        for offset in [CGVector(dx: 28, dy: 0), CGVector(dx: -28, dy: 0),
                       CGVector(dx: 0, dy: -18), CGVector(dx: 0, dy: 18)] {
            let start = banner.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            start.press(forDuration: 0.05, thenDragTo: start.withOffset(offset))
            let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: banner)
            XCTAssertEqual(XCTWaiter.wait(for: [gone], timeout: 3), .completed)
            XCTAssertFalse(app.staticTexts["details"].exists, "A swipe opened details")
            app.buttons["show"].tap()
            XCTAssertTrue(banner.waitForExistence(timeout: 3))
        }
        banner.swipeLeft()
        let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: banner)
        XCTAssertEqual(XCTWaiter.wait(for: [gone], timeout: 3), .completed)
        XCTAssertFalse(app.staticTexts["details"].exists)
        app.buttons["show"].tap()
        XCTAssertTrue(banner.waitForExistence(timeout: 3))
        banner.tap()
        XCTAssertTrue(app.staticTexts["details"].waitForExistence(timeout: 3), "A tap did not open details")
    }
}
''')
        spec = {
            'name': 'BannerFixture', 'options': {'deploymentTarget': {'iOS': '17.0'}},
            'settings': {'base': {'SWIFT_VERSION': '6.0', 'CODE_SIGNING_ALLOWED': 'NO', 'GENERATE_INFOPLIST_FILE': 'YES'}},
            'targets': {
                'BannerFixture': {'type': 'application', 'platform': 'iOS', 'sources': ['App'],
                                  'settings': {'base': {'PRODUCT_BUNDLE_IDENTIFIER': 'dev.oath.BannerGestureFixture'}}},
                'BannerTests': {'type': 'bundle.ui-testing', 'platform': 'iOS', 'sources': ['Tests'],
                                'dependencies': [{'target': 'BannerFixture'}],
                                'settings': {'base': {'PRODUCT_BUNDLE_IDENTIFIER': 'dev.oath.BannerGestureFixture.tests',
                                                      'TEST_TARGET_NAME': 'BannerFixture'}}}},
            'schemes': {'BannerFixture': {'build': {'targets': {'BannerFixture': 'all'}},
                                         'test': {'targets': ['BannerTests']}}}}
        (directory / 'project.json').write_text(json.dumps(spec))
        subprocess.run(['xcodegen', 'generate', '--spec', 'project.json'], cwd=directory, check=True)
        device = subprocess.check_output(['xcrun', 'simctl', 'create', 'Oath Banner Gesture Check',
            device_type, args.runtime], text=True).strip()
        try:
            subprocess.run(['xcodebuild', '-project', str(directory / 'BannerFixture.xcodeproj'),
                '-scheme', 'BannerFixture', '-destination', 'platform=iOS Simulator,id=' + device,
                '-derivedDataPath', '/tmp/oath-banner-gesture-build', '-parallel-testing-enabled', 'NO',
                '-resultBundlePath', '/tmp/oath-banner-gesture-' + device + '.xcresult', 'test'], check=True)
        finally:
            devices = json.loads(subprocess.check_output(['xcrun', 'simctl', 'list', 'devices', '-j'], text=True))['devices']
            current = next((d for group in devices.values() for d in group if d['udid'] == device), None)
            if current and current['state'] != 'Shutdown':
                subprocess.run(['xcrun', 'simctl', 'shutdown', device], check=True)
            subprocess.run(['xcrun', 'simctl', 'delete', device], check=True)
        print('Passed production banner short swipes in four directions, full swipe, tap-to-details, and stale-identity guards.')


if __name__ == '__main__':
    main()
