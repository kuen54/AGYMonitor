import AppKit
import Foundation
import UserNotifications

/// GitHub Releases update checker shell backed by `UpdateCheckerMachine`.
final class UpdateService: NSObject, ObservableObject, UNUserNotificationCenterDelegate {
    @Published private(set) var state: UpdateCheckerState
    var languageProvider: () -> AppLanguage = { .en }

    private let defaults: UserDefaults
    private var autoCheckTimer: Timer?
    private var transientClearWork: DispatchWorkItem?
    private var activeTask, activeFallbackTask: URLSessionDataTask?
    private var notificationDelegateInstalled = false
    private var canUseNotifications: Bool { Bundle.main.bundleURL.pathExtension == "app" && Bundle.main.bundleIdentifier != nil }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let verStr = (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String).flatMap {
            $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0
        } ?? appVersion
        self.state = UpdateCheckerState(
            currentVersion: SemanticVersion.parse(verStr) ?? SemanticVersion(major: 1, minor: 0, patch: 0),
            autoCheckEnabled: defaults.object(forKey: "updateAutoCheckEnabled") == nil ? true : defaults.bool(forKey: "updateAutoCheckEnabled"),
            lastCheckAt: defaults.object(forKey: "updateLastCheckAt") as? Date,
            skippedVersion: defaults.string(forKey: "updateSkippedVersion"),
            notifiedVersion: defaults.string(forKey: "updateNotifiedVersion"),
            cachedLatestTag: defaults.string(forKey: "updateLatestReleaseTag")
        )
        super.init()
    }

    deinit {
        autoCheckTimer?.invalidate()
        transientClearWork.cancelAndClear()
        cancelTasks()
    }

    func start() {
        installNotificationDelegateIfPossible()
        dispatch(.start(now: Date()))
    }

    func stop() {
        dispatch(.stop)
        cancelTasks()
    }

    func handleWake() { dispatch(.wake(now: Date())) }
    func dismissAvailableUpdate() { dispatch(.dismissAvailableUpdate) }
    func setAutoCheckEnabled(_ enabled: Bool) { dispatch(.setAutoCheckEnabled(enabled, now: Date())) }
    func setPreviewState(_ preview: UpdateCheckerState) { state = preview }

    func checkForUpdatesManually() {
        installNotificationDelegateIfPossible()
        dispatch(.manualCheckRequested(now: Date()))
    }

    func openReleasePage() {
        guard let info = state.availableUpdate,
              UpdateReleaseParser.isAllowedReleaseURL(info.releasePageURLString),
              let url = URL(string: info.releasePageURLString) else { return }
        NSWorkspace.shared.open(url)
    }

    private func cancelTasks() {
        activeTask?.cancel()
        activeTask = nil
        activeFallbackTask?.cancel()
        activeFallbackTask = nil
    }

    private func dispatch(_ event: UpdateCheckerEvent) {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in self?.dispatch(event) }
            return
        }
        var next = state
        let effects = UpdateCheckerMachine.reduce(&next, event: event)
        if next != state { state = next }
        effects.forEach(execute)
    }

    private func persist(_ value: Any?, forKey key: String) {
        if let value = value { defaults.set(value, forKey: key) } else { defaults.removeObject(forKey: key) }
    }

    private func execute(_ effect: UpdateCheckerEffect) {
        switch effect {
        case .scheduleAutoCheck(let delay):
            autoCheckTimer?.invalidate()
            let clamped = max(1.0, delay)
            let timer = Timer(timeInterval: clamped, repeats: false) { [weak self] _ in self?.dispatch(.periodicTick(now: Date())) }
            timer.tolerance = min(60.0, clamped * 0.1)
            RunLoop.main.add(timer, forMode: .common)
            autoCheckTimer = timer
        case .cancelAutoCheck:
            autoCheckTimer?.invalidate()
            autoCheckTimer = nil
        case .performFetch(let gen, _):       performReleaseFetch(generation: gen)
        case .persistLastCheckAt(let d):      persist(d, forKey: "updateLastCheckAt")
        case .persistLatestReleaseTag(let t): persist(t, forKey: "updateLatestReleaseTag")
        case .persistSkippedVersion(let v):   persist(v, forKey: "updateSkippedVersion")
        case .persistNotifiedVersion(let v):  persist(v, forKey: "updateNotifiedVersion")
        case .persistAutoCheckEnabled(let b): persist(b, forKey: "updateAutoCheckEnabled")
        case .postSystemNotification(let r):  postSystemNotification(for: r)
        case .scheduleTransientFeedbackClear(let d):
            transientClearWork.schedule(after: max(0.5, d)) { [weak self] in self?.dispatch(.clearTransientFeedback) }
        case .cancelTransientFeedbackClear:   transientClearWork.cancelAndClear()
        }
    }

    // MARK: - Network Fetch (HEAD Redirect + API Fallback)

    private func startRequest(
        url: URL, method: String, accept: String? = nil, delegate: URLSessionDelegate? = nil,
        handler: @escaping (Data?, HTTPURLResponse?, Error?) -> Void
    ) -> URLSessionDataTask {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 12
        cfg.timeoutIntervalForResource = 15
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        let session = URLSession(configuration: cfg, delegate: delegate, delegateQueue: nil)
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.setValue("AGYMonitor/\(state.currentVersion.canonical)", forHTTPHeaderField: "User-Agent")
        if let accept = accept { req.setValue(accept, forHTTPHeaderField: "Accept") }
        let task = session.dataTask(with: req) { data, response, error in
            defer { session.finishTasksAndInvalidate() }
            guard (error as NSError?)?.code != NSURLErrorCancelled else { return }
            handler(data, response as? HTTPURLResponse, error)
        }
        task.resume()
        return task
    }

    private func performReleaseFetch(generation: UInt64) {
        cancelTasks()
        guard let url = URL(string: UpdateReleaseParser.latestReleaseRedirectURLString()) else {
            dispatch(.checkCompleted(generation: generation, result: .failure("Invalid release URL"), now: Date()))
            return
        }
        activeTask = startRequest(url: url, method: "HEAD", delegate: RedirectStoppingSessionDelegate()) { [weak self] _, http, error in
            guard let self = self else { return }
            if let http = http {
                let loc = http.value(forHTTPHeaderField: "Location")
                let info = loc.flatMap { UpdateReleaseParser.parseRedirectURL($0) }
                    ?? http.url.flatMap { UpdateReleaseParser.parseRedirectURL($0.absoluteString) }
                if let info = info {
                    self.dispatch(.checkCompleted(generation: generation, result: .release(info), now: Date()))
                    return
                }
                if loc?.lowercased().hasSuffix("/releases") == true {
                    self.dispatch(.checkCompleted(generation: generation, result: .noReleaseFound, now: Date()))
                    return
                }
            }
            DispatchQueue.main.async { [weak self] in self?.performAPIFallbackFetch(generation: generation, primaryError: error?.localizedDescription) }
        }
    }

    private func performAPIFallbackFetch(generation: UInt64, primaryError: String?) {
        guard generation == state.checkGeneration else { return }
        guard let url = URL(string: UpdateReleaseParser.latestReleaseAPIURLString()) else {
            dispatch(.checkCompleted(generation: generation, result: .failure(primaryError ?? "Invalid API URL"), now: Date()))
            return
        }
        activeFallbackTask = startRequest(url: url, method: "GET", accept: "application/vnd.github+json") { [weak self] data, http, error in
            guard let self = self else { return }
            let result: UpdateFetchResult
            if let http = http {
                if http.statusCode == 404 { result = .noReleaseFound }
                else if (200...299).contains(http.statusCode), let data = data {
                    result = UpdateReleaseParser.parseGitHubReleaseJSON(data).map { .release($0) } ?? .noReleaseFound
                } else { result = .failure("HTTP \(http.statusCode)") }
            } else {
                result = .failure(error?.localizedDescription ?? primaryError ?? "Network error")
            }
            self.dispatch(.checkCompleted(generation: generation, result: result, now: Date()))
        }
    }

    // MARK: - macOS System Notification

    private func installNotificationDelegateIfPossible() {
        guard canUseNotifications, !notificationDelegateInstalled else { return }
        UNUserNotificationCenter.current().delegate = self
        notificationDelegateInstalled = true
    }

    private func postSystemNotification(for release: ReleaseInfo) {
        guard canUseNotifications else { return }
        installNotificationDelegateIfPossible()
        let center = UNUserNotificationCenter.current(), loc = Localizer(language: languageProvider())
        let content = UNMutableNotificationContent()
        content.title = String(format: loc("updateNotifTitleFmt"), release.version.displayTag)
        content.body = release.summary ?? loc("updateNotifBody")
        content.sound = .default
        content.userInfo = ["releaseURL": release.releasePageURLString]
        let req = UNNotificationRequest(identifier: "com.kuen54.AGYMonitor.update.\(release.version.canonical)", content: content, trigger: nil)
        let enqueue = { center.add(req) { if let e = $0 { NSLog("AGYMonitor: update notification failed: %@", e.localizedDescription) } } }
        center.getNotificationSettings { s in
            if s.authorizationStatus == .authorized || s.authorizationStatus == .provisional { enqueue() }
            else if s.authorizationStatus == .notDetermined { center.requestAuthorization(options: [.alert, .sound]) { granted, _ in if granted { enqueue() } } }
        }
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification, withCompletionHandler handler: @escaping (UNNotificationPresentationOptions) -> Void) {
        handler([.banner, .sound])
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse, withCompletionHandler handler: @escaping () -> Void) {
        defer { handler() }
        guard response.actionIdentifier == UNNotificationDefaultActionIdentifier,
              let s = response.notification.request.content.userInfo["releaseURL"] as? String,
              UpdateReleaseParser.isAllowedReleaseURL(s), let url = URL(string: s) else { return }
        DispatchQueue.main.async { NSWorkspace.shared.open(url) }
    }
}

private final class RedirectStoppingSessionDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
