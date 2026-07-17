import Foundation
import Sparkle

@MainActor
final class UpdateService {
  private let controller: SPUStandardUpdaterController

  init() {
    controller = SPUStandardUpdaterController(
      startingUpdater: false,
      updaterDelegate: nil,
      userDriverDelegate: nil
    )
  }

  var isConfigured: Bool {
    guard
      let feed = Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") as? String,
      let url = URL(string: feed),
      url.scheme == "https",
      let key = Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") as? String,
      !key.isEmpty
    else {
      return false
    }
    return true
  }

  func startIfConfigured() {
    guard isConfigured else { return }
    controller.startUpdater()
  }

  func checkForUpdates() {
    guard isConfigured else { return }
    controller.checkForUpdates(nil)
  }
}
