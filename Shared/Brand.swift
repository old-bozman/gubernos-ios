import Foundation

// The product name (project.yml APP_NAME → each target's CFBundleDisplayName): for text the app shows.
enum Brand {
  static let name = Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? "Gubernos"
  static let install = URL(string: "https://gubernos.app/#install")! // how to set up the Mac side (the site)
}
