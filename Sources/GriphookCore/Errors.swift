import Foundation

/// Exit codes from the agent contract.
public enum ExitCode: Int32, Sendable {
    case delivered = 0
    case failure = 1
    case usageOrCancelled = 2
}

public enum GriphookError: Error, Equatable, CustomStringConvertible, Sendable {
    case usage(String)
    case notSetUp(String)
    case io(String)
    case bitwarden(String)
    case touchIDCancelled
    /// The Secure Enclave key or sealed password no longer works; setup must run again.
    case setupInvalid(String)
    case itemMissing(String)
    case cancelled

    public var description: String {
        switch self {
        case .usage(let text): return text
        case .notSetUp(let text): return text
        case .io(let text): return text
        case .bitwarden(let text): return "Bitwarden CLI: \(text)"
        case .touchIDCancelled: return "Touch ID was cancelled. Nothing was fetched."
        case .setupInvalid(let text): return text
        case .itemMissing(let text): return text
        case .cancelled: return "Cancelled. No credentials were released."
        }
    }

    public var exitCode: ExitCode {
        switch self {
        case .usage, .cancelled, .touchIDCancelled: return .usageOrCancelled
        default: return .failure
        }
    }
}
