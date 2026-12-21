import Foundation

package enum SharingConnectionText {
    package static func status(_ count: Int) -> String {
        count == 0 ? String(localized: "Waiting for connections") : String(localized: "\(count) active connections")
    }
}
