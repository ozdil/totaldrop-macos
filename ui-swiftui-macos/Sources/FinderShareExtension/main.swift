// SPDX-FileCopyrightText: 2026 The TotalDrop Contributors
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

@_silgen_name("NSExtensionMain")
private func totaldropNSExtensionMain(
    _ argc: Int32,
    _ argv: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>
) -> Int32

// Keep the ObjC/Swift principal class referenced in release builds so PlugInKit
// can always instantiate `FinderShareExtension.ShareViewController`.
_ = ShareViewController.self
exit(totaldropNSExtensionMain(CommandLine.argc, CommandLine.unsafeArgv))
