import Foundation

/// Why a job could not be done. The app turns the code into a sentence.
public struct Failure: Error, Codable, Equatable, Sendable {
    public enum Code: String, Codable, CaseIterable, Sendable {
        case notAPDF, unsupported, damaged, needsPassword, wrongPassword, unreadable, notAnImage
        case nothingSelected, badRange, passwordCharacters
        case cannotWrite, recogniserFailed, toolFailed
        case cannotSign, notACertificate, keyRefused, needsNewerSystem
    }

    public var code: Code
    /// For the log: never a file name, a password or text from a document.
    public var detail: String

    public init(_ code: Code, _ detail: String = "") {
        self.code = code
        self.detail = detail
    }
}
