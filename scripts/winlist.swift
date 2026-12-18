// Prints the on-screen windows of one process (by PID), largest first: "<window id> <width> <height>".
// Used by take-screenshots.sh so captures only ever include AppScope's own windows.
import CoreGraphics
import Foundation
let owner = Int(CommandLine.arguments.dropFirst().first ?? "") ?? -1
let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
let mine = list.compactMap { w -> (Int, Int, Int)? in
    guard (w[kCGWindowOwnerPID as String] as? Int) == owner, (w[kCGWindowLayer as String] as? Int) == 0,
          let n = w[kCGWindowNumber as String] as? Int, let b = w[kCGWindowBounds as String] as? [String: CGFloat],
          let width = b["Width"], let height = b["Height"], width > 200, height > 150 else { return nil }
    return (n, Int(width), Int(height))
}.sorted { $0.1 * $0.2 > $1.1 * $1.2 }
for (n, w, h) in mine { print(n, w, h) }
exit(mine.isEmpty ? 1 : 0)
