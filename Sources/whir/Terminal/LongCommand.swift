import Foundation

/// A command that ran long enough for you to have gone elsewhere.
struct LongCommand {
    /// In seconds. Less than this and you are probably still watching.
    static let least = 30.0

    /// The last program it ran, if it was seen.
    var program: String?
    var seconds: Double
    var exitCode: Int32?

    /// Such as "45 sec" or "1 hr, 5 min".
    var length: String {
        let format = DateComponentsFormatter()
        format.unitsStyle = .short
        format.allowedUnits = [.hour, .minute, .second]
        format.maximumUnitCount = 2
        return format.string(from: seconds.rounded()) ?? "\(Int(seconds)) sec"
    }
}
