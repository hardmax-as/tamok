import SwiftUI
import TamokClient

struct StartPlacePicker: View {
  let model: StartSessionModel
  @Environment(\.dismiss) private var dismiss
  @AppStorage(InboxStorageKey.favourites) private var favourites = ""
  @State private var search = ""

  var body: some View {
    let rows = model.locations.filter { $0.matches(search) }
    let favouriteIDs = StoredSet.decode(favourites)
    let pinned = rows
      .filter { model.pins.contains($0.id) || ($0.id.path == $0.id.repo && favouriteIDs.contains($0.catalogId)) }
    let recent = model.recent.compactMap { id in rows.first { $0.id == id } }
    List {
      places("Pinned", pinned)
      places("Recent", recent)
      places("All places", rows)
    }
    .searchable(text: $search, prompt: "Folder, branch or machine")
    .navigationTitle("Choose a place")
  }

  @ViewBuilder private func places(_ title: String, _ places: [StartLocation]) -> some View {
    if !places.isEmpty {
      Section(title) {
        ForEach(places) { place in
          HStack {
            Button {
              model.select(place)
              dismiss()
            } label: {
              VStack(alignment: .leading) {
                Text(verbatim: place.name)
                Text(verbatim: place.hostName + " · " + place.id.path).font(.caption).foregroundStyle(.secondary)
              }
              .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.borderless)
            .accessibilityIdentifier("start-location-" + place.id.path)
            let isFavourite = place.id.path == place.id.repo && StoredSet.decode(favourites).contains(place.catalogId)
            let pinned = model.pins.contains(place.id) || isFavourite
            Button {
              if place.id.path == place.id.repo {
                favourites = StoredSet.toggled(place.catalogId, in: favourites)
              } else {
                model.togglePin(place)
              }
            } label: {
              Image(systemName: pinned ? "pin.fill" : "pin")
            }
            .buttonStyle(.borderless)
            .accessibilityLabel((pinned ? "Unpin " : "Pin ") + place.name)
          }
        }
      }
    }
  }
}
