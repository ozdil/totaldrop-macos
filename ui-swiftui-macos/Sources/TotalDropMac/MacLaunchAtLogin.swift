// SPDX-FileCopyrightText: 2026 The TotalDrop Contributors
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import ServiceManagement

/// Login-item registration state mapped from macOS `SMAppService.Status`.
public enum MacLaunchAtLoginStatus: Equatable, Sendable {
    case enabled
    case requiresApproval
    case disabled
    case notFound

    /// Whether the app is currently registered (or waiting for Login Items approval).
    public var isRegistered: Bool {
        self == .enabled || self == .requiresApproval
    }
}

/// Abstracted login-item controller so `MacAppModel` and unit tests can verify
/// Launch at Login transitions without mutating system Login Items in CI.
public protocol MacLaunchAtLoginControlling: Sendable {
    func status() -> MacLaunchAtLoginStatus
    func setEnabled(_ enabled: Bool) throws
    func openSystemSettingsLoginItems()
}

/// Production login-item controller backed by `SMAppService.mainApp`.
public struct LiveMacLaunchAtLoginController: MacLaunchAtLoginControlling, Sendable {
    public init() {}

    public func status() -> MacLaunchAtLoginStatus {
        switch SMAppService.mainApp.status {
        case .enabled:
            return .enabled
        case .requiresApproval:
            return .requiresApproval
        case .notFound:
            return .notFound
        case .notRegistered:
            return .disabled
        @unknown default:
            return .disabled
        }
    }

    public func setEnabled(_ enabled: Bool) throws {
        if enabled {
            try SMAppService.mainApp.register()
        } else {
            try SMAppService.mainApp.unregister()
        }
    }

    public func openSystemSettingsLoginItems() {
        SMAppService.openSystemSettingsLoginItems()
    }
}
