import Foundation
@testable import TamokWorkspace
import Testing

@MainActor
@Suite(.timeLimit(.minutes(5)))
struct SidebarOrderTests {
  private let places = ["/dev/alpha", "/dev/bravo", "/dev/charlie", "/dev/delta"]

  @Test func untouchedOrderKeepsTheCatalogOrder() {
    let order = SidebarOrder()
    #expect(order.arrange(places).pinned.isEmpty)
    #expect(order.arrange(places).others == places)
  }

  @Test func pinnedPlacesStayOnTopInPinOrderAndReturnWhenUnpinned() {
    var order = SidebarOrder()
    order.togglePin("/dev/delta")
    order.togglePin("/dev/bravo")
    #expect(order.arrange(places).pinned == ["/dev/delta", "/dev/bravo"])
    #expect(order.arrange(places).others == ["/dev/alpha", "/dev/charlie"])
    order.togglePin("/dev/delta")
    #expect(order.arrange(places).pinned == ["/dev/bravo"])
    #expect(order.arrange(places).others == ["/dev/alpha", "/dev/charlie", "/dev/delta"])
    // A pinned place that disappears from the catalog keeps its pin for when it returns.
    #expect(order.arrange(["/dev/alpha"]).pinned.isEmpty)
    #expect(order.isPinned("/dev/bravo"))
  }

  @Test func draggingReordersAndNewPlacesFollowTheMovedOnes() {
    var order = SidebarOrder()
    order.move(IndexSet(integer: 2), to: 0, in: places, pinnedSection: false)
    #expect(order.arrange(places).others == ["/dev/charlie", "/dev/alpha", "/dev/bravo", "/dev/delta"])
    let grown = places + ["/dev/echo"]
    #expect(order.arrange(grown).others.last == "/dev/echo")
  }

  @Test func aTemporarilyMissingPlaceKeepsItsRank() {
    var order = SidebarOrder()
    order.move(IndexSet(integer: 2), to: 0, in: places, pinnedSection: false)
    let visible = order.arrange(places.filter { $0 != "/dev/bravo" }).others
    #expect(visible == ["/dev/charlie", "/dev/alpha", "/dev/delta"])
    order.move(IndexSet(integer: 2), to: 0, in: visible, pinnedSection: false)
    #expect(order.arrange(places).others == ["/dev/delta", "/dev/charlie", "/dev/bravo", "/dev/alpha"])
  }

  @Test func keyboardStepsMoveOneSlotAndStopAtTheEnds() {
    var order = SidebarOrder()
    order.step("/dev/alpha", by: -1, in: places, pinnedSection: false)
    #expect(order == SidebarOrder())
    order.step("/dev/alpha", by: 1, in: places, pinnedSection: false)
    #expect(order.arrange(places).others == ["/dev/bravo", "/dev/alpha", "/dev/charlie", "/dev/delta"])
    let shown = order.arrange(places).others
    order.step("/dev/delta", by: -1, in: shown, pinnedSection: false)
    #expect(order.arrange(places).others == ["/dev/bravo", "/dev/alpha", "/dev/delta", "/dev/charlie"])

    order.togglePin("/dev/alpha")
    order.togglePin("/dev/bravo")
    order.step("/dev/bravo", by: -1, in: order.arrange(places).pinned, pinnedSection: true)
    #expect(order.arrange(places).pinned == ["/dev/bravo", "/dev/alpha"])
  }

  @Test func ordersPersistAcrossLaunchesAndIgnoreInvalidEntries() throws {
    let domain = "local.tamok.test." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: domain))
    defer { defaults.removePersistentDomain(forName: domain) }
    let places = SidebarPlaces(defaults: defaults)
    places.update { $0.togglePin("/dev/charlie") }
    places.update { $0.move(
      IndexSet(integer: 2),
      to: 0,
      in: ["/dev/alpha", "/dev/bravo", "/dev/delta"],
      pinnedSection: false
    ) }
    let reopened = SidebarPlaces(defaults: defaults)
    #expect(reopened.order == places.order)
    #expect(reopened.order.arrange(self.places).pinned == ["/dev/charlie"])
    #expect(reopened.order.arrange(self.places).others == ["/dev/delta", "/dev/alpha", "/dev/bravo"])

    let tampered = #"{"pinned":["relative","/dev/a","/dev/a"],"order":["/dev/b","",42]}"#
    defaults.set(Data(tampered.utf8), forKey: SidebarOrder.key)
    #expect(SidebarOrder(defaults: defaults) == SidebarOrder())
    defaults.set(
      Data(#"{"pinned":["relative","/dev/a","/dev/a"],"order":["/dev/b",""]}"#.utf8),
      forKey: SidebarOrder.key
    )
    let cleaned = SidebarOrder(defaults: defaults)
    #expect(cleaned.pinned == ["/dev/a"] && cleaned.order == ["/dev/b"])
  }

  @Test func pinnedDragDropReordersUpDownEndsAndRefusesSameItemOrCrossSection() throws {
    let domain = "local.tamok.test.drag." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: domain))
    defer { defaults.removePersistentDomain(forName: domain) }
    let store = SidebarPlaces(defaults: defaults)
    for path in ["/dev/alpha", "/dev/bravo", "/dev/charlie", "/dev/delta"] {
      store.update { $0.togglePin(path) }
    }
    let catalog = places + ["/dev/echo", "/dev/foxtrot"]

    // Move down: alpha after charlie.
    let initial = store.order.arrange(catalog).pinned
    #expect(initial == ["/dev/alpha", "/dev/bravo", "/dev/charlie", "/dev/delta"])
    #expect(store.reorder("/dev/alpha", to: "/dev/charlie", in: initial, pinnedSection: true))
    #expect(store.order.arrange(catalog).pinned == ["/dev/bravo", "/dev/charlie", "/dev/alpha", "/dev/delta"])

    // Move up: delta before charlie.
    let afterDown = store.order.arrange(catalog).pinned
    #expect(store.reorder("/dev/delta", to: "/dev/charlie", in: afterDown, pinnedSection: true))
    #expect(store.order.arrange(catalog).pinned == ["/dev/bravo", "/dev/delta", "/dev/charlie", "/dev/alpha"])

    // First-to-last: bravo after alpha.
    let beforeEnds = store.order.arrange(catalog).pinned
    #expect(store.reorder("/dev/bravo", to: "/dev/alpha", in: beforeEnds, pinnedSection: true))
    #expect(store.order.arrange(catalog).pinned == ["/dev/delta", "/dev/charlie", "/dev/alpha", "/dev/bravo"])

    // Last-to-first: bravo before delta.
    let afterFirstToLast = store.order.arrange(catalog).pinned
    #expect(store.reorder("/dev/bravo", to: "/dev/delta", in: afterFirstToLast, pinnedSection: true))
    #expect(store.order.arrange(catalog).pinned == ["/dev/bravo", "/dev/delta", "/dev/charlie", "/dev/alpha"])

    // Same-item drop is a no-op returning false.
    let stable = store.order
    let currentPinned = store.order.arrange(catalog).pinned
    #expect(!store.reorder("/dev/bravo", to: "/dev/bravo", in: currentPinned, pinnedSection: true))
    #expect(store.order == stable)

    // Cross-section drops (unpinned onto pinned, or pinned onto unpinned) are refused without mutating state.
    let currentOthers = store.order.arrange(catalog).others
    #expect(currentOthers == ["/dev/echo", "/dev/foxtrot"])
    #expect(!store.reorder("/dev/echo", to: "/dev/bravo", in: currentPinned, pinnedSection: true))
    #expect(!store.reorder("/dev/bravo", to: "/dev/echo", in: currentOthers, pinnedSection: false))
    #expect(!store.reorder("/dev/echo", to: "/dev/bravo", in: ["/dev/echo", "/dev/bravo"], pinnedSection: true))
    #expect(!store.reorder("/dev/unknown", to: "/dev/bravo", in: currentPinned, pinnedSection: true))
    #expect(store.order == stable)

    // Unpinned drag-and-drop within its own section also reorders and persists.
    #expect(store.reorder("/dev/foxtrot", to: "/dev/echo", in: currentOthers, pinnedSection: false))
    #expect(store.order.arrange(catalog).others == ["/dev/foxtrot", "/dev/echo"])
    let reopened = SidebarPlaces(defaults: defaults)
    #expect(reopened.order == store.order)
  }
}
