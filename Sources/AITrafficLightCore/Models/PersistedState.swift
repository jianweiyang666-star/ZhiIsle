import Foundation

public struct PersistedState: Codable, Equatable, Sendable {
    public var baselineTimestamp: TimeInterval
    public var acknowledgedCompletedStamps: [String: TimeInterval]
    public var dismissedRedStamps: [String: TimeInterval]

    public init(
        baselineTimestamp: TimeInterval = Date().timeIntervalSince1970,
        acknowledgedCompletedStamps: [String: TimeInterval] = [:],
        dismissedRedStamps: [String: TimeInterval] = [:]
    ) {
        self.baselineTimestamp = baselineTimestamp
        self.acknowledgedCompletedStamps = acknowledgedCompletedStamps
        self.dismissedRedStamps = dismissedRedStamps
    }
}
