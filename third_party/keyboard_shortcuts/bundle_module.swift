import Foundation

// SwiftPM generates `Bundle.module` for a package with resources; Bazel does
// not, so this stands in for it. The strings bundle is in the app's
// Contents/Resources. Unlike SwiftPM's accessor, a missing bundle falls back
// to the main bundle (untranslated keys) instead of crashing.
extension Foundation.Bundle {
	static let module: Bundle = {
		let name = "KeyboardShortcuts_KeyboardShortcuts.bundle"
		for base in [Bundle.main.resourceURL, Bundle.main.bundleURL] {
			if let url = base?.appendingPathComponent(name), let bundle = Bundle(url: url) {
				return bundle
			}
		}
		return Bundle.main
	}()
}
