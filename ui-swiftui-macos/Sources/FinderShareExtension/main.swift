// SPDX-FileCopyrightText: 2026 The TotalDrop Contributors
// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import Darwin
import Foundation

@_silgen_name("NSExtensionMain")
private func totaldrop_NSExtensionMain(
    _ argc: Int32,
    _ argv: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>
) -> Int32

// Prevent the linker from dead-stripping `@objc(TotalDropShareViewController)`
// before `NSExtensionMain` loads `NSExtensionPrincipalClass` from Info.plist.
_ = NSStringFromClass(ShareViewController.self)

exit(totaldrop_NSExtensionMain(CommandLine.argc, CommandLine.unsafeArgv))
