import Foundation

/// An error whose message is meant to be shown as is.
public struct AppError: LocalizedError, Equatable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}
