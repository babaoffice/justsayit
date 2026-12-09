import AppKit
import Foundation
import JSICore

// News: the release history and tips shown on the News page, the "What's new" card after an update, and the sidebar dot.
//
// One feed, `news.json` (site/news.json is the only place it is written; the app carries a copy, NewsBundled.swift,
// made by tools/sync-news.sh):
//   {"posts":[{"id","version","date","title","bullets":[…],"tag":"release|news|tip","link?":{"label","url"}}]}
// The app fetches https://…/news.json at most once a day (ephemeral session, short timeout, no redirects, silent on any
// failure) and keeps the last good copy in the support folder (mode 0600). Remote posts are merged with the bundled ones by id.
// `link.url` is either `app:<page>` (open that page of the window) or an https link to our own server.

enum NewsTag: String {
  case release, news, tip
  var label: String {
    switch self {
    case .release: "Release"
    case .news: "News"
    case .tip: "Tip"
    }
  }
}

struct NewsLink: Equatable {
  let label: String
  let url: String

  /// The window page an `app:` link opens (nil for an https link or an unknown page). `app:plan` is the Plan page.
  var page: MainPage? { Self.page(forTarget: url) }
  static func page(forTarget url: String) -> MainPage? {
    guard url.hasPrefix("app:") else { return nil }
    let name = String(url.dropFirst(4))
    return name == "plan" ? .models : MainPage(rawValue: name)
  }
  var web: URL? { url.hasPrefix("https://") ? URL(string: url) : nil }
}

struct NewsPost: Identifiable, Equatable {
  let id: String
  /// "0.5.6" for a release; nil for news and tips.
  let version: String?
  /// "2026-12-09".
  let date: String
  let title: String
  let bullets: [String]
  let tag: NewsTag
  let link: NewsLink?

  var dateValue: Date? { NewsFeed.dateFormatter.date(from: date) }
  var dateText: String { dateValue?.formatted(date: .abbreviated, time: .omitted) ?? date }
}

enum NewsFeed {
  static let feedURL = URL(string: LicenseService.baseURL + "/news.json")!
  static let maxBytes = 256 * 1024
  static let maxPosts = 100
  /// The only servers a remote post may link to.
  static let allowedHosts: Set<String> = [URL(string: LicenseService.baseURL)?.host ?? ""]

  static let dateFormatter: DateFormatter = {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.calendar = Calendar(identifier: .gregorian)
    f.timeZone = TimeZone(identifier: "Asia/Hong_Kong")
    f.dateFormat = "yyyy-MM-dd"
    return f
  }()

  /// Reads the feed. Returns nil when the data is not a feed at all; a post that does not fit the schema is skipped.
  /// Text is trimmed and cut to a sane length, links are checked (see `safeLink`).
  static func parse(_ data: Data) -> [NewsPost]? {
    guard data.count <= maxBytes,
          let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let raw = root["posts"] as? [[String: Any]] else { return nil }
    var seen = Set<String>()
    var out: [NewsPost] = []
    for p in raw.prefix(maxPosts) {
      guard let id = text(p["id"], max: 64), seen.insert(id).inserted,
            let title = text(p["title"], max: 120),
            let date = text(p["date"], max: 10), dateFormatter.date(from: date) != nil,
            let bullets = p["bullets"] as? [Any] else { continue }
      let lines = bullets.compactMap { text($0, max: 240) }.prefix(6)
      guard !lines.isEmpty else { continue }
      let version = text(p["version"], max: 20)
      let tag = (p["tag"] as? String).flatMap(NewsTag.init(rawValue:)) ?? .news
      var link: NewsLink?
      if let l = p["link"] as? [String: Any], let label = text(l["label"], max: 40), let url = text(l["url"], max: 300) {
        link = safeLink(label: label, url: url)
      }
      out.append(NewsPost(id: id, version: version, date: date, title: title, bullets: Array(lines), tag: tag, link: link))
    }
    return out
  }

  private static func text(_ v: Any?, max: Int) -> String? {
    guard let s = v as? String else { return nil }
    let clean = String(s.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) })
      .trimmingCharacters(in: .whitespacesAndNewlines)
    return clean.isEmpty ? nil : String(clean.prefix(max))
  }

  /// `app:<page>` for a page the window has, or https to one of our own hosts. Anything else is dropped.
  static func safeLink(label: String, url: String) -> NewsLink? {
    if url.hasPrefix("app:") {
      return NewsLink.page(forTarget: url) != nil ? NewsLink(label: label, url: url) : nil
    }
    if let u = URL(string: url), u.scheme == "https", let host = u.host, allowedHosts.contains(host) { return NewsLink(label: label, url: url) }
    return nil
  }

  /// The bundled posts with the remote ones added or replaced by id, newest date first (equal dates keep their order,
  /// remote-only posts first).
  static func merge(bundled: [NewsPost], remote: [NewsPost]) -> [NewsPost] {
    let remoteIds = Set(remote.map(\.id))
    let all = remote + bundled.filter { !remoteIds.contains($0.id) }
    return all.enumerated().sorted {
      $0.element.date != $1.element.date ? $0.element.date > $1.element.date : $0.offset < $1.offset
    }.map(\.element)
  }

  /// The posts that ship inside the app.
  static func bundled() -> [NewsPost] { parse(Data(newsBundledJSON.utf8)) ?? [] }

  /// 1, 0 or -1 for "0.5.10" against "0.5.9" (numbers, not text). Missing parts count as 0.
  static func compareVersions(_ a: String, _ b: String) -> Int {
    func parts(_ s: String) -> [Int] { s.split(separator: ".").map { Int($0.prefix { $0.isNumber }) ?? 0 } }
    let x = parts(a), y = parts(b)
    for i in 0..<max(x.count, y.count) {
      let l = i < x.count ? x[i] : 0, r = i < y.count ? y[i] : 0
      if l != r { return l > r ? 1 : -1 }
    }
    return 0
  }
}

// MARK: - rules (pure: the checks run them)

enum NewsRules {
  static let fetchInterval: TimeInterval = 86_400

  /// The feed is fetched when it never was, when a day has passed, or when the saved time is in the future (a clock that
  /// was set back must not stop the feed for good).
  static func fetchDue(last: Date?, now: Date, interval: TimeInterval = fetchInterval) -> Bool {
    guard let last else { return true }
    if last > now.addingTimeInterval(3600) { return true }
    return now.timeIntervalSince(last) >= interval
  }

  /// What the first open of this version shows. `lastVersion` is the version the window last saw (nil: never); a fresh
  /// install gets nothing (the tour is its welcome), an upgrade gets the post of the new version when there is one.
  static func whatsNew(lastVersion: String?, current: String, freshInstall: Bool, posts: [NewsPost]) -> NewsPost? {
    if let last = lastVersion {
      guard last != current, NewsFeed.compareVersions(current, last) > 0 else { return nil }
    } else if freshInstall {
      return nil
    }
    return posts.first { $0.version == current }
  }

  /// The ids counted as read the first time the app looks: a fresh install has read everything it ships with; an upgrade
  /// leaves the post of the new version unread, so the dot invites a look.
  static func initialSeen(posts: [NewsPost], current: String, freshInstall: Bool) -> Set<String> {
    Set(posts.filter { freshInstall || $0.version != current }.map(\.id))
  }
}

// MARK: - the first launch of a build

/// "Is this a new person or somebody updating?", decided once, before Sparkle or anything else writes a default (Sparkle
/// sets SUHasLaunchedBefore on its first start). Saved as `firstRunKind`, so a relaunch in the middle of the tour still
/// knows it is a fresh install. All of it works on the defaults it is given: the checks pass an isolated suite.
@MainActor
enum FirstRun {
  static let kindKey = "firstRunKind"
  enum Kind: String { case fresh, existing }

  /// Signs of an earlier use: a history setting, a dictation key, a saved language choice, or Sparkle's own mark.
  static func looksLikeExistingUser(_ d: UserDefaults) -> Bool {
    [HistoryStore.retentionKey, HotkeySettings.defaultsKey, "SUHasLaunchedBefore", LanguagePreference.defaultsKey]
      .contains { d.object(forKey: $0) != nil }
  }

  /// The saved kind; the first call saves it.
  @discardableResult
  static func classify(_ d: UserDefaults) -> Kind {
    if let raw = d.string(forKey: kindKey), let k = Kind(rawValue: raw) { return k }
    let k: Kind = looksLikeExistingUser(d) ? .existing : .fresh
    d.set(k.rawValue, forKey: kindKey)
    return k
  }

  static func isFresh(_ d: UserDefaults) -> Bool { classify(d) == .fresh }
}

// MARK: - the store

/// The news the window shows. `live` false (the preview): nothing is read from or written to the real defaults, the
/// network or the support folder; the state sits in memory.
@MainActor
final class NewsStore: ObservableObject {
  static let seenKey = "newsSeenIds"
  static let lastVersionKey = "newsLastVersion"
  static let lastFetchKey = "newsLastFetch"
  static let cacheFile = "news.json"

  /// The one the real app uses (reads the real defaults and the cache on first use).
  static let shared = NewsStore(live: true)

  @Published private(set) var posts: [NewsPost]
  @Published private(set) var seenIds: Set<String>
  /// The card "What's new in x.y.z", when it is due. Nil once dismissed.
  @Published var whatsNew: NewsPost?

  let currentVersion: String
  let live: Bool
  private let defaults: UserDefaults?
  private let cacheURL: URL?
  private let bundled: [NewsPost]
  private let freshInstall: Bool
  private var lastVersion: String?
  private var lastFetch: Date?
  private var fetching = false

  /// - Parameters:
  ///   - defaults: where the state is kept. nil: memory only.
  ///   - cacheURL: the 0600 file with the last feed that was fetched. nil: none.
  init(live: Bool, defaults: UserDefaults? = nil, cacheURL: URL? = nil, currentVersion: String? = nil,
       bundled: [NewsPost] = NewsFeed.bundled(), freshInstall: Bool? = nil, unseenInPreview: Bool = false) {
    self.live = live
    let d = live ? (defaults ?? .standard) : defaults
    self.defaults = d
    self.cacheURL = live ? (cacheURL ?? JSIPaths.supportDirectory.appendingPathComponent(Self.cacheFile)) : cacheURL
    let version = currentVersion ?? AppBridge.version
    self.currentVersion = version
    self.bundled = bundled
    let fresh = freshInstall ?? (d.map { FirstRun.isFresh($0) } ?? false)
    self.freshInstall = fresh
    lastVersion = d?.string(forKey: Self.lastVersionKey)
    lastFetch = d?.object(forKey: Self.lastFetchKey) as? Date
    var all = bundled
    if let cacheURL = self.cacheURL, case .data(let data) = PrivateFiles.readCapped(cacheURL, maxBytes: NewsFeed.maxBytes),
       let cached = NewsFeed.parse(data) {
      all = NewsFeed.merge(bundled: bundled, remote: cached)
    } else {
      all = NewsFeed.merge(bundled: bundled, remote: [])
    }
    posts = all
    if let saved = d?.stringArray(forKey: Self.seenKey) {
      seenIds = Set(saved)
    } else {
      seenIds = NewsRules.initialSeen(posts: all, current: version, freshInstall: fresh)
      if unseenInPreview, let first = all.first { seenIds.remove(first.id) }
      persistSeen()
    }
  }

  var hasUnseen: Bool { posts.contains { !seenIds.contains($0.id) } }
  func isUnseen(_ p: NewsPost) -> Bool { !seenIds.contains(p.id) }

  /// The post of the version that is running.
  var currentPost: NewsPost? { posts.first { $0.version == currentVersion } }

  func markAllSeen() {
    guard hasUnseen else { return }
    seenIds.formUnion(posts.map(\.id))
    persistSeen()
  }

  func markSeen(_ p: NewsPost) {
    guard seenIds.insert(p.id).inserted else { return }
    persistSeen()
  }

  private func persistSeen() { defaults?.set(Array(seenIds).sorted(), forKey: Self.seenKey) }

  // MARK: after an update

  /// Called when the window is first created in this run. Sets `whatsNew` when this is the first open of a new version,
  /// and remembers the version either way, so the card shows once.
  func prepareWhatsNew() {
    let due = NewsRules.whatsNew(lastVersion: lastVersion, current: currentVersion, freshInstall: freshInstall, posts: posts)
    if lastVersion != currentVersion {
      lastVersion = currentVersion
      defaults?.set(currentVersion, forKey: Self.lastVersionKey)
    }
    if let due { whatsNew = due }
  }

  func dismissWhatsNew() {
    if let p = whatsNew { markSeen(p) }
    whatsNew = nil
  }

  // MARK: the daily fetch

  /// True (and the try is recorded) when the feed is due: never fetched, a day since the last try, or a clock set back. The
  /// time is saved before the request, so a server that is down is asked once a day, not on every window focus.
  func beginFetchIfDue(now: Date = Date()) -> Bool {
    guard NewsRules.fetchDue(last: lastFetch, now: now) else { return false }
    lastFetch = now
    defaults?.set(now, forKey: Self.lastFetchKey)
    return true
  }

  /// Takes a fetched feed: merged with the bundled posts and kept (0600) for the next launch. False when it is not a feed.
  @discardableResult
  func ingest(_ data: Data) -> Bool {
    guard let remote = NewsFeed.parse(data), !remote.isEmpty else { return false }
    posts = NewsFeed.merge(bundled: bundled, remote: remote)
    if let cacheURL {
      try? FileManager.default.createDirectory(at: cacheURL.deletingLastPathComponent(), withIntermediateDirectories: true,
                                               attributes: [.posixPermissions: 0o700])
      try? PrivateFiles.writePrivate(String(decoding: data, as: UTF8.self), to: cacheURL)
    }
    return true
  }

  typealias Fetcher = (URL) async throws -> Data

  /// Fetches the feed when a day has passed since the last try. Silent: a failure changes nothing on screen.
  func refreshIfDue(now: Date = Date(), fetch: Fetcher? = nil) async {
    guard live || fetch != nil, !fetching, beginFetchIfDue(now: now) else { return }
    fetching = true
    defer { fetching = false }
    guard let data = try? await (fetch ?? Self.liveFetch)(NewsFeed.feedURL) else { return }
    ingest(data)
  }

  /// One GET: ephemeral session (no cookies, no cache, nothing kept), 8 s limit, https only, redirects refused, 256 KB at most.
  nonisolated static func liveFetch(_ url: URL) async throws -> Data {
    guard url.scheme == "https" else { throw URLError(.unsupportedURL) }
    let config = URLSessionConfiguration.ephemeral
    config.timeoutIntervalForRequest = 8
    config.timeoutIntervalForResource = 10
    config.waitsForConnectivity = false
    config.httpCookieStorage = nil
    config.urlCache = nil
    let session = URLSession(configuration: config, delegate: NoRedirects(), delegateQueue: nil)
    defer { session.finishTasksAndInvalidate() }
    var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 8)
    req.setValue("application/json", forHTTPHeaderField: "Accept")
    let (data, response) = try await session.data(for: req)
    guard (response as? HTTPURLResponse)?.statusCode == 200, data.count <= NewsFeed.maxBytes else { throw URLError(.badServerResponse) }
    return data
  }
}

private final class NoRedirects: NSObject, URLSessionTaskDelegate {
  func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                  newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
    completionHandler(nil)
  }
}
