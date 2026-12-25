import CoreGraphics
import Foundation
// Prints the id of the biggest window owned by a process id.
let pid = Int(CommandLine.arguments[1])!
let list = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as! [[String: Any]]
var best = (0, 0.0)
for w in list where (w[kCGWindowOwnerPID as String] as? Int) == pid {
    let b = w[kCGWindowBounds as String] as! [String: Any]
    let area = (b["Height"] as! Double) * (b["Width"] as! Double)
    if area > best.1 { best = (w[kCGWindowNumber as String] as! Int, area) }
}
if best.0 != 0 { print(best.0) }
