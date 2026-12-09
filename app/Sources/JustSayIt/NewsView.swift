import AppKit
import SwiftUI

// The News page (a timeline of releases, news and tips, newest first), the "What's new" card shown once after an update,
// the sidebar dot, and the About card in Settings (Release history, Show onboarding again). The data is News.swift.

// MARK: - the page

struct NewsView: View {
  @EnvironmentObject var model: MainModel
  @ObservedObject private var news: NewsStore
  /// The posts that were unread when the page opened: they carry a "New" mark even though opening the page reads them.
  @State private var fresh: Set<String> = []
  @State private var opened = false

  init(news: NewsStore) { _news = ObservedObject(wrappedValue: news) }

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 18) {
        PageHeader(title: "News", subtitle: "What's new in JustSayIt, newest first.")
        VStack(spacing: 0) {
          ForEach(Array(news.posts.enumerated()), id: \.element.id) { i, post in
            TimelineRow(post: post, current: post.version == news.currentVersion, isNew: fresh.contains(post.id),
                        first: i == 0, last: i == news.posts.count - 1) { open(post.link) }
          }
        }
      }
      .padding(.horizontal, 28)
      .padding(.top, 44)
      .padding(.bottom, 28)
      .frame(maxWidth: 760)
      .frame(maxWidth: .infinity)
    }
    .onAppear {
      guard !opened else { return }
      opened = true
      fresh = Set(news.posts.filter(news.isUnseen).map(\.id))
      news.markAllSeen()
    }
  }

  private func open(_ link: NewsLink?) {
    guard let link else { return }
    if let page = link.page { model.page = page } else if let url = link.web, model.live { NSWorkspace.shared.open(url) }
  }
}

private struct TimelineRow: View {
  let post: NewsPost
  let current: Bool
  let isNew: Bool
  let first: Bool
  let last: Bool
  let open: () -> Void

  var body: some View {
    HStack(alignment: .top, spacing: 14) {
      VStack(spacing: 0) {
        Rectangle().fill(first ? Color.clear : Theme.divider).frame(width: 2, height: 22)
        node
        Rectangle().fill(last ? Color.clear : Theme.divider).frame(width: 2).frame(maxHeight: .infinity)
      }
      .frame(width: 14)
      NewsCard(post: post, current: current, isNew: isNew, open: open)
        .padding(.bottom, last ? 0 : 14)
    }
    .accessibilityElement(children: .contain)
  }

  private var node: some View {
    ZStack {
      Circle().fill(current ? Theme.blue : (post.tag == .release ? Theme.blueWashStrong : Theme.field))
      if current { Circle().stroke(Theme.blue.opacity(0.28), lineWidth: 4).frame(width: 18, height: 18) }
    }
    .frame(width: 10, height: 10)
    .padding(.vertical, 2)
    .accessibilityHidden(true)
  }
}

private struct NewsCard: View {
  let post: NewsPost
  let current: Bool
  let isNew: Bool
  let open: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack(spacing: 8) {
        TagChip(tag: post.tag)
        if let v = post.version {
          Text("v\(v)").textRole(.support, color: Theme.ink2, weight: .semibold)
            .padding(.horizontal, 8).frame(height: 20)
            .background(Capsule(style: .continuous).fill(Theme.field))
        }
        if current {
          Label("You have this", systemImage: "checkmark")
            .labelStyle(.titleAndIcon)
            .font(Theme.font(11, .semibold))
            .foregroundStyle(Theme.greenText)
            .padding(.horizontal, 8).frame(height: 20)
            .background(Capsule(style: .continuous).fill(Theme.green.opacity(0.16)))
        }
        if isNew {
          Text("New").font(Theme.font(11, .bold)).foregroundStyle(.white)
            .padding(.horizontal, 8).frame(height: 20)
            .background(Capsule(style: .continuous).fill(Theme.blue))
        }
        Spacer(minLength: 8)
        Text(post.dateText).textRole(.support, color: Theme.ink3)
      }
      Text(post.title).font(Theme.font(18, .semibold)).foregroundStyle(Theme.ink).fixedSize(horizontal: false, vertical: true)
      VStack(alignment: .leading, spacing: 6) {
        ForEach(Array(post.bullets.enumerated()), id: \.offset) { _, b in
          HStack(alignment: .firstTextBaseline, spacing: 9) {
            Circle().fill(Theme.blueText.opacity(0.7)).frame(width: 5, height: 5).offset(y: -2)
            Text(b).textRole(.body, color: Theme.ink2).fixedSize(horizontal: false, vertical: true)
          }
        }
      }
      if let link = post.link {
        HStack {
          Button(action: open) { Label(link.label, systemImage: "arrow.right") .labelStyle(.titleAndIcon) }
            .buttonStyle(PillButtonStyle(kind: .primary))
            .accessibilityLabel(link.label)
          Spacer(minLength: 0)
        }
        .padding(.top, 2)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .card(padding: 16, lift: true)
    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Theme.blue, lineWidth: 1.5).opacity(current ? 0.55 : 0))
  }
}

private struct TagChip: View {
  let tag: NewsTag
  var body: some View {
    HStack(spacing: 5) {
      Image(systemName: symbol).font(.system(size: 9, weight: .bold))
      Text(tag.label).font(Theme.font(11, .semibold))
    }
    .foregroundStyle(tag == .tip ? Theme.ink2 : Theme.blueText)
    .padding(.horizontal, 8).frame(height: 20)
    .background(Capsule(style: .continuous).fill(tag == .tip ? Theme.field : Theme.blueWash))
  }
  private var symbol: String {
    switch tag {
    case .release: "shippingbox.fill"
    case .news: "megaphone.fill"
    case .tip: "lightbulb.fill"
    }
  }
}

// MARK: - sidebar dot

/// A small blue dot after "News" while there is a post that has not been read.
struct NewsDot: View {
  @State private var pop = false
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    Circle()
      .fill(Theme.blue)
      .frame(width: 8, height: 8)
      .overlay(Circle().stroke(Theme.sidebar, lineWidth: 1.5))
      .scaleEffect(pop ? 1 : 0.4)
      .onAppear {
        if reduceMotion { pop = true } else { withAnimation(.spring(response: 0.35, dampingFraction: 0.55).delay(0.15)) { pop = true } }
      }
      .accessibilityLabel("New posts")
  }
}

/// The dot in the sidebar row: it watches the store itself, so it goes away the moment the News page has been opened.
struct SidebarNewsDot: View {
  @ObservedObject var news: NewsStore
  var body: some View { if news.hasUnseen { NewsDot().transition(.opacity) } }
}

// MARK: - what's new

/// The backdrop and the compact card, over the whole window, once after an update.
struct WhatsNewLayer: View {
  @ObservedObject var model: MainModel
  @ObservedObject var news: NewsStore
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    ZStack {
      if let post = news.whatsNew {
        Color.black.opacity(0.30).ignoresSafeArea().transition(.opacity)
          .onTapGesture { news.dismissWhatsNew() }
        WhatsNewCard(post: post,
                     seeAll: { news.dismissWhatsNew(); model.page = .news },
                     dismiss: { news.dismissWhatsNew() })
          .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.97)))
      }
    }
    .animation(reduceMotion ? nil : Theme.panel, value: news.whatsNew?.id)
  }
}

struct WhatsNewCard: View {
  let post: NewsPost
  let seeAll: () -> Void
  let dismiss: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      HStack(spacing: 14) {
        LogoMark(size: 46)
        VStack(alignment: .leading, spacing: 2) {
          Text(post.version.map { "What's new in \($0)" } ?? "What's new").font(Theme.font(21, .bold)).foregroundStyle(Theme.ink)
          Text(post.dateText).textRole(.support, color: Theme.ink3)
        }
        Spacer(minLength: 0)
      }
      VStack(alignment: .leading, spacing: 10) {
        Text(post.title).textRole(.body, weight: .semibold)
        ForEach(Array(post.bullets.enumerated()), id: \.offset) { _, b in
          HStack(alignment: .firstTextBaseline, spacing: 9) {
            Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)).foregroundStyle(Theme.green)
            Text(b).textRole(.body, color: Theme.ink2).fixedSize(horizontal: false, vertical: true)
          }
        }
      }
      HStack(spacing: 10) {
        Button("See all news", action: seeAll).buttonStyle(PillButtonStyle(kind: .primary))
        Spacer(minLength: 8)
        Button { dismiss() } label: { Text("Got it").frame(width: 96) }
          .buttonStyle(BigButtonStyle())
          .keyboardShortcut(.defaultAction)
      }
    }
    .padding(24)
    .frame(width: 460)
    .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Theme.card))
    .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Theme.border, lineWidth: 1))
    .shadow(color: Theme.shadow.opacity(3), radius: 28, x: 0, y: 10)
    .accessibilityElement(children: .contain)
    .accessibilityLabel(post.version.map { "What's new in \($0)" } ?? "What's new")
  }
}

// MARK: - Settings > About

/// "Release history" opens the News page; "Show onboarding again" brings the first-run tour back.
struct AboutSettingsView: View {
  @EnvironmentObject var model: MainModel

  var body: some View {
    SettingsCard {
      HStack(alignment: .center, spacing: 16) {
        SectionHeader(symbol: "newspaper", title: "Release history",
                      detail: "Every version and what changed, newest first.")
        Spacer(minLength: 8)
        Button { model.page = .news } label: { Label("Open News", systemImage: "arrow.right") }
          .buttonStyle(PillButtonStyle(kind: .primary))
      }
      ThemeDivider()
      HStack(alignment: .center, spacing: 16) {
        SectionHeader(symbol: "hand.wave", title: "Show onboarding again",
                      detail: "The six short steps: permissions, your key, languages and a practice sentence.")
        Spacer(minLength: 8)
        Button("Show") { model.onboarding.restart() }
          .buttonStyle(PillButtonStyle(kind: .primary))
      }
    }
  }
}
