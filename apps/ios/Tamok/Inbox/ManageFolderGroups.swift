import SwiftUI
import TamokClient
import TamokProtocol

extension HostLink {
  func changeGroups(_ change: HostGroupEdit, onError: @escaping (String) -> Void) {
    Task {
      do throws(ConnectionError) {
        try await store.inboxGroups.edit(change, send: connection.editGroups)
      } catch {
        onError(error.message)
      }
    }
  }
}

extension View {
  func folderGroupSheets(
    hosts: [HostLink],
    mode: Binding<InboxMode>,
    managesGroups: Binding<Bool>,
    groupEditor: Binding<UUID?>,
    groupError: Binding<String?>
  ) -> some View {
    sheet(isPresented: managesGroups) {
      ManageFolderGroups(hosts: hosts.filter { $0.store.inboxGroups.liveID != nil }) {
        mode.wrappedValue = .folder
        groupEditor.wrappedValue = UUID()
      }
    }
    .alert("Couldn’t move item", isPresented: Binding(
      get: { groupError.wrappedValue != nil },
      set: {
        if !$0 {
          groupError.wrappedValue = nil
        }
      }
    )) { Button("OK") {} } message: { Text(groupError.wrappedValue ?? "") }
    .onChange(of: mode.wrappedValue) { _, newMode in
      if newMode != .folder {
        groupEditor.wrappedValue = nil
      }
    }
  }
}

struct ManageFolderGroups: View {
  let hosts: [HostLink]
  let beginMoving: () -> Void
  @Environment(\.dismiss) private var dismiss
  @State private var nameForm: NameForm?
  @State private var deletion: NameForm?
  @State private var problem: String?

  struct NameForm: Identifiable {
    let id = UUID()
    let host: HostLink
    var group: InboxGroupDefinition?
  }

  var body: some View {
    NavigationStack {
      List {
        ForEach(hosts) { host in
          Section {
            let groups = host.store.inboxGroups.layout.groups
            ForEach(groups) { group in
              HStack {
                if let tint = group.tint {
                  Circle().fill(tint.mark).frame(width: 7, height: 7)
                }
                Text(verbatim: group.name)
                Spacer()
                Menu {
                  Button("Rename") { nameForm = NameForm(host: host, group: group) }
                  Picker("Tint", selection: Binding(get: { group.tint }, set: { change(.tint(group.id, $0), host) })) {
                    Text("No tint").tag(InboxGroupTint?.none)
                    ForEach([InboxGroupTint.slate, .stone, .sand], id: \.self) { tint in
                      Text(tint.rawValue.capitalized).tag(Optional(tint))
                    }
                  }
                  Button("Delete", role: .destructive) { deletion = NameForm(host: host, group: group) }
                } label: {
                  Image(systemName: "ellipsis.circle").frame(minWidth: 44, minHeight: 44)
                }
                .accessibilityLabel("Edit \(group.name)")
              }
            }
            .onMove { source, destination in
              let previous = groups.map(\.id)
              var order = previous
              order.move(fromOffsets: source, toOffset: destination)
              change(.reorder(order, previous: previous), host)
            }
            Button("New group", systemImage: "folder.badge.plus") { nameForm = NameForm(host: host) }
              .accessibilityIdentifier("folder-group-new")
          } header: {
            if hosts.count > 1 {
              Text(verbatim: host.name)
            }
          }
          .disabled(!host.store.inboxGroups.canEdit)
        }
        if hosts.contains(where: { !$0.store.inboxGroups.layout.groups.isEmpty }) {
          Button("Move folders and groups", systemImage: "arrow.up.and.down.and.arrow.left.and.right") {
            beginMoving()
            dismiss()
          }
        }
      }
      .navigationTitle("Folder groups")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
        ToolbarItem(placement: .cancellationAction) { EditButton() }
      }
      .sheet(item: $nameForm) { form in
        GroupNameForm(form: form) { name in
          if let group = form.group {
            change(.rename(group.id, name), form.host)
          } else {
            change(.create(InboxGroupDefinition(id: UUID(), name: name)), form.host)
          }
        }
      }
      .confirmationDialog("Delete this group?", isPresented: Binding(
        get: { deletion != nil }, set: {
          if !$0 {
            deletion = nil
          }
        }
      ), presenting: deletion) { form in
        if let group = form.group {
          Button("Delete \(group.name)", role: .destructive) { change(
            .delete(group.id),
            form.host
          ) }
        }
      } message: { _ in Text("Its folders return to Ungrouped. Pins follow their folder.") }
      .alert("Couldn’t update groups", isPresented: Binding(
        get: { problem != nil }, set: {
          if !$0 {
            problem = nil
          }
        }
      )) { Button("OK") {} } message: { Text(problem ?? "") }
    }
    .tint(Palette.ink)
  }

  private func change(_ edit: HostGroupEdit, _ host: HostLink) {
    host.changeGroups(edit) { problem = $0 }
  }
}

private struct GroupNameForm: View {
  let form: ManageFolderGroups.NameForm
  let save: (String) -> Void
  @Environment(\.dismiss) private var dismiss
  @State private var name: String

  init(form: ManageFolderGroups.NameForm, save: @escaping (String) -> Void) {
    self.form = form
    self.save = save
    _name = State(initialValue: form.group?.name ?? "")
  }

  var body: some View {
    let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
    NavigationStack {
      Form { TextField("Group name", text: $name).accessibilityIdentifier("folder-group-name") }
        .navigationTitle(form.group == nil ? "New group" : "Rename group")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
          ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
          ToolbarItem(placement: .confirmationAction) {
            Button("Save") { save(trimmed); dismiss() }
              .disabled(trimmed.isEmpty || trimmed.count > InboxGroups.maxNameCharacters)
          }
        }
    }
    .presentationDetents([.medium])
  }
}
