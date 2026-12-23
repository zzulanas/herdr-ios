import Foundation

/// The Key ID field in the notification setup, filled from the key file's name.
public struct APNsKeyID: Equatable, Sendable {
    public var text = ""
    /// What we filled in; anything else was typed by hand and is kept.
    private var filled = ""
    public init() {}

    /// AuthKey_ABCDE12345.p8 names its key id. A name without one clears the last file's.
    public mutating func choseFile(named name: String) {
        guard text.isEmpty || text == filled else { return }
        filled = name.firstMatch(of: #/AuthKey_([A-Z0-9]{10})(?![A-Z0-9])/#).map { String($0.1) } ?? ""
        text = filled
    }
}
