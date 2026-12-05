import Foundation
import os

/// Debug-only logging.
///
/// `NSLog` writes to the unified log unconditionally, which means a release
/// build kept printing document paths, file names and clipboard events. Going
/// through one helper makes that switchable: Debug builds log at `debug` level
/// (visible in Console.app when enabled), Release builds stay silent.
func dlog(_ format: String, _ args: CVarArg...) {
    #if DEBUG
    let message = args.isEmpty ? format : String(format: format, arguments: args)
    os_log("%{public}@", log: .default, type: .debug, message)
    #endif
}
