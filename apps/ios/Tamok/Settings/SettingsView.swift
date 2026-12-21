import SwiftUI
import TamokClient
import TamokProtocol

/// Settings (TAM-50 mirrors the onboarding; TAM-55 adds machines): every paired machine, each with its own screen
/// (name, address, notifications on that machine, tools, devices, remove), "Pair another machine", notifications on
/// the phone, the Today card's page, appearance and the demo.
struct SettingsView: View {
  @Environment(AppModel.self) private var model
  @Environment(PushCoordinator.self) private var push
  @Environment(\.dismiss) private var dismiss
  @State private var showsOnboarding = false
  @State private var showsFeedback = false
  @AppStorage(AppAppearance.storageKey) private var appearance = AppAppearance.system.rawValue
  @AppStorage("showPreviewsInChat") private var showPreviewsInChat = true
  @AppStorage(LiveTypingSetting.storageKey) private var liveTyping = true
  @AppStorage("todayCardPage") private var todayPage = TodayPage.today

  /// The first paired machine that is live sends the test notification (the demo sends none).
  private var testHost: HostLink? {
    model.isDemo ? nil : model.hosts.first { $0.store.connection.isLive }
  }

  var body: some View {
    NavigationStack {
      Form {
        MachinesSection()

        Section("Integrations") {
          NavigationLink("Njunis") {
            Form {
              Section {
                Text("Njunis tracks billable work on your Mac. Enable earnings in the machine’s tool settings.")
                ForEach(model.hosts) { host in
                  NavigationLink(host.name) { HostSettingsScreen(host: host) }
                }
              }
              .listRowBackground(Palette.card)
            }
            .settingsStyle()
            .navigationTitle("Njunis")
          }
        }
        .listRowBackground(Palette.card)

        Section {
          Toggle("Demo mode", isOn: Binding(
            get: { model.isDemo },
            set: { on in
              if on {
                model.startDemo()
              } else {
                model.stopDemo()
              }
            }
          ))
          .accessibilityIdentifier("settings-demo-toggle")
        } footer: {
          Text("Shows sample sessions from two simulated machines on this phone instead of your own.")
        }
        .listRowBackground(Palette.card)

        Section {
          Toggle("Show previews in chat", isOn: $showPreviewsInChat)
            .accessibilityIdentifier("settings-chat-previews")
        } footer: {
          Text("When off, files appear by name and size. Tap one to load it.")
        }
        .listRowBackground(Palette.card)

        Section {
          Toggle("Live typing", isOn: $liveTyping)
            .accessibilityIdentifier("settings-live-typing")
            .accessibilityHint("Shows your draft in the Mac terminal while you type. Only Send submits it.")
        } footer: {
          Text(
            "While you write a reply, it also appears in the session's terminal on the Mac, after any text already "
              + "there. Only Send submits it. Line breaks and emoji appear when you send."
          )
        }
        .listRowBackground(Palette.card)

        VoiceSettingsSection()

        NotificationSettingsSection(push: push, canTest: testHost != nil, testHostId: testHost?.id)

        Section {
          Picker("Today card", selection: $todayPage) {
            ForEach(TodayPage.allCases) { page in
              Text(page.title).tag(page)
            }
          }
          .pickerStyle(.segmented)
          .accessibilityIdentifier("settings-today-page")
        } header: {
          Text("Today card")
        } footer: {
          Text("The page shown when you expand Today. Earnings is available when a machine reports it.")
        }
        .listRowBackground(Palette.card)

        Section {
          Picker("Appearance", selection: $appearance) {
            ForEach(AppAppearance.allCases) { option in
              Text(option.title).tag(option.rawValue)
            }
          }
          .pickerStyle(.segmented)
          .accessibilityIdentifier("settings-appearance")
        } header: {
          Text("Appearance")
        } footer: {
          Text("System follows the phone. Light is Daggry, Dark is Polarnatt.")
        }
        .listRowBackground(Palette.card)

        #if DEBUG && canImport(SwiftTerm)
          TerminalExperimentSettings()
        #endif

        Section("About") {
          Button {
            showsFeedback = true
          } label: {
            Label("Send Feedback", systemImage: "bubble.left.and.exclamationmark.bubble.right")
          }
          .accessibilityIdentifier("settings-feedback")
          FeatureAnnouncementSettings(history: model.announcements)
          Button("Show onboarding") { showsOnboarding = true }
            .accessibilityIdentifier("settings-show-onboarding")
          LabeledContent("Version", value: Self.version)
          LabeledContent("Protocol", value: "v\(ProtocolVersion.current)")
          AppUpdateSettingsRow(updates: model.updates)
          CrashReportingSettingsRow()
          NavigationLink("Open-Source Licenses") { OpenSourceLicensesView() }
            .accessibilityIdentifier("settings-open-source-licenses")
        }
        .listRowBackground(Palette.card)
      }
      .settingsStyle()
      .navigationTitle("Settings")
      .navigationBarTitleDisplayMode(.inline)
      .navigationDestination(for: String.self) { hostId in
        if let host = model.host(id: hostId) {
          HostSettingsScreen(host: host)
        }
      }
      .toolbar {
        ToolbarItem(placement: .confirmationAction) {
          Button("Done") { dismiss() }
            .fontWeight(.semibold)
            .accessibilityIdentifier("settings-done")
        }
      }
      .fullScreenCover(isPresented: $showsOnboarding) {
        DemoOnboarding()
      }
      .sheet(isPresented: $showsFeedback) {
        FeedbackSheet(diagnostics: FeedbackDiagnostics.collect(hosts: model.hosts, isDemo: model.isDemo))
      }
    }
  }

  static var version: String {
    let info = Bundle.main.infoDictionary
    let short = info?["CFBundleShortVersionString"] as? String ?? "?"
    let build = info?["CFBundleVersion"] as? String ?? "?"
    return "\(short) (\(build))"
  }
}

/// Every machine with its connection, a screen of its own, Rename and Remove; then "Pair another machine".
private struct MachinesSection: View {
  @Environment(AppModel.self) private var model
  @Environment(\.dismiss) private var dismiss
  @State private var renaming: HostLink?
  @State private var newName = ""
  @State private var removing: HostLink?

  var body: some View {
    Section {
      if model.hosts.isEmpty {
        Text("No machine paired.")
          .foregroundStyle(Palette.inkSecondary)
          .accessibilityIdentifier("settings-no-host")
      }
      ForEach(model.hosts) { host in
        NavigationLink(value: host.id) {
          HostRow(host: host, isDemo: model.isDemo)
        }
        .accessibilityIdentifier("settings-host-\(host.id)")
        .swipeActions(edge: .trailing) {
          if !host.isDemo {
            Button("Remove", role: .destructive) { removing = host }
              .accessibilityIdentifier("settings-host-remove-\(host.id)")
            Button("Rename") { startRename(host) }
              .tint(Palette.inkSecondary)
          }
        }
        .contextMenu {
          if !host.isDemo {
            Button("Rename", systemImage: "pencil") { startRename(host) }
            Button("Remove", systemImage: "trash", role: .destructive) { removing = host }
          }
        }
      }
      Button("Pair another machine") {
        dismiss()
        model.pairAnotherMachine()
      }
      .accessibilityIdentifier("settings-pair-another")
    } header: {
      Text(model.hosts.count == 1 ? "Machine" : "Machines")
    } footer: {
      Text("Each machine runs its own tamok-host. Pairing another adds it to the same inbox.")
    }
    .listRowBackground(Palette.card)
    .alert("Rename \(renaming?.record?.hostName ?? "machine")", isPresented: Binding(
      get: { renaming != nil }, set: {
        if !$0 {
          renaming = nil
        }
      }
    )) {
      TextField("Name on this phone", text: $newName)
        .accessibilityIdentifier("settings-rename-field")
      Button("Save") {
        if let host = renaming {
          model.rename(hostId: host.id, to: newName)
        }
        renaming = nil
      }
      .accessibilityIdentifier("settings-rename-save")
      Button("Cancel", role: .cancel) { renaming = nil }
    } message: {
      Text("Only this phone uses the name. Leave it empty for the machine's own name.")
    }
    .removeMachineDialog(removing: $removing)
  }

  private func startRename(_ host: HostLink) {
    newName = host.record?.displayName ?? host.name
    renaming = host
  }
}

/// A machine in the list: its name, address and whether it is live.
private struct HostRow: View {
  let host: HostLink
  let isDemo: Bool

  var body: some View {
    VStack(alignment: .leading, spacing: 2) {
      Text(verbatim: host.name)
        .foregroundStyle(Palette.ink)
      Text(verbatim: [host.record?.endpoint.displayName, ConnectionBanner.title(
        for: host.store.connection,
        isDemo: isDemo
      )]
      .compactMap(\.self).joined(separator: " · "))
        .font(.hanken(.footnote))
        .foregroundStyle(Palette.inkSecondary)
        .lineLimit(1)
        .truncationMode(.middle)
    }
    .accessibilityElement(children: .combine)
  }
}

extension View {
  /// A settings form on the page in Hanken Grotesk (ink controls via the app tint). Each `Section` sets
  /// `.listRowBackground(Palette.card)` itself: on the `Form` it does not reach the rows.
  func settingsStyle() -> some View {
    scrollContentBackground(.hidden)
      .font(.hanken(.body))
      .pageBackground()
  }

  /// "Remove <machine>?": revokes this phone on the machine when it answers, then forgets it here (TAM-55).
  func removeMachineDialog(removing: Binding<HostLink?>, onRemoved: @escaping () -> Void = {}) -> some View {
    modifier(RemoveMachineDialog(removing: removing, onRemoved: onRemoved))
  }
}

private struct RemoveMachineDialog: ViewModifier {
  @Binding var removing: HostLink?
  let onRemoved: () -> Void
  @Environment(AppModel.self) private var model

  func body(content: Content) -> some View {
    content.confirmationDialog(
      "Remove \(removing?.name ?? "this machine")?",
      isPresented: Binding(get: { removing != nil }, set: {
        if !$0 {
          removing = nil
        }
      }),
      titleVisibility: .visible
    ) {
      Button("Remove", role: .destructive) {
        if let host = removing {
          let model = model
          Task { await model.remove(hostId: host.id) }
          onRemoved()
        }
        removing = nil
      }
      .accessibilityIdentifier("settings-remove-confirm")
    } message: {
      Text("""
      Its sessions leave the inbox and the device token is removed from this phone. If the machine can be reached, \
      it stops accepting this phone too. Pair again with a new code from `tamok-host pair`.
      """)
    }
  }
}
