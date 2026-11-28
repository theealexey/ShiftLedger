import UIKit

enum JobArchiveStrings {
    static var title: String { String(localized: "jobArchive.title") }
    static var compactTitle: String { String(localized: "jobArchive.compactTitle") }
    static var confirmationTitle: String { String(localized: "jobArchive.confirmationTitle") }
    static var confirmationAction: String { String(localized: "jobArchive.confirmationAction") }
    static var swipeTitle: String { String(localized: "jobArchive.swipe") }
    static var currentJob: String { String(localized: "jobArchive.currentJob") }
    static var lastActive: String { String(localized: "jobArchive.lastActive") }
    static var failed: String { String(localized: "jobArchive.failed") }
    static var catalogFailed: String { String(localized: "jobArchive.catalogFailed") }
    static var ok: String { String(localized: "appLock.ok") }

    static func confirmation(name: String) -> String {
        String(format: String(localized: "jobArchive.confirmation"), name)
    }
}

extension UIViewController {
    @discardableResult
    func presentJobArchivePrompt(name: String, canArchive: Bool, onConfirm: @escaping () -> Void) -> Bool {
        guard presentedViewController == nil, viewIfLoaded?.window != nil else { return false }
        guard canArchive else {
            presentJobArchiveMessage(JobArchiveStrings.lastActive)
            return true
        }

        let alert = UIAlertController(title: JobArchiveStrings.confirmationTitle,
                                      message: JobArchiveStrings.confirmation(name: name), preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: JobSelectionStrings.cancel, style: .cancel))
        alert.addAction(UIAlertAction(title: JobArchiveStrings.confirmationAction, style: .default) { [weak alert] _ in
            guard let alert else { return }
            alert.dismiss(animated: true, completion: onConfirm)
        })
        present(alert, animated: true)
        return true
    }

    func presentJobArchiveMessage(_ message: String) {
        guard presentedViewController == nil, viewIfLoaded?.window != nil else { return }
        let alert = UIAlertController(title: JobArchiveStrings.title, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: JobArchiveStrings.ok, style: .default))
        present(alert, animated: true)
    }
}
