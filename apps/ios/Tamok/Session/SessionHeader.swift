import SwiftUI
import TamokClient
import TamokProtocol
import UIKit

/// The title menu exposes session details, alternate views and subagent history.
struct SessionHeader: View {
  let session: SessionSummary
  @Binding var mode: SessionDetailModel.Mode
  let subagentCount: Int
  var showSubagents: () -> Void
  var voice: VoiceModel?
  var onRename: (() -> Void)?
  var onClose: (() -> Void)?
  @Environment(HostStore.self) private var host: HostStore?

  private var identity: AgentIdentity {
    AgentIdentity(session: session)
  }

  private var details: String {
    [session.title, SessionFormatting.repoLine(session), identity.name, StatusStyle.label(for: session.state)]
      .compactMap(\.self).joined(separator: ", ")
  }

  var body: some View {
    SessionViewMenu(
      title: session.title, repo: SessionFormatting.repoLine(session), details: details,
      mode: $mode, subagentCount: subagentCount, showSubagents: showSubagents,
      readAloud: voice?.readAloud, handsFreeMode: voice?.handsFreeMode, voiceLanguage: voice?.language,
      onToggleReadAloud: voice.map { v in { v.setReadAloud(!v.readAloud) } },
      onToggleHandsFree: voice.map { v in { v.setHandsFreeMode(!v.handsFreeMode) } },
      onSelectVoiceLanguage: voice.map { v in { v.select($0) } },
      onPlayLatest: voice.map { v in { v.playLatest() } },
      onChangeVoice: voice.map { v in { v.showsVoicePicker = true } },
      onRename: onRename, onClose: onClose
    )
    .frame(maxWidth: .infinity)
    .frame(height: 44)
    // The state rides on the agent mark (TAM-150) instead of a dot beside the capsule.
    .overlay(alignment: .leading) {
      SessionStatusMark(
        state: session.state, uncertain: StatusStyle.isUncertain(session.statusSource),
        mark: identity.mark, installed: host?.agentMarks[identity.mark]
      )
      .dynamicTypeSize(...DynamicTypeSize.large)
      .padding(.leading, 5)
      .allowsHitTesting(false)
    }
    .controlGlass(interactive: true)
    .buttonStyle(.plain)
  }
}

/// The button fills its allocated column and is itself the menu trigger and VoiceOver element.
///
/// The menu is rebuilt only when what it shows changes. Replacing `button.menu` on every SwiftUI update (the chat
/// streams, the dictation waveform ticks) collapsed an open submenu, so Change Voice and Voice language flickered
/// shut before the user could choose. Its actions read the latest closures through the coordinator.
private struct SessionViewMenu: UIViewRepresentable {
  let title: String
  let repo: String?
  let details: String
  @Binding var mode: SessionDetailModel.Mode
  let subagentCount: Int
  let showSubagents: () -> Void
  let readAloud: Bool?
  let handsFreeMode: Bool?
  let voiceLanguage: VoiceLanguage?
  let onToggleReadAloud: (() -> Void)?
  let onToggleHandsFree: (() -> Void)?
  let onSelectVoiceLanguage: ((VoiceLanguage) -> Void)?
  let onPlayLatest: (() -> Void)?
  let onChangeVoice: (() -> Void)?
  let onRename: (() -> Void)?
  let onClose: (() -> Void)?

  final class Coordinator {
    var parent: SessionViewMenu
    var menuSignature: String?
    var labelSignature: String?

    init(parent: SessionViewMenu) {
      self.parent = parent
    }
  }

  func makeCoordinator() -> Coordinator {
    Coordinator(parent: self)
  }

  func makeUIView(context _: Context) -> UIButton {
    let button = UIButton(type: .system)
    button.showsMenuAsPrimaryAction = true
    button.contentHorizontalAlignment = .leading
    button.accessibilityIdentifier = "session-view-menu"
    button.accessibilityHint = "Choose Chat, Terminal or Changes"
    button.showsLargeContentViewer = true
    button.addInteraction(UILargeContentViewerInteraction())
    return button
  }

  func sizeThatFits(_ proposal: ProposedViewSize, uiView _: UIButton, context _: Context) -> CGSize? {
    CGSize(width: max(44, proposal.width ?? 44), height: 44)
  }

  func updateUIView(_ button: UIButton, context: Context) {
    let coordinator = context.coordinator
    coordinator.parent = self
    let labelSignature = [title, repo ?? "", details, mode.rawValue].joined(separator: "\u{1F}")
    if coordinator.labelSignature != labelSignature {
      coordinator.labelSignature = labelSignature
      configure(button)
    }
    if coordinator.menuSignature != menuSignature {
      coordinator.menuSignature = menuSignature
      button.menu = menu(coordinator)
    }
  }

  /// Everything the menu shows; the menu is rebuilt only when this changes.
  private var menuSignature: String {
    [
      details, mode.rawValue, String(subagentCount), readAloud.map(String.init) ?? "-",
      handsFreeMode.map(String.init) ?? "-",
      voiceLanguage?.rawValue ?? "-", onPlayLatest == nil ? "" : "p", onChangeVoice == nil ? "" : "v",
      onRename == nil ? "" : "r", onClose == nil ? "" : "c",
    ].joined(separator: "\u{1F}")
  }

  private func configure(_ button: UIButton) {
    var label = UIButton.Configuration.plain()
    label.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 36, bottom: 0, trailing: 8)
    label.titleAlignment = .leading
    label.titleLineBreakMode = .byTruncatingTail
    label.subtitleLineBreakMode = .byTruncatingMiddle
    label.image = UIImage(systemName: "chevron.down")
    label.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 11)
    label.imagePlacement = .trailing
    label.imagePadding = 3
    label.baseForegroundColor = Palette.Token.ink.uiColor

    var heading = AttributedString(title)
    let titleFont = Typography.uiFont(.subheadline, size: 15, weight: .semibold)
    heading.font = titleFont.withSize(min(15, titleFont.pointSize))
    label.attributedTitle = heading
    if let repo {
      var subtitle = AttributedString(repo)
      let repoFont = Typography.uiFont(.caption2, size: 11, weight: .regular)
      subtitle.font = repoFont.withSize(min(11, repoFont.pointSize))
      subtitle.foregroundColor = Palette.Token.inkSecondary.uiColor
      label.attributedSubtitle = subtitle
    }
    button.configuration = label
    button.accessibilityLabel = details
    button.accessibilityValue = mode.rawValue
    button.largeContentTitle = details
  }

  private func menu(_ coordinator: Coordinator) -> UIMenu {
    var items: [UIMenuElement] = SessionDetailModel.Mode.allCases.map { tab in
      UIAction(title: tab.rawValue, state: tab == mode ? .on : .off) { _ in coordinator.parent.mode = tab }
    }
    if subagentCount > 0 {
      let history = UIAction(
        title: "Subagents (\(subagentCount))",
        image: UIImage(systemName: "arrow.triangle.branch")
      ) { _ in
        coordinator.parent.showSubagents()
      }
      history.accessibilityIdentifier = "session-subagents-menu"
      items.append(history)
    }
    if let voiceMenu = voiceMenu(coordinator) {
      items.append(voiceMenu)
    }
    if onRename != nil {
      let rename = UIAction(title: "Rename…", image: UIImage(systemName: "pencil")) { _ in
        coordinator.parent.onRename?()
      }
      rename.accessibilityIdentifier = "session-rename-menu"
      items.append(rename)
    }
    if onClose != nil {
      let close = UIAction(
        title: "Close Terminal…", image: UIImage(systemName: "xmark.circle"), attributes: .destructive
      ) { _ in
        coordinator.parent.onClose?()
      }
      close.accessibilityIdentifier = "session-close-menu"
      items.append(close)
    }
    return UIMenu(title: details, children: items)
  }

  /// Read replies aloud, Play latest reply, Change Voice… and Voice language.
  private func voiceMenu(_ coordinator: Coordinator) -> UIMenu? {
    guard let readAloud, onToggleReadAloud != nil else { return nil }
    let toggle = UIAction(
      title: "Read replies aloud",
      image: UIImage(systemName: readAloud ? "speaker.wave.2.fill" : "speaker.wave.2"),
      state: readAloud ? .on : .off
    ) { _ in
      coordinator.parent.onToggleReadAloud?()
    }
    toggle.accessibilityIdentifier = "session-read-aloud-menu"
    var children: [UIMenuElement] = [toggle]
    if let handsFreeMode, onToggleHandsFree != nil {
      let handsFree = UIAction(
        title: "Hands-free (AirPods)",
        image: UIImage(systemName: handsFreeMode ? "waveform.circle.fill" : "airpods.gen3"),
        state: handsFreeMode ? .on : .off
      ) { _ in
        coordinator.parent.onToggleHandsFree?()
      }
      handsFree.accessibilityIdentifier = "session-hands-free-menu"
      children.append(handsFree)
    }
    if onPlayLatest != nil {
      let play = UIAction(title: "Play latest reply", image: UIImage(systemName: "play.circle")) { _ in
        coordinator.parent.onPlayLatest?()
      }
      play.accessibilityIdentifier = "session-play-latest-menu"
      children.append(play)
    }
    if onChangeVoice != nil {
      let change = UIAction(title: "Change Voice…", image: UIImage(systemName: "person.wave.2")) { _ in
        coordinator.parent.onChangeVoice?()
      }
      change.accessibilityIdentifier = "session-change-voice-menu"
      children.append(change)
    }
    if let voiceLanguage, onSelectVoiceLanguage != nil {
      let langs = VoiceLanguage.allCases.map { lang in
        UIAction(title: lang.name, state: lang == voiceLanguage ? .on : .off) { _ in
          coordinator.parent.onSelectVoiceLanguage?(lang)
        }
      }
      children.append(UIMenu(title: "Voice language", image: UIImage(systemName: "globe"), children: langs))
    }
    return UIMenu(title: "", options: .displayInline, children: children)
  }
}

/// Hysteresis keeps the optional subagent section from toggling again when its height changes.
struct SessionHeaderScroll {
  private(set) var collapsed = false

  mutating func scrolled(distance: CGFloat) {
    if distance > 52 {
      collapsed = true
    } else if distance <= 1 {
      collapsed = false
    }
  }
}

struct SessionPaneScroll: ViewModifier {
  var userScrolled: (CGFloat, CGFloat) -> Void
  @State private var scrolling = false

  func body(content: Content) -> some View {
    content
      .onScrollPhaseChange { _, phase in
        scrolling = phase == .interacting || phase == .decelerating
      }
      .onScrollGeometryChange(for: ScrollGeometry.self, of: { $0 }, action: { old, new in
        let previous = Self.offset(old)
        let offset = Self.offset(new)
        guard previous != offset else { return }
        if offset <= 1 || (scrolling && old.contentSize == new.contentSize && old.contentInsets == new.contentInsets
          && old.containerSize == new.containerSize)
        {
          userScrolled(previous, offset)
        }
      })
  }

  /// Ignore rubber-banding beyond either end, including its return trip.
  private static func offset(_ geometry: ScrollGeometry) -> CGFloat {
    let bottom = geometry.contentSize.height + geometry.contentInsets.bottom - geometry.containerSize.height
    return max(0, min(geometry.contentOffset.y, bottom) + geometry.contentInsets.top)
  }
}
