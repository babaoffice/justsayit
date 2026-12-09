import Foundation
import JSICore

// Keeps a subscription licence current. When the saved licence is within 30 days of its end (or past it), the app asks the
// Worker once a day for a fresh one: it sends the licence text only (no audio, no history, no identifiers of this Mac) and
// the Worker answers with a new licence if the Stripe subscription is still paid. Offline is fine: the old licence keeps
// working until its own end plus the grace days. Without a licence (or a hand-made one with no subscription) the app never
// makes this call. The rules live in JSICore (`LicenseService.shouldRefresh` / `acceptRefresh`), tested there.

@MainActor
final class LicenseRefresher {
  static let shared = LicenseRefresher()
  private var timer: Timer?
  private var running = false
  private let session: URLSession = {
    let c = URLSessionConfiguration.ephemeral
    c.timeoutIntervalForRequest = 15
    c.waitsForConnectivity = false
    return URLSession(configuration: c)
  }()

  /// At launch, then every few hours (`shouldRefresh` itself allows one attempt a day).
  func start(entitlements: Entitlements = .shared) {
    check(entitlements)
    timer?.invalidate()
    timer = Timer.scheduledTimer(withTimeInterval: 6 * 3600, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated { self?.check(entitlements) }
    }
  }

  func check(_ entitlements: Entitlements) {
    guard !running, let payload = entitlements.licence, let text = entitlements.licenceText,
          LicenseService.shouldRefresh(payload, lastAttempt: entitlements.lastRefreshAttempt) else { return }
    running = true
    entitlements.lastRefreshAttempt = Date()
    Task { [session] in
      defer { running = false }
      var req = URLRequest(url: LicenseService.refreshURL)
      req.httpMethod = "POST"
      req.setValue("text/plain; charset=utf-8", forHTTPHeaderField: "Content-Type")
      req.httpBody = Data(License.normalise(text).utf8)
      guard let (data, resp) = try? await session.data(for: req), (resp as? HTTPURLResponse)?.statusCode == 200,
            let fresh = LicenseService.acceptRefresh(responseBody: data, current: payload) else { return }
      // The licence may have been replaced or removed while the request ran: only swap the one we asked about.
      if entitlements.licenceText == text { entitlements.replaceLicence(with: fresh.text) }
    }
  }
}
