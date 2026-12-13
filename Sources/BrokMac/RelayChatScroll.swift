import BrokKit
import SwiftUI

/// Holds the newest line in view while following and leaves wheel and trackpad motion to the scroll view.
struct RelayChatScroll<Column: View>: View {
  let thread: String
  let sent: Int
  let reduce: Bool
  @ViewBuilder let column: (ScrollViewProxy) -> Column
  @State private var following = true
  @State private var userScrolling = false
  @State private var returnID: UUID?
  @State private var viewport: CGFloat = 0
  @State private var legacyScroll = LegacyChatScroll()

  var body: some View {
    ScrollViewReader { proxy in
      trackedScroll(proxy)
        .scrollIndicators(.never)
        .brokHintViewport([.asksBefore, .checkIns])
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { viewport = $0 }
        .onChange(of: thread, initial: true) {
          following = true
          returnID = nil
          userScrolling = false
          // Wait for the new thread's column and end marker to be laid out.
          DispatchQueue.main.async { if following { scrollToEnd(proxy) } }
        }
        .onChange(of: sent) { glide(proxy) }
        .overlay(alignment: .bottom) {
          JumpToLatest(shown: !following, reduce: reduce) { glide(proxy) }.padding(.bottom, 10)
        }
    }
  }

  @ViewBuilder private func trackedScroll(_ proxy: ScrollViewProxy) -> some View {
    if #available(macOS 15, *) {
      ScrollView { transcript(proxy) }
        .defaultScrollAnchor(.bottom, for: .initialOffset)
        // SwiftUI adjusts the offset as part of layout, without a second scroll after each update.
        .defaultScrollAnchor(following && !userScrolling && returnID == nil ? .bottom : nil, for: .sizeChanges)
        .onScrollGeometryChange(for: ScrollReading.self) { ScrollReading($0) } action: { old, new in
          guard returnID == nil else { return }
          let moved = new.offset - old.offset
          // A layout change alone can move the offset, including when the work trail folds.
          guard userScrolling || (moved != 0 && old.extent == new.extent) else { return }
          updateFollowing(gap: new.gap, moved: moved)
        }
        .onScrollPhaseChange { _, phase, context in
          let scrolling = phase == .tracking || phase == .interacting || phase == .decelerating
          let wasScrolling = userScrolling
          if scrolling != wasScrolling { userScrolling = scrolling }
          if scrolling { returnID = nil }
          if wasScrolling, phase == .idle, following, ScrollReading(context.geometry).gap > 1 {
            scrollToEnd(proxy)
          }
        }
    } else {
      ScrollView {
        transcript(proxy)
          .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("BrokChatScroll")) } action: { frame in
            let old = legacyScroll.frame
            legacyScroll.frame = frame
            guard returnID == nil, viewport > 0 else { return }
            let gap = frame.maxY - viewport
            if let old, old.height == frame.height {
              updateFollowing(gap: gap, moved: old.minY - frame.minY)
            }
            if following, gap > 1, old?.height != frame.height { requestLegacyPin(proxy) }
          }
      }
      .coordinateSpace(name: "BrokChatScroll")
      .onChange(of: viewport) { if following { requestLegacyPin(proxy) } }
      .onDisappear { StreamRenderScheduler.shared.cancel(legacyScroll) }
    }
  }

  private func transcript(_ proxy: ScrollViewProxy) -> some View {
    VStack(spacing: 0) {
      column(proxy)
      Color.clear.frame(height: 0).id("end")
    }
    .frame(maxWidth: .infinity, minHeight: viewport, alignment: .top)
  }

  private func updateFollowing(gap: CGFloat, moved: CGFloat) {
    let next = TurnActivity.follows(following, gap: gap, moved: moved)
    if next != following { following = next }
  }

  private func scrollToEnd(_ proxy: ScrollViewProxy) {
    withTransaction(Transaction(animation: nil)) { proxy.scrollTo("end", anchor: .bottom) }
  }

  private func glide(_ proxy: ScrollViewProxy) {
    following = true
    guard !reduce else {
      scrollToEnd(proxy)
      return
    }
    let id = UUID()
    returnID = id
    withAnimation(.easeInOut(duration: 0.25)) {
      proxy.scrollTo("end", anchor: .bottom)
    } completion: {
      guard returnID == id else { return }
      returnID = nil
      if following { scrollToEnd(proxy) }
    }
  }

  private func requestLegacyPin(_ proxy: ScrollViewProxy) {
    StreamRenderScheduler.shared.schedule(legacyScroll) {
      guard following, returnID == nil, let frame = legacyScroll.frame, frame.maxY - viewport > 1 else { return }
      scrollToEnd(proxy)
    }
  }

  @available(macOS 15, *)
  private struct ScrollReading: Equatable {
    let offset: CGFloat
    let gap: CGFloat
    let extent: CGFloat

    init(_ geometry: ScrollGeometry) {
      offset = geometry.contentOffset.y
      gap = geometry.contentSize.height - geometry.visibleRect.maxY
      extent = geometry.contentSize.height - geometry.containerSize.height
    }
  }

  private final class LegacyChatScroll {
    var frame: CGRect?
  }
}

/// Over the chat's foot while the reader is away from the end: one click glides to the newest
/// words. It fades in over 0.3 s and out over 0.18 s, and nothing moves.
private struct JumpToLatest: View {
  let shown: Bool
  let reduce: Bool
  let action: () -> Void
  @Environment(\.palette) var p
  var body: some View {
    Button(action: action) {
      InterfaceIcon(systemName: "arrow.down", size: 12).foregroundStyle(p.ink)
        .frame(width: 30, height: 30)
        .background(p.card, in: Circle())
        .overlay(Circle().strokeBorder(p.line, lineWidth: 1))
        .contentShape(Circle())
    }
    .buttonStyle(AssistantPressStyle())
    .help("Jump to latest").accessibilityLabel("Jump to latest")
    // Hidden, it takes no click, no key and no VoiceOver stop.
    .opacity(shown ? 1 : 0).disabled(!shown).accessibilityHidden(!shown)
    .animation(reduce ? .linear(duration: Motion.reducedDuration) : shown ? .easeOut(duration: 0.3) : .easeIn(duration: 0.18),
               value: shown)
  }
}

