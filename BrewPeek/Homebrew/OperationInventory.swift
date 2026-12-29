import Foundation
import MenuBarKit

/// A completed operation keeps its results even when refreshing the inventory fails.
enum OperationInventory {
  static func append(
    to result: inout Record, inventory: Inventory, destination: URL,
    invalidatingSizes: Set<String>, installedInfo: Record? = nil
  ) {
    do {
      let snapshot = try inventory.collect(
        refreshMetadata: false, previous: try? InventoryStore.load(destination),
        invalidatingSizes: invalidatingSizes,
        installedInfo: result["verified"] as? Bool == true ? installedInfo : nil,
        notesFile: destination.deletingLastPathComponent().appendingPathComponent("notes.json"))
      try InventoryStore.save(snapshot, to: destination)
      let menu = MenuBar(directory: destination.deletingLastPathComponent())
      let check = menu.publish(snapshot, keepingScheduleOf: menu.read())
      result["snapshot"] = InventorySnapshot.display(snapshot, checkTime: check?.displayTime)
    } catch {
      MenuBar(directory: destination.deletingLastPathComponent()).markFailed()
      result["refreshError"] = error.localizedDescription
    }
  }
}
