import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Whether Apple's on-device model can run here, with an English reason when it cannot.
public enum FoundationModelsAvailability {
    /// UI tests simulate a Mac without Apple Intelligence on any host.
    public static let simulatedUnavailabilityArgument = "-simulate-no-apple-intelligence"
    /// UI tests simulate `.modelNotReady` on any host.
    public static let simulatedModelNotReadyArgument = "-simulate-apple-intelligence-not-ready"
    public static let macOSVersionRequiredReason = "macOS 26 or later is required"
    public static let deviceNotEligibleReason = "this device does not support Apple Intelligence"
    public static let appleIntelligenceDisabledReason =
        "Apple Intelligence is turned off (System Settings → Apple Intelligence & Siri)"
    public static let modelNotReadyReason =
        "the on-device model is not ready yet (check System Settings → Apple Intelligence & Siri)"

    /// Whether opening System Settings → Apple Intelligence & Siri can resolve this unavailability reason.
    public static func canOpenSystemSettings(for reason: String) -> Bool {
        reason == appleIntelligenceDisabledReason || reason == modelNotReadyReason
    }

    /// nil when ready; otherwise a human-readable reason (macOS version,
    /// Apple Intelligence off, model not ready, unsupported device).
    public static func unavailabilityReason(
        arguments: [String] = ProcessInfo.processInfo.arguments
    ) -> String? {
        if arguments.contains(simulatedModelNotReadyArgument) {
            return modelNotReadyReason
        }
        if arguments.contains(simulatedUnavailabilityArgument) {
            return appleIntelligenceDisabledReason
        }
        guard #available(macOS 26, *) else {
            return macOSVersionRequiredReason
        }
        #if canImport(FoundationModels)
        switch SystemLanguageModel.default.availability {
        case .available:
            return nil
        case .unavailable(let reason):
            switch reason {
            case .deviceNotEligible:
                return deviceNotEligibleReason
            case .appleIntelligenceNotEnabled:
                return appleIntelligenceDisabledReason
            case .modelNotReady:
                return modelNotReadyReason
            @unknown default:
                return "unknown reason"
            }
        }
        #else
        return macOSVersionRequiredReason
        #endif
    }
}
