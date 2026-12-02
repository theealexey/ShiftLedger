import Foundation
import UIKit

@MainActor
final class AppCoordinator {
    private enum ActiveFlow {
        case onboarding(OnboardingCoordinator)
        case main(MainCoordinator)
        case jobSelection(UINavigationController)
    }

    private let appLock: AppLockController?
    private let window: UIWindow
    private let resolveLaunch: @MainActor () async throws -> AppLaunchResolution
    private let makeNavigationController: @MainActor () -> UINavigationController
    private var initialFlowResolutionTask: Task<Void, Never>?
    private var activeFlow: ActiveFlow?

    init(window: UIWindow, appLock: AppLockController? = nil) {
        self.appLock = appLock
        self.window = window
        resolveLaunch = {
            try await AppLaunchResolver().resolve()
        }
        makeNavigationController = {
            UINavigationController()
        }
    }

    init(
        window: UIWindow,
        resolveLaunch: @escaping @MainActor () async throws -> AppLaunchResolution,
        appLock: AppLockController? = nil,
        makeNavigationController: @escaping @MainActor () -> UINavigationController = {
            UINavigationController()
        }
    ) {
        self.window = window
        self.appLock = appLock
        self.resolveLaunch = resolveLaunch
        self.makeNavigationController = makeNavigationController
    }

    func sceneDidBecomeActive() {
        switch activeFlow {
        case let .main(coordinator):
            coordinator.sceneDidBecomeActive()
        case let .jobSelection(navigation):
            (navigation.topViewController as? ArchivedJobHistoryViewController)?.refreshRelativeDates()
        case .onboarding, nil:
            break
        }
    }

    func start() {
        guard activeFlow == nil else {
            return
        }

        startInitialFlowResolution()
    }

    func stop() {
        cancelInitialFlowResolution()
    }

    @discardableResult
    private func startInitialFlowResolution() -> Task<Void, Never> {
        cancelInitialFlowResolution()

        let task = Task { @MainActor [weak self] in
            guard let self else {
                return
            }

            do {
                let resolution = try await resolveLaunch()

                try Task.checkCancellation()

                switch resolution.destination {
                case let .main(job):
                    installMainFlow(
                        job: job,
                        composition: resolution.composition
                    )
                case .onboarding:
                    installOnboardingFlow(
                        composition: resolution.composition
                    )
                case let .jobSelection(catalog):
                    installJobSelection(catalog: catalog, composition: resolution.composition)
                }

            } catch is CancellationError {
                return
            } catch {
                guard Task.isCancelled == false else {
                    return
                }

                installStartupFailureState()
            }
        }

        initialFlowResolutionTask = task
        return task
    }

    private func cancelInitialFlowResolution() {
        initialFlowResolutionTask?.cancel()
        initialFlowResolutionTask = nil
    }

    private func installOnboardingFlow(composition: AppFlowComposition) {
        let navigationController = makeNavigationController()
        let coordinator = OnboardingCoordinator(
            navigationController: navigationController,
            dependencies: composition.makeOnboardingDependencies(),
            onFinished: { [weak self] job in
                self?.installMainFlow(job: job, composition: composition)
            }
        )

        coordinator.start()
        activeFlow = .onboarding(coordinator)
        installRoot(navigationController)
    }

    private func installJobSelection(
        catalog: [JobCatalogEntry], composition: AppFlowComposition, archiveCatalogFailed: Bool = false
    ) {
        let navigationController = makeNavigationController()
        let controller = JobSelectionAssembly.make(catalog: catalog)
        controller.onSelectJob = { [weak self, weak controller, weak navigationController] id in
            guard let self, let controller, let navigationController,
                  self.isCurrentSelection(controller, in: navigationController) else { return }
            do {
                let job = try composition.resolveSelectedJob(id: id)
                self.installMainFlow(job: job, composition: composition)
            } catch {
                controller.presentSelectionError()
            }
        }
        controller.onReload = { [weak self, weak controller, weak navigationController] in
            guard let self, let controller, let navigationController,
                  self.isCurrentSelection(controller, in: navigationController) else { return }
            do {
                controller.reload(items: try composition.loadJobSelectionItems())
            } catch {
                controller.presentSelectionError()
            }
        }
        controller.onArchive = { [weak self, weak controller, weak navigationController] id in
            guard let self, let controller, let navigationController,
                  self.isCurrentSelection(controller, in: navigationController),
                  self.archive(id, composition: composition, presentingErrorsIn: controller) else { return }
            do {
                controller.reload(items: try composition.loadJobSelectionItems())
                UIAccessibility.post(notification: .layoutChanged, argument: nil)
            } catch {
                controller.showArchiveCatalogFailure()
            }
        }
        controller.onSelectArchivedJob = { [weak self, weak controller, weak navigationController] id in
            guard let self, let controller, let navigationController,
                  self.isCurrentSelection(controller, in: navigationController) else { return }
            do {
                let history = try composition.makeArchivedJobHistory(id: id)
                history.onRestore = { [weak self, weak controller, weak navigationController, weak history] in
                    guard let self, let controller, let navigationController, let history,
                          case let .jobSelection(current) = self.activeFlow, current === navigationController,
                          navigationController.topViewController === history,
                          history.viewIfLoaded?.window != nil,
                          self.restore(id, composition: composition, from: history) else { return }
                    _ = navigationController.popViewController(animated: true)
                    do {
                        controller.reload(items: try composition.loadJobSelectionItems())
                        if let transition = navigationController.transitionCoordinator {
                            transition.animate(alongsideTransition: nil) { [weak controller, weak navigationController] context in
                                guard !context.isCancelled, let controller,
                                      navigationController?.topViewController === controller else { return }
                                controller.view.layoutIfNeeded()
                                controller.focusJob(id)
                            }
                        } else {
                            controller.view.layoutIfNeeded()
                            controller.focusJob(id)
                        }
                    } catch {
                        controller.showArchiveCatalogFailure(message: ArchivedJobHistoryStrings.catalogFailed)
                    }
                }
                navigationController.pushViewController(history, animated: true)
            } catch {
                controller.presentSelectionError()
            }
        }
        navigationController.setViewControllers([controller], animated: false)
        if archiveCatalogFailed { controller.showArchiveCatalogFailure() }
        activeFlow = .jobSelection(navigationController)
        installRoot(navigationController)
    }

    private func isCurrentSelection(_ controller: JobSelectionViewController, in navigation: UINavigationController) -> Bool {
        guard case let .jobSelection(current) = activeFlow else { return false }
        return current === navigation && navigation.topViewController === controller
    }

    private func archive(_ id: UUID, composition: AppFlowComposition, presentingErrorsIn controller: UIViewController) -> Bool {
        do {
            try composition.archiveJob(id: id)
            return true
        } catch {
            controller.presentJobArchiveMessage(JobArchiveStrings.failed)
        }
        return false
    }

    private func restore(_ id: UUID, composition: AppFlowComposition, from history: ArchivedJobHistoryViewController) -> Bool {
        do {
            try composition.restoreJob(id: id)
        } catch JobStorageError.jobAlreadyActive {
            // A stale history can be closed and the current catalog loaded.
        } catch {
            history.showRestoreFailure()
            return false
        }
        return true
    }

    private func installMainFlow(
        job: Job,
        composition: AppFlowComposition
    ) {
        let navigationController = makeNavigationController()
        let coordinator = MainCoordinator(
            navigationController: navigationController,
            job: job,
            dependencies: composition.makeMainDependencies(),
            appLock: appLock,
            makeNavigationController: makeNavigationController
        )

        coordinator.loadArchiveDetails = { id in
            let items = try composition.loadJobSelectionItems()
            let active = items.filter { !$0.isArchived }
            let name = items.first(where: { $0.id == id })?.displayName ?? JobArchiveStrings.currentJob
            return (name, active.count == 1 && active.first?.id == id)
        }
        coordinator.onArchiveJob = { [weak self, weak coordinator] id, controller in
            guard let self, let coordinator,
                  case let .main(current) = self.activeFlow, current === coordinator,
                  controller.viewIfLoaded?.window != nil,
                  self.archive(id, composition: composition, presentingErrorsIn: controller) else { return }
            do {
                let catalog = try composition.loadJobSelectionCatalog()
                self.installJobSelection(catalog: catalog, composition: composition)
            } catch {
                self.installJobSelection(catalog: [], composition: composition, archiveCatalogFailed: true)
            }
        }
        coordinator.onRestoreJob = { [weak self, weak coordinator] id, history in
            guard let self, let coordinator,
                  case let .main(current) = self.activeFlow, current === coordinator else { return false }
            return self.restore(id, composition: composition, from: history)
        }
        coordinator.start()
        activeFlow = .main(coordinator)
        installRoot(coordinator.tabBarController)
    }

    private func installStartupFailureState() {
        let failureViewController = StartupFailureViewController { [weak self] in
            self?.start()
        }

        installRoot(failureViewController)
        failureViewController.presentRetryAlert()
    }

    private func installRoot(_ rootViewController: UIViewController) {
        if window.rootViewController !== rootViewController {
            window.rootViewController = rootViewController
        }

        appLock?.rootDidChange()
        if window.isHidden {
            window.makeKeyAndVisible()
        }
    }
}

@MainActor
private final class StartupFailureViewController: UIViewController {
    private let onRetry: () -> Void

    init(onRetry: @escaping () -> Void) {
        self.onRetry = onRetry
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    func presentRetryAlert() {
        let alert = UIAlertController(
            title: String(localized: "application.startupError.title", table: "Localizable"),
            message: String(localized: "application.startupError.message", table: "Localizable"),
            preferredStyle: .alert
        )
        alert.addAction(
            UIAlertAction(
                title: String(localized: "application.startupError.retry", table: "Localizable"),
                style: .default
            ) { [weak self] _ in
                self?.onRetry()
            }
        )
        present(alert, animated: true)
    }
}
