import Foundation

struct AppAlert: Identifiable {
    struct ButtonAction {
        let title: String
        let policy: DuplicatePolicy
    }

    let id = UUID()
    let title: String
    let message: String
    var buttons: [ButtonAction] = []
    var onSelect: ((DuplicatePolicy) -> Void)? = nil
}
