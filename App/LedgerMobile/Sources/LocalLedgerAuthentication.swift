import Foundation
import LocalAuthentication

@MainActor
protocol LocalLedgerAuthenticating {
    var isAvailable: Bool { get }
    func authenticate() async throws
}

/// Local ledgers open with biometrics alone: the device passcode is never
/// offered, however often recognition fails. Only a device without biometric
/// hardware (some Macs) has nothing else to ask for and uses its password.
@MainActor
final class SystemLocalLedgerAuthenticator: LocalLedgerAuthenticating {
    /// Stays true while biometrics are locked out or switched off, so the
    /// unlock button is there and trying explains how to get them back.
    var isAvailable: Bool {
        SystemBiometricCredentialStore.hardwareKind != .unavailable
            || LAContext().canEvaluatePolicy(.deviceOwnerAuthentication, error: nil)
    }

    static func policy(for hardware: LedgerBiometricKind) -> LAPolicy {
        hardware == .unavailable ? .deviceOwnerAuthentication : .deviceOwnerAuthenticationWithBiometrics
    }

    func authenticate() async throws {
        let policy = Self.policy(for: SystemBiometricCredentialStore.hardwareKind)
        let context = LAContext()
        context.localizedCancelTitle = String(localized: "取消")
        // An empty title removes the "enter password" button.
        if policy == .deviceOwnerAuthenticationWithBiometrics { context.localizedFallbackTitle = "" }
        do {
            guard try await context.evaluatePolicy(policy, localizedReason: String(localized: "解锁这台设备上的本地账本")) else {
                throw LocalLedgerAuthenticationError.cancelled
            }
        } catch {
            throw LocalLedgerAuthenticationError.from(error, policy: policy)
        }
    }
}

enum LocalLedgerAuthenticationError: LocalizedError, Equatable {
    case devicePasscodeRequired
    case cancelled
    case notRecognized
    case biometricsLockedOut
    case biometricsUnavailable

    /// The system's own messages don't say what to do when the passcode is
    /// not a way in.
    static func from(_ error: any Error, policy: LAPolicy) -> any Error {
        switch (error as? LAError)?.code {
        case .userCancel, .systemCancel, .appCancel: Self.cancelled
        case .authenticationFailed: Self.notRecognized
        case .biometryLockout: Self.biometricsLockedOut
        case .passcodeNotSet where policy == .deviceOwnerAuthentication: Self.devicePasscodeRequired
        case .biometryNotAvailable, .biometryNotEnrolled, .passcodeNotSet: Self.biometricsUnavailable
        default: error
        }
    }

    var errorDescription: String? {
        switch self {
        case .devicePasscodeRequired: String(localized: "请先在系统设置中启用设备密码，再打开本地账本。")
        case .cancelled: String(localized: "已取消解锁，本地账本保持锁定。")
        case .notRecognized: String(localized: "没有识别成功，请重试。")
        case .biometricsLockedOut: String(localized: "连续识别失败，系统已暂停生物识别。请锁定设备，解锁后再回来重试。")
        case .biometricsUnavailable: String(localized: "本地账本只能用生物识别解锁。请在系统设置中启用生物识别，并允许本 App 使用。")
        }
    }
}
