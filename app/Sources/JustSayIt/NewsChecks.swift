import Foundation
import JSICore

/// Scripted checks of the news feed, the once-a-day fetch gate, the "What's new" rules and the first-run tour logic.
/// Everything runs on isolated UserDefaults suites and a temporary folder: the real defaults, the support folder and the
/// network are never touched. `--check-stores` and `--selftest-ui` both run it.
@MainActor
enum NewsChecks {
  static func run() -> [(name: String, ok: Bool)] {
    var out: [(String, Bool)] = []
    func check(_ name: String, _ ok: Bool) { out.append((name, ok)) }

    func suite(_ tag: String) -> (UserDefaults, () -> Void) {
      let name = "justsayit.selfcheck.news.\(tag).\(UUID().uuidString)"
      let d = UserDefaults(suiteName: name)!
      return (d, { d.removePersistentDomain(forName: name) })
    }
    func feed(_ posts: String) -> Data { Data(#"{"posts":[\#(posts)]}"#.utf8) }
    func post(_ id: String, version: String? = nil, date: String = "2026-12-09", title: String = "T", bullets: String = #"["a"]"#,
              tag: String = "release", link: String = "") -> String {
      #"{"id":"\#(id)","version":\#(version.map { "\"\($0)\"" } ?? "null"),"date":"\#(date)","title":"\#(title)","bullets":\#(bullets),"tag":"\#(tag)"\#(link)}"#
    }

    // MARK: the bundled feed (a copy of site/news.json)
    let bundled = NewsFeed.bundled()
    check("news: the bundled feed parses and has posts", bundled.count >= 12)
    check("news: bundled posts have unique ids, 2 to 4 short bullets and a real date",
          Set(bundled.map(\.id)).count == bundled.count
          && bundled.allSatisfy { (2...4).contains($0.bullets.count) && $0.bullets.allSatisfy { $0.count <= 120 } && $0.dateValue != nil })
    check("news: bundled posts are newest first", zip(bundled, bundled.dropFirst()).allSatisfy { $0.date >= $1.date })
    let releases = ["0.2.0", "0.3.0", "0.3.1", "0.4.0", "0.4.1", "0.5.1", "0.5.2", "0.5.3", "0.5.4", "0.5.5", "0.5.6"]
    check("news: every shipped release v0.2.0 to v0.5.6 has a post (0.5.0 was never sent out)",
          releases.allSatisfy { v in bundled.contains { $0.version == v && $0.tag == .release } } && !bundled.contains { $0.version == "0.5.0" })
    let milestones = ["windows-beta", "cloud-is-here", "tip-hold-key", "tip-dictionary"]
    check("news: Windows beta, Cloud and the two tips are there",
          milestones.allSatisfy { id in bundled.contains { $0.id == id } } && bundled.filter { $0.tag == .tip }.count >= 2)
    func mentions(_ v: String, _ word: String) -> Bool {
      bundled.first { $0.version == v }.map { ($0.title + " " + $0.bullets.joined(separator: " ")).localizedCaseInsensitiveContains(word) } ?? false
    }
    check("news: the Plan page, History notes and the Models page each have a post",
          mentions("0.5.6", "Plan page") && mentions("0.5.2", "note") && mentions("0.5.3", "Models page"))
    let rawPosts = ((try? JSONSerialization.jsonObject(with: Data(newsBundledJSON.utf8))) as? [String: Any])?["posts"] as? [[String: Any]] ?? []
    check("news: every link written in the bundled feed passed the link rules (none was dropped)",
          rawPosts.filter { $0["link"] != nil }.count == bundled.compactMap(\.link).count && bundled.compactMap(\.link).count >= 5)
    let siteFile = ["../site/news.json", "site/news.json"].first { FileManager.default.fileExists(atPath: $0) }
    if let siteFile, let data = FileManager.default.contents(atPath: siteFile) {
      check("news: the bundled copy equals site/news.json (run tools/sync-news.sh if not)",
            NewsFeed.parse(data) == bundled)
    }

    // MARK: reading a feed
    check("news parse: text that is not a feed is refused", NewsFeed.parse(Data("hello".utf8)) == nil
          && NewsFeed.parse(Data(#"{"posts":"x"}"#.utf8)) == nil && NewsFeed.parse(Data(#"{"nope":[]}"#.utf8)) == nil)
    check("news parse: a bad post is skipped, the good one stays",
          NewsFeed.parse(feed(post("a") + "," + #"{"id":"b"}"# + "," + post("c", date: "09/12/2026") + "," + post("d", bullets: "[]")))?.map(\.id) == ["a"])
    check("news parse: a repeated id keeps the first", NewsFeed.parse(feed(post("a", title: "one") + "," + post("a", title: "two")))?.map { $0.title } == ["one"])
    check("news parse: an unknown tag is News, control characters and long text are cut",
          { () -> Bool in
            let p = NewsFeed.parse(feed(post("a", title: "Hi\\u0007 there", bullets: #"["\#(String(repeating: "x", count: 500))"]"#, tag: "weird")))?.first
            return p?.tag == .news && p?.title == "Hi there" && p?.bullets.first?.count == 240
          }())
    func linked(_ url: String) -> NewsLink? {
      NewsFeed.parse(feed(post("a", link: #","link":{"label":"Open","url":"\#(url)"}"#)))?.first?.link
    }
    check("news links: app:plan, app:models, app:history and our server are kept; nothing else is",
          linked("app:plan")?.page == .models && linked("app:models")?.page == .models && linked("app:history")?.page == .history
          && linked("https://justsayit-beta.justsayit.workers.dev/")?.web != nil
          && linked("http://justsayit-beta.justsayit.workers.dev/") == nil && linked("https://evil.example/x") == nil
          && linked("javascript:alert(1)") == nil && linked("app:nowhere") == nil && linked("file:///etc/passwd") == nil)
    check("news parse: a feed over 256 KB is refused", NewsFeed.parse(Data(repeating: 0x20, count: NewsFeed.maxBytes + 1)) == nil)

    // MARK: merging and versions
    let b = NewsFeed.parse(feed(post("old", version: "0.1.0", date: "2026-12-01") + "," + post("same", date: "2026-12-05", title: "bundled")))!
    let r = NewsFeed.parse(feed(post("same", date: "2026-12-05", title: "remote") + "," + post("new", version: "0.9.0", date: "2026-12-20")))!
    let m = NewsFeed.merge(bundled: b, remote: r)
    check("news merge: new posts join, a remote post replaces the bundled one with its id, newest first",
          m.map { $0.id } == ["new", "same", "old"] && m.first { $0.id == "same" }?.title == "remote")
    check("news versions: compared as numbers", NewsFeed.compareVersions("0.5.10", "0.5.9") == 1 && NewsFeed.compareVersions("0.5", "0.5.0") == 0
          && NewsFeed.compareVersions("0.4.1", "0.5.0") == -1 && NewsFeed.compareVersions("1.0", "0.9.9") == 1)

    // MARK: the once-a-day gate
    let now = Date(timeIntervalSince1970: 2_000_000_000)
    check("fetch gate: never fetched means due", NewsRules.fetchDue(last: nil, now: now))
    check("fetch gate: 23 h later is not due, 24 h later is",
          !NewsRules.fetchDue(last: now.addingTimeInterval(-23 * 3600), now: now) && NewsRules.fetchDue(last: now.addingTimeInterval(-24 * 3600), now: now))
    check("fetch gate: a saved time in the future (clock set back) does not block the feed",
          NewsRules.fetchDue(last: now.addingTimeInterval(5 * 3600), now: now) && !NewsRules.fetchDue(last: now.addingTimeInterval(1800), now: now))

    let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("jsi-newscheck-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tmp) }
    let cache = tmp.appendingPathComponent("news.json")
    let (d1, clean1) = suite("fetch")
    defer { clean1() }
    let store = NewsStore(live: true, defaults: d1, cacheURL: cache, currentVersion: "0.5.6", bundled: b, freshInstall: false)
    check("fetch gate (store): the first call is due, a second one at once is not, a day later it is again",
          store.beginFetchIfDue(now: now) && !store.beginFetchIfDue(now: now.addingTimeInterval(60))
          && !store.beginFetchIfDue(now: now.addingTimeInterval(23 * 3600)) && store.beginFetchIfDue(now: now.addingTimeInterval(24 * 3600 + 1)))
    check("fetch gate (store): the time of the last try is saved in the store's own defaults", d1.object(forKey: NewsStore.lastFetchKey) is Date)
    let reopened = NewsStore(live: true, defaults: d1, cacheURL: cache, currentVersion: "0.5.6", bundled: b, freshInstall: false)
    check("fetch gate (store): a new launch still waits out the day", !reopened.beginFetchIfDue(now: now.addingTimeInterval(24 * 3600 + 60)))
    check("fetch: junk from the server changes nothing and is not cached",
          !store.ingest(Data("<html>".utf8)) && store.posts.count == 2 && !FileManager.default.fileExists(atPath: cache.path))
    check("fetch: a good feed is merged, shows as unread and is cached", store.ingest(feed(post("new", version: "0.9.0", date: "2026-12-20")))
          && store.posts.first?.id == "new" && store.hasUnseen && store.isUnseen(store.posts[0]))
    let perms = (try? FileManager.default.attributesOfItem(atPath: cache.path))?[.posixPermissions] as? Int
    check("fetch: the cache file is mode 0600", perms == 0o600)
    let again = NewsStore(live: true, defaults: d1, cacheURL: cache, currentVersion: "0.5.6", bundled: b, freshInstall: false)
    check("fetch: the cache is read again on the next launch", again.posts.map { $0.id } == ["new", "same", "old"])
    store.markAllSeen()
    check("news dot: reading the posts clears it, and it stays cleared after a relaunch",
          !store.hasUnseen && !NewsStore(live: true, defaults: d1, cacheURL: cache, currentVersion: "0.5.6", bundled: b, freshInstall: false).hasUnseen)
    let preview = NewsStore(live: false, currentVersion: "0.5.6", bundled: b, freshInstall: true)
    check("preview store: gates in memory, starts with everything read, never fetches by itself",
          preview.beginFetchIfDue(now: now) && !preview.beginFetchIfDue(now: now) && !preview.hasUnseen)

    // MARK: "What's new" after an update
    let posts = NewsFeed.parse(feed(post("v1", version: "0.5.6") + "," + post("v2", version: "0.5.7") + "," + post("tip", tag: "tip")))!
    check("what's new: shown for an update whose post exists",
          NewsRules.whatsNew(lastVersion: "0.5.6", current: "0.5.7", freshInstall: false, posts: posts)?.id == "v2")
    check("what's new: not again on the same version", NewsRules.whatsNew(lastVersion: "0.5.7", current: "0.5.7", freshInstall: false, posts: posts) == nil)
    check("what's new: nothing when the new version has no post", NewsRules.whatsNew(lastVersion: "0.5.7", current: "0.5.8", freshInstall: false, posts: posts) == nil)
    check("what's new: not for a downgrade", NewsRules.whatsNew(lastVersion: "0.5.7", current: "0.5.6", freshInstall: false, posts: posts) == nil)
    check("what's new: an existing user's first run of this feature counts as an update, a fresh install gets none",
          NewsRules.whatsNew(lastVersion: nil, current: "0.5.7", freshInstall: false, posts: posts)?.id == "v2"
          && NewsRules.whatsNew(lastVersion: nil, current: "0.5.7", freshInstall: true, posts: posts) == nil)
    check("news dot: a fresh install has read everything it ships with; an update leaves the new version's post unread",
          NewsRules.initialSeen(posts: posts, current: "0.5.7", freshInstall: true).count == 3
          && NewsRules.initialSeen(posts: posts, current: "0.5.7", freshInstall: false) == ["v1", "tip"])
    let (d2, clean2) = suite("whatsnew")
    defer { clean2() }
    d2.set("existing", forKey: FirstRun.kindKey)
    let upd = NewsStore(live: true, defaults: d2, cacheURL: tmp.appendingPathComponent("x.json"), currentVersion: "0.5.7", bundled: posts)
    upd.prepareWhatsNew()
    check("what's new (store): the card is set once, the version is remembered, the post is unread until dismissed",
          upd.whatsNew?.id == "v2" && d2.string(forKey: NewsStore.lastVersionKey) == "0.5.7" && upd.isUnseen(upd.whatsNew!))
    upd.dismissWhatsNew()
    let relaunch = NewsStore(live: true, defaults: d2, cacheURL: tmp.appendingPathComponent("x.json"), currentVersion: "0.5.7", bundled: posts)
    relaunch.prepareWhatsNew()
    check("what's new (store): dismissed, it never comes back and the dot is gone", upd.whatsNew == nil && relaunch.whatsNew == nil && !relaunch.hasUnseen)

    // MARK: first run and the tour
    let (d3, clean3) = suite("fresh")
    defer { clean3() }
    check("first run: an empty defaults domain is a fresh install and shows the tour",
          !FirstRun.looksLikeExistingUser(d3) && OnboardingRules.shouldShow(d3) && d3.string(forKey: FirstRun.kindKey) == "fresh")
    d3.set("1.2.3", forKey: "SUHasLaunchedBefore")   // Sparkle writes this on its first start: the decision was already saved
    check("first run: the saved decision survives Sparkle's own mark, so a relaunch mid-tour shows it again", OnboardingRules.shouldShow(d3))
    d3.set(true, forKey: OnboardingRules.doneKey)
    check("first run: finished or skipped, the tour never shows again", !OnboardingRules.shouldShow(d3))
    for (key, value) in [(HistoryStore.retentionKey, "forever"), (HotkeySettings.defaultsKey, "mod:rightOption"), ("SUHasLaunchedBefore", true),
                         (LanguagePreference.defaultsKey, ["en"])] as [(String, Any)] {
      let (d, clean) = suite("existing")
      defer { clean() }
      d.set(value, forKey: key)
      check("first run: \(key) already set means an existing user, no tour", FirstRun.looksLikeExistingUser(d) && !OnboardingRules.shouldShow(d) && d.string(forKey: FirstRun.kindKey) == "existing")
    }
    let (d4, clean4) = suite("tour")
    defer { clean4() }
    let tour = OnboardingCenter(live: true, defaults: d4)
    check("tour: starts visible on step 1 for a fresh install", tour.visible && tour.step == 0)
    tour.back()
    for _ in 0..<10 { tour.next() }
    check("tour: Back stops at the first step and Continue at the last (six steps)", tour.step == 5 && tour.isLast && OnboardingRules.stepCount == 6)
    tour.back(); tour.back()
    check("tour: Back goes back", tour.step == 3)
    tour.saveLanguages(["yue", "en"])
    tour.skip()
    check("tour: Skip closes it, saves 'done' in its own defaults and keeps the languages chosen",
          !tour.visible && d4.bool(forKey: OnboardingRules.doneKey) && LanguagePreference.stored(d4) == ["yue", "en"])
    check("tour: after Skip a relaunch does not show it", !OnboardingCenter(live: true, defaults: d4).visible)
    tour.restart()
    check("tour: 'Show onboarding again' opens it on step 1 without touching 'done'", tour.visible && tour.step == 0 && d4.bool(forKey: OnboardingRules.doneKey))
    let (d5, clean5) = suite("skipearly")
    defer { clean5() }
    let early = OnboardingCenter(live: true, defaults: d5)
    early.skip()
    check("tour: skipped before the language step leaves Auto saved, so the language card does not come up after it",
          LanguagePreference.isSet(d5) && LanguagePreference.stored(d5).isEmpty)
    check("tour: the preview's tour never writes anything", { () -> Bool in
      let t = OnboardingCenter(live: false, visible: true, step: 2)
      t.saveLanguages(["en"]); t.finish()
      return t.step == 2 && !t.visible
    }())
    check("tour: the model download percentage is read from the status line",
          OnboardingRules.downloadProgress(from: "Downloading models… 42%") == 0.42 && OnboardingRules.downloadProgress(from: "Loading models…") == nil
          && OnboardingRules.downloadProgress(from: "Downloading models… 100%") == 1)
    return out
  }
}
