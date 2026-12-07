import UIKit
import WebKit

private enum StashScreen {
    case web
    case scenes
    case performers
}

final class StashWebViewController: UIViewController, WKNavigationDelegate, SettingsDelegate, WKScriptMessageHandler, StashBrowsing {
    private var webView: WKWebView!
    private let settingsButton = UIButton(type: .system)
    private let refreshBanner = UILabel()
    private var currentServerURL: String?
    private var currentAPIKey: String?
    private var isRefreshing = false
    private var isDraggingGear = false
    private var lastRecover = Date.distantPast
    private var libraryController: StashLibraryViewController?
    private var screen: StashScreen = .web
    private var gearCenterX: NSLayoutConstraint?
    private var gearCenterY: NSLayoutConstraint?
    private let loadErrorPanel = UIView()
    private let loadErrorLabel = UILabel()
    private var loadErrorMessage: String?
    private var loadGeneration = 0
    private var loadTimeoutItem: DispatchWorkItem?
    private var navigationGenerations: [ObjectIdentifier: Int] = [:]
    private var pageProblems: [String] = []
    private var lastDecideURL = ""
    private var apiKeyLookupInFlight = false
    private var declinedAPIKeyCreate = false
    private var didAttemptAPIKeyLookup = false
    private let apiKeyToast = ToastLabel()
    private var mainFrameHTTPStatus: Int?
    private static let loadTimeout: TimeInterval = 30
    private static let settingsHandlerName = "settings"
    private static let pullHandlerName = "pullRefresh"
    private static let consoleHandlerName = "consoleLog"
    private static let netHandlerName = "netLog"
    private static let gearHiddenKey = "settingsButtonHidden"
    private static let gearAnchorXKey = "settingsButtonAnchorX"
    private static let gearAnchorYKey = "settingsButtonAnchorY"
    private static let gearHideExplainedKey = "settingsButtonHideExplained"

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        setupWebView()
        setupSettingsButton()
        setupLoadErrorPanel()
        loadContent()
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
        let controller = webView?.configuration.userContentController
        controller?.removeScriptMessageHandler(forName: Self.settingsHandlerName)
        controller?.removeScriptMessageHandler(forName: Self.pullHandlerName)
        controller?.removeScriptMessageHandler(forName: Self.consoleHandlerName)
        controller?.removeScriptMessageHandler(forName: Self.netHandlerName)
    }

    private func setupWebView() {
        let config = WKWebViewConfiguration()
        // Persistent store so the login cookie survives leaving the page and relaunching.
        config.websiteDataStore = .default()
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        let controller = config.userContentController
        controller.addUserScript(WKUserScript(source: Self.pullScript, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        controller.addUserScript(WKUserScript(source: Self.debugScript, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        let bridge = WeakScriptMessageHandler(target: self)
        controller.add(bridge, name: Self.settingsHandlerName)
        controller.add(bridge, name: Self.pullHandlerName)
        controller.add(bridge, name: Self.consoleHandlerName)
        controller.add(bridge, name: Self.netHandlerName)

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = self
        webView.allowsBackForwardNavigationGestures = true
        webView.translatesAutoresizingMaskIntoConstraints = false
        webView.backgroundColor = .systemBackground
        webView.underPageBackgroundColor = .systemBackground
        webView.scrollView.backgroundColor = .systemBackground
        // Keep the page under the Dynamic Island instead of inset by a white bar.
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        view.addSubview(webView)

        NSLayoutConstraint.activate([
            webView.topAnchor.constraint(equalTo: view.topAnchor),
            webView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            webView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: view.trailingAnchor)
        ])

        let refreshControl = UIRefreshControl()
        refreshControl.addTarget(self, action: #selector(refreshWebView), for: .valueChanged)
        webView.scrollView.refreshControl = refreshControl
        self.webView = webView
        setupRefreshBanner()
        setupAPIKeyToast()
    }

    private func setupLoadErrorPanel() {
        loadErrorPanel.backgroundColor = .systemBackground
        loadErrorPanel.isHidden = true
        loadErrorPanel.translatesAutoresizingMaskIntoConstraints = false

        loadErrorLabel.font = .preferredFont(forTextStyle: .body)
        loadErrorLabel.textColor = .label
        loadErrorLabel.textAlignment = .center
        loadErrorLabel.numberOfLines = 0
        loadErrorLabel.adjustsFontForContentSizeCategory = true

        var retryConfig = UIButton.Configuration.filled()
        retryConfig.title = "Retry"
        retryConfig.cornerStyle = .medium
        let retryButton = UIButton(configuration: retryConfig)
        retryButton.addTarget(self, action: #selector(retryLoad), for: .touchUpInside)
        retryButton.accessibilityLabel = "Retry"

        var debugConfig = UIButton.Configuration.tinted()
        debugConfig.title = "Debug"
        debugConfig.cornerStyle = .medium
        let debugButton = UIButton(configuration: debugConfig)
        debugButton.addTarget(self, action: #selector(openDebug), for: .touchUpInside)
        debugButton.accessibilityLabel = "Debug"

        var sendConfig = UIButton.Configuration.gray()
        sendConfig.title = "Send to Developer"
        sendConfig.cornerStyle = .medium
        let sendButton = UIButton(configuration: sendConfig)
        sendButton.addTarget(self, action: #selector(sendDebugLog), for: .touchUpInside)
        sendButton.accessibilityLabel = "Send to Developer"

        let stack = UIStackView(arrangedSubviews: [loadErrorLabel, retryButton, debugButton, sendButton])
        stack.axis = .vertical
        stack.spacing = 16
        stack.translatesAutoresizingMaskIntoConstraints = false

        let scroll = UIScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(stack)
        loadErrorPanel.addSubview(scroll)
        view.addSubview(loadErrorPanel)

        NSLayoutConstraint.activate([
            loadErrorPanel.topAnchor.constraint(equalTo: view.topAnchor),
            loadErrorPanel.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            loadErrorPanel.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            loadErrorPanel.trailingAnchor.constraint(equalTo: view.trailingAnchor),

            scroll.topAnchor.constraint(equalTo: loadErrorPanel.safeAreaLayoutGuide.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: loadErrorPanel.safeAreaLayoutGuide.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: loadErrorPanel.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: loadErrorPanel.trailingAnchor),

            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 48),
            stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -24),
            stack.leadingAnchor.constraint(equalTo: scroll.frameLayoutGuide.leadingAnchor, constant: 24),
            stack.trailingAnchor.constraint(equalTo: scroll.frameLayoutGuide.trailingAnchor, constant: -24),
            retryButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
            debugButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
            sendButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44)
        ])
        view.bringSubviewToFront(settingsButton)
    }

    private func setupRefreshBanner() {
        refreshBanner.text = "Refreshing"
        refreshBanner.font = .preferredFont(forTextStyle: .subheadline)
        refreshBanner.textAlignment = .center
        refreshBanner.textColor = .label
        refreshBanner.backgroundColor = UIColor.secondarySystemBackground.withAlphaComponent(0.94)
        refreshBanner.layer.cornerRadius = 14
        refreshBanner.layer.masksToBounds = true
        refreshBanner.isHidden = true
        refreshBanner.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(refreshBanner)
        NSLayoutConstraint.activate([
            refreshBanner.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 8),
            refreshBanner.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            refreshBanner.widthAnchor.constraint(equalToConstant: 120),
            refreshBanner.heightAnchor.constraint(equalToConstant: 28)
        ])
    }

    private func setupAPIKeyToast() {
        apiKeyToast.text = "API key saved from your Stash account"
        apiKeyToast.font = .preferredFont(forTextStyle: .subheadline)
        apiKeyToast.textAlignment = .center
        apiKeyToast.textColor = .label
        apiKeyToast.backgroundColor = UIColor.secondarySystemBackground.withAlphaComponent(0.96)
        apiKeyToast.layer.cornerRadius = 14
        apiKeyToast.layer.masksToBounds = true
        apiKeyToast.numberOfLines = 0
        apiKeyToast.isHidden = true
        apiKeyToast.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(apiKeyToast)
        NSLayoutConstraint.activate([
            apiKeyToast.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 44),
            apiKeyToast.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            apiKeyToast.leadingAnchor.constraint(greaterThanOrEqualTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 24),
            apiKeyToast.trailingAnchor.constraint(lessThanOrEqualTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -24),
            apiKeyToast.widthAnchor.constraint(lessThanOrEqualToConstant: 320),
            apiKeyToast.heightAnchor.constraint(greaterThanOrEqualToConstant: 36)
        ])
    }

    private func showAPIKeyToast() {
        apiKeyToast.alpha = 1
        apiKeyToast.isHidden = false
        view.bringSubviewToFront(apiKeyToast)
        view.bringSubviewToFront(settingsButton)
        UIView.animate(withDuration: 0.25, delay: 2.4, options: [.curveEaseIn]) { [weak self] in
            self?.apiKeyToast.alpha = 0
        } completion: { [weak self] _ in
            self?.apiKeyToast.isHidden = true
        }
    }

    private func setupSettingsButton() {
        var config = UIButton.Configuration.gray()
        config.image = UIImage(
            systemName: "gearshape.fill",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 17, weight: .semibold)
        )
        config.cornerStyle = .capsule
        config.baseForegroundColor = .label
        config.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 8, bottom: 8, trailing: 8)
        settingsButton.configuration = config
        settingsButton.accessibilityLabel = "Settings"
        settingsButton.accessibilityHint = "Opens settings. Drag to move it. Touch and hold for more actions."
        settingsButton.translatesAutoresizingMaskIntoConstraints = false
        settingsButton.addTarget(self, action: #selector(openSettings), for: .touchUpInside)
        settingsButton.menu = gearMenu()
        settingsButton.showsMenuAsPrimaryAction = false
        let drag = UIPanGestureRecognizer(target: self, action: #selector(dragGear(_:)))
        settingsButton.addGestureRecognizer(drag)
        view.addSubview(settingsButton)

        gearCenterX = settingsButton.centerXAnchor.constraint(equalTo: view.leadingAnchor)
        gearCenterY = settingsButton.centerYAnchor.constraint(equalTo: view.topAnchor)
        NSLayoutConstraint.activate([
            gearCenterX!,
            gearCenterY!,
            settingsButton.widthAnchor.constraint(equalToConstant: 44),
            settingsButton.heightAnchor.constraint(equalToConstant: 44)
        ])
        settingsButton.isHidden = UserDefaults.standard.bool(forKey: Self.gearHiddenKey)
        installRecoverGesture(on: view)
        installRecoverGesture(on: webView)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        positionGearIfNeeded()
    }

    private func gearMenu() -> UIMenu {
        UIMenu(title: "", children: [
            UIAction(title: "Web", image: UIImage(systemName: "globe"), state: screen == .web ? .on : .off) { [weak self] _ in
                self?.showWeb()
            },
            UIAction(title: "Scenes", image: UIImage(systemName: "film"), state: screen == .scenes ? .on : .off) { [weak self] _ in
                self?.showScenes()
            },
            UIAction(title: "Performers", image: UIImage(systemName: "person.2"), state: screen == .performers ? .on : .off) { [weak self] _ in
                self?.showPerformers()
            },
            UIAction(title: "Hide button", image: UIImage(systemName: "eye.slash")) { [weak self] _ in
                self?.hideGear()
            }
        ])
    }

    private func installRecoverGesture(on targetView: UIView) {
        let press = UILongPressGestureRecognizer(target: self, action: #selector(recoverGear(_:)))
        press.numberOfTouchesRequired = 2
        press.minimumPressDuration = 0.45
        press.cancelsTouchesInView = false
        targetView.addGestureRecognizer(press)
    }

    private func positionGearIfNeeded() {
        guard !isDraggingGear, view.bounds.width > 1, view.bounds.height > 1 else { return }
        let anchor = savedGearAnchor() ?? defaultGearAnchor()
        let center = clampGear(CGPoint(x: anchor.x * view.bounds.width, y: anchor.y * view.bounds.height))
        guard let gearCenterX, let gearCenterY else { return }
        if abs(gearCenterX.constant - center.x) > 0.5 || abs(gearCenterY.constant - center.y) > 0.5 {
            gearCenterX.constant = center.x
            gearCenterY.constant = center.y
        }
    }

    private func savedGearAnchor() -> CGPoint? {
        let defaults = UserDefaults.standard
        guard defaults.object(forKey: Self.gearAnchorXKey) != nil else { return nil }
        return CGPoint(x: defaults.double(forKey: Self.gearAnchorXKey), y: defaults.double(forKey: Self.gearAnchorYKey))
    }

    private func defaultGearAnchor() -> CGPoint {
        let safe = view.safeAreaInsets
        let x = view.bounds.width - safe.right - 32
        let y = safe.top + 28
        return CGPoint(x: x / view.bounds.width, y: y / view.bounds.height)
    }

    private func clampGear(_ center: CGPoint) -> CGPoint {
        let safe = view.safeAreaInsets
        let half: CGFloat = 22
        let margin: CGFloat = 8
        let minX = safe.left + margin + half
        let maxX = max(minX, view.bounds.width - safe.right - margin - half)
        let minY = safe.top + margin + half
        let maxY = max(minY, view.bounds.height - safe.bottom - margin - half)
        return CGPoint(x: min(max(center.x, minX), maxX), y: min(max(center.y, minY), maxY))
    }

    private func saveGearAnchor() {
        guard view.bounds.width > 1, view.bounds.height > 1, let gearCenterX, let gearCenterY else { return }
        UserDefaults.standard.set(Double(gearCenterX.constant / view.bounds.width), forKey: Self.gearAnchorXKey)
        UserDefaults.standard.set(Double(gearCenterY.constant / view.bounds.height), forKey: Self.gearAnchorYKey)
    }

    @objc private func dragGear(_ pan: UIPanGestureRecognizer) {
        switch pan.state {
        case .began:
            isDraggingGear = true
        case .changed:
            let translation = pan.translation(in: view)
            pan.setTranslation(.zero, in: view)
            let next = clampGear(CGPoint(x: (gearCenterX?.constant ?? 0) + translation.x, y: (gearCenterY?.constant ?? 0) + translation.y))
            gearCenterX?.constant = next.x
            gearCenterY?.constant = next.y
        case .ended, .cancelled, .failed:
            isDraggingGear = false
            saveGearAnchor()
        default:
            break
        }
    }

    private func hideGear() {
        settingsButton.isHidden = true
        UserDefaults.standard.set(true, forKey: Self.gearHiddenKey)
        guard !UserDefaults.standard.bool(forKey: Self.gearHideExplainedKey) else { return }
        UserDefaults.standard.set(true, forKey: Self.gearHideExplainedKey)
        showMessage(
            "Settings button hidden",
            "Touch and hold with two fingers anywhere to open Web, Scenes, Performers, or Settings. With VoiceOver, a two-finger double tap does the same."
        )
    }

    @objc private func recoverGear(_ gesture: UILongPressGestureRecognizer) {
        guard gesture.state == .began else { return }
        guard Date().timeIntervalSince(lastRecover) > 1 else { return }
        lastRecover = Date()
        presentSwitcher()
    }

    private func presentSwitcher() {
        let sheet = UIAlertController(title: "Stash", message: nil, preferredStyle: .actionSheet)
        sheet.addAction(UIAlertAction(title: "Web", style: .default) { [weak self] _ in self?.showWeb() })
        sheet.addAction(UIAlertAction(title: "Scenes", style: .default) { [weak self] _ in self?.showScenes() })
        sheet.addAction(UIAlertAction(title: "Performers", style: .default) { [weak self] _ in self?.showPerformers() })
        sheet.addAction(UIAlertAction(title: "Settings", style: .default) { [weak self] _ in
            self?.revealGear(openSettingsAfter: true)
        })
        let hidden = settingsButton.isHidden
        sheet.addAction(UIAlertAction(title: hidden ? "Show button" : "Hide button", style: .default) { [weak self] _ in
            if hidden { self?.revealGear(openSettingsAfter: false) } else { self?.hideGear() }
        })
        sheet.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        if let popover = sheet.popoverPresentationController {
            popover.sourceView = view
            popover.sourceRect = CGRect(x: view.bounds.midX, y: view.bounds.midY, width: 1, height: 1)
        }
        guard presentedViewController == nil else { return }
        present(sheet, animated: true)
    }

    func showWeb() {
        screen = .web
        libraryController?.view.isHidden = true
        webView.isHidden = false
        loadErrorPanel.isHidden = loadErrorMessage == nil
        settingsButton.menu = gearMenu()
        view.bringSubviewToFront(loadErrorPanel)
        view.bringSubviewToFront(refreshBanner)
        view.bringSubviewToFront(settingsButton)
    }

    func showScenes() {
        showLibrary(.scenes)
    }

    func showPerformers() {
        showLibrary(.performers)
    }

    func openStashPath(_ path: String) {
        showWeb()
        guard let server = StashSettings.validatedServerURL(from: currentServerURL ?? "") else {
            showError("Set a server in Settings first.")
            return
        }
        loadServerPage(server: server, path: path, query: nil)
    }

    private func showLibrary(_ kind: StashLibraryKind) {
        screen = kind == .scenes ? .scenes : .performers
        if libraryController?.kind != kind {
            libraryController?.willMove(toParent: nil)
            libraryController?.view.removeFromSuperview()
            libraryController?.removeFromParent()
            let controller = StashLibraryViewController(kind: kind)
            controller.browsing = self
            addChild(controller)
            controller.view.translatesAutoresizingMaskIntoConstraints = false
            view.insertSubview(controller.view, belowSubview: settingsButton)
            NSLayoutConstraint.activate([
                controller.view.topAnchor.constraint(equalTo: view.topAnchor),
                controller.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
                controller.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                controller.view.trailingAnchor.constraint(equalTo: view.trailingAnchor)
            ])
            controller.didMove(toParent: self)
            installRecoverGesture(on: controller.view)
            libraryController = controller
        }
        libraryController?.view.isHidden = false
        libraryController?.prepareForDisplay()
        webView.isHidden = true
        loadErrorPanel.isHidden = true
        settingsButton.menu = gearMenu()
        view.bringSubviewToFront(settingsButton)
    }

    private func revealGear(openSettingsAfter: Bool) {
        settingsButton.isHidden = false
        UserDefaults.standard.set(false, forKey: Self.gearHiddenKey)
        view.bringSubviewToFront(settingsButton)
        if openSettingsAfter {
            openSettings()
        }
    }

    override func accessibilityPerformMagicTap() -> Bool {
        presentSwitcher()
        return true
    }

    private func showMessage(_ title: String, _ message: String) {
        guard presentedViewController == nil else { return }
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        present(alert, animated: true)
    }

    private func loadContent() {
        currentServerURL = StashSettings.serverURL
        currentAPIKey = StashSettings.apiKey
        if let serverURL = currentServerURL {
            loadStashServer(serverURL)
        } else {
            showWelcomeScreen()
        }
    }

    private func beginPageLoad() {
        loadGeneration += 1
        mainFrameHTTPStatus = nil
        pageProblems.removeAll()
        hideLoadError()
        armLoadTimeout()
    }

    private func loadStashServer(_ urlString: String) {
        guard let serverURL = StashSettings.validatedServerURL(from: urlString) else {
            endRefreshing()
            showWelcomeScreen()
            showError("That server address isn't valid. Use an http or https address.")
            return
        }
        let components = URLComponents(url: serverURL, resolvingAgainstBaseURL: false)
        let path = components?.percentEncodedPath ?? "/"
        loadServerPage(server: serverURL, path: path.isEmpty ? "/" : path, query: components?.percentEncodedQuery)
    }

    private func loadServerPage(server: URL, path: String, query: String?) {
        beginPageLoad()
        guard let url = StashHTTPFraming.directURL(server: server, path: path, query: query) else {
            disarmLoadTimeout()
            endRefreshing()
            showError("That server address isn't valid. Use an http or https address.")
            return
        }
        var request = URLRequest(url: url)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        StashDebugLog.shared.add(.navigation, "load direct \(StashHTTPFraming.sanitizedURLString(url))")
        webView.load(request)
    }

    private func showWelcomeScreen() {
        disarmLoadTimeout()
        mainFrameHTTPStatus = nil
        hideLoadError()
        webView.loadHTMLString(Self.welcomeHTML, baseURL: nil)
    }

    @objc private func openSettings() {
        guard presentedViewController == nil else { return }
        let settingsVC = SettingsViewController()
        settingsVC.delegate = self
        let navController = UINavigationController(rootViewController: settingsVC)
        present(navController, animated: true)
    }

    @objc private func refreshWebView() {
        guard !isRefreshing else { return }
        isRefreshing = true
        refreshBanner.isHidden = false
        view.bringSubviewToFront(refreshBanner)
        view.bringSubviewToFront(settingsButton)
        guard let serverURL = StashSettings.validatedServerURL(from: currentServerURL ?? "") else {
            endRefreshing()
            return
        }
        if let url = webView.url,
           let scheme = url.scheme?.lowercased(),
           scheme == "http" || scheme == "https",
           let components = URLComponents(url: url, resolvingAgainstBaseURL: false) {
            let path = components.percentEncodedPath
            loadServerPage(server: serverURL, path: path.isEmpty ? "/" : path, query: components.percentEncodedQuery)
            return
        }
        loadStashServer(currentServerURL ?? "")
    }

    private func endRefreshing() {
        isRefreshing = false
        refreshBanner.isHidden = true
        webView.scrollView.refreshControl?.endRefreshing()
    }

    private func showError(_ message: String) {
        showLoadError(message)
    }

    private func showLoadError(_ message: String) {
        let clipped = message.count > 800 ? String(message.prefix(800)) : message
        loadErrorMessage = clipped
        loadErrorLabel.text = clipped
        guard screen == .web else { return }
        loadErrorPanel.isHidden = false
        view.bringSubviewToFront(loadErrorPanel)
        view.bringSubviewToFront(refreshBanner)
        view.bringSubviewToFront(settingsButton)
    }

    private func hideLoadError() {
        loadErrorMessage = nil
        loadErrorPanel.isHidden = true
    }

    @objc private func retryLoad() {
        hideLoadError()
        if let serverURL = currentServerURL {
            loadStashServer(serverURL)
        } else {
            showWelcomeScreen()
        }
    }

    @objc private func openDebug() {
        guard presentedViewController == nil else { return }
        let debug = StashDebugViewController()
        let nav = UINavigationController(rootViewController: debug)
        present(nav, animated: true)
    }

    @objc private func sendDebugLog() {
        guard presentedViewController == nil else { return }
        StashDebugMail.shared.present(from: self)
    }

    private func armLoadTimeout() {
        loadTimeoutItem?.cancel()
        let generation = loadGeneration
        let item = DispatchWorkItem { [weak self] in
            self?.loadTimedOut(generation: generation)
        }
        loadTimeoutItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.loadTimeout, execute: item)
    }

    private func disarmLoadTimeout() {
        loadTimeoutItem?.cancel()
        loadTimeoutItem = nil
    }

    private func loadTimedOut(generation: Int) {
        guard generation == loadGeneration else { return }
        var lines = ["The page didn't finish loading."]
        lines.append(contentsOf: pageProblems.suffix(4))
        let message = lines.joined(separator: "\n")
        StashDebugLog.shared.add(.error, message, isError: true)
        endRefreshing()
        showLoadError(message)
        webView?.stopLoading()
    }

    private func notePageProblem(_ text: String) {
        let line = text.count > 180 ? String(text.prefix(180)) : text
        pageProblems.append(line)
        if pageProblems.count > 8 {
            pageProblems.removeFirst(pageProblems.count - 8)
        }
    }

    private func navigationGeneration(_ navigation: WKNavigation?) -> Int? {
        guard let navigation else { return nil }
        return navigationGenerations[ObjectIdentifier(navigation)]
    }

    private func rememberNavigation(_ navigation: WKNavigation?) {
        guard let navigation else { return }
        navigationGenerations[ObjectIdentifier(navigation)] = loadGeneration
        if navigationGenerations.count > 30 {
            navigationGenerations.removeAll()
            navigationGenerations[ObjectIdentifier(navigation)] = loadGeneration
        }
    }

    private static func isBenignNavigationError(_ error: Error) -> Bool {
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled {
            return true
        }
        // Frame load interrupted, usually because a newer navigation replaced this one.
        if nsError.domain == "WebKitErrorDomain" && nsError.code == 102 {
            return true
        }
        return false
    }

    func settingsDidSave(serverURL: String, apiKey: String) {
        if serverURL != currentServerURL {
            declinedAPIKeyCreate = false
            didAttemptAPIKeyLookup = false
        }
        StashSettings.serverURL = serverURL
        StashSettings.apiKey = apiKey
        currentServerURL = StashSettings.serverURL
        currentAPIKey = StashSettings.apiKey
        if let currentServerURL {
            loadStashServer(currentServerURL)
        } else {
            showWelcomeScreen()
        }
    }

    func settingsDidRequestAPIKey() {
        declinedAPIKeyCreate = false
        didAttemptAPIKeyLookup = false
        fetchAPIKey(interactive: true)
    }

    private func refreshSessionCookie(server explicit: URL?, completion: ((Bool) -> Void)? = nil) {
        let server = explicit ?? StashSettings.validatedServerURL(from: currentServerURL ?? "")
        guard let server else {
            StashSettings.hasSessionCookie = false
            completion?(false)
            return
        }
        WKWebsiteDataStore.default().httpCookieStore.getAllCookies { cookies in
            let hasCookie = cookies.contains {
                StashHTTPFraming.isSessionCookie(name: $0.name, domain: $0.domain, server: server)
            }
            DispatchQueue.main.async {
                StashSettings.hasSessionCookie = hasCookie
                completion?(hasCookie)
            }
        }
    }

    private func isLoginPage(_ url: URL) -> Bool {
        let path = url.path.lowercased()
        return path == "/login" || path.hasSuffix("/login")
    }

    private func maybeFetchAPIKey(from url: URL) {
        guard !didAttemptAPIKeyLookup else { return }
        guard (currentAPIKey ?? "").isEmpty, StashSettings.apiKey == nil else { return }
        guard !isLoginPage(url) else { return }
        fetchAPIKey(interactive: false)
    }

    private func fetchAPIKey(interactive: Bool) {
        guard !apiKeyLookupInFlight else { return }
        if !interactive { didAttemptAPIKeyLookup = true }
        guard let url = webView.url,
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              !isLoginPage(url) else {
            fetchAPIKeyOverNetwork(interactive: interactive, note: nil)
            return
        }
        apiKeyLookupInFlight = true
        runPageGraphQL(StashHTTPFraming.readAPIKeyQuery) { [weak self] result in
            guard let self else { return }
            self.apiKeyLookupInFlight = false
            switch result {
            case .failure(let error):
                self.fetchAPIKeyOverNetwork(interactive: interactive, note: error.message)
            case .success(let response):
                self.handleAPIKeyRead(status: response.status, body: response.body, interactive: interactive)
            }
        }
    }

    private func handleAPIKeyRead(status: Int, body: Data, interactive: Bool) {
        if status == 401 || status == 403 {
            StashDebugLog.shared.add(.request, "API key lookup needs a sign-in (HTTP \(status))")
            if interactive {
                showMessage("Sign in first", "Stash asked for a sign-in before it would share the API key.")
            }
            return
        }
        switch StashHTTPFraming.configurationAPIKey(from: body) {
        case .success(let key):
            let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                storeAccountAPIKey(trimmed)
                return
            }
            if StashSettings.apiKey != nil {
                StashDebugLog.shared.add(.request, "Stash has no API key. Left the saved key unchanged.")
                if interactive {
                    showMessage("No API key on Stash", "This server has no API key. The key saved on this iPhone was left as it is.")
                }
                return
            }
            if !interactive && declinedAPIKeyCreate { return }
            offerToCreateAPIKey()
        case .failure(let error):
            StashDebugLog.shared.add(.error, "API key lookup failed: \(error.message)", isError: true)
            if interactive {
                showMessage("Couldn't read the API key", error.message)
            }
        }
    }

    private func offerToCreateAPIKey() {
        declinedAPIKeyCreate = true
        guard presentedViewController == nil else { return }
        let alert = UIAlertController(
            title: "Your Stash server has no API key. Create one now?",
            message: nil,
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: "Create", style: .default) { [weak self] _ in
            self?.createAPIKey()
        })
        alert.addAction(UIAlertAction(title: "Not now", style: .cancel))
        present(alert, animated: true)
    }

    private func createAPIKey() {
        guard StashSettings.apiKey == nil else {
            StashDebugLog.shared.add(.request, "Skipped generateAPIKey because a key is already saved")
            return
        }
        apiKeyLookupInFlight = true
        runPageGraphQL(StashHTTPFraming.generateAPIKeyMutation) { [weak self] result in
            guard let self else { return }
            self.apiKeyLookupInFlight = false
            switch result {
            case .failure(let error):
                StashDebugLog.shared.add(.error, "API key create failed: \(error.message)", isError: true)
                self.showMessage("Couldn't create an API key", error.message)
            case .success(let response):
                if response.status == 401 || response.status == 403 {
                    self.showMessage("Sign in first", "Stash asked for a sign-in before it would create an API key.")
                    return
                }
                switch StashHTTPFraming.generatedAPIKey(from: response.body) {
                case .success(let key):
                    let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty else {
                        self.showMessage("Couldn't create an API key", "Stash did not return a key.")
                        return
                    }
                    self.storeAccountAPIKey(trimmed)
                case .failure(let error):
                    StashDebugLog.shared.add(.error, "API key create failed: \(error.message)", isError: true)
                    self.showMessage("Couldn't create an API key", error.message)
                }
            }
        }
    }

    private func storeAccountAPIKey(_ key: String) {
        StashSettings.apiKey = key
        StashSettings.apiKeyOrigin = .account
        currentAPIKey = key
        StashDebugLog.shared.add(.request, "API key saved from Stash account")
        showAPIKeyToast()
    }

    private var keyFetchDelegate: StashTrustDelegate?
    private var keyFetchSession: URLSession?

    /// When the page script cannot run, ask Stash with URLSession. The saved API
    /// key is sent only on this native call. Session cookies are copied from the web view.
    private func fetchAPIKeyOverNetwork(interactive: Bool, note: String?) {
        guard !apiKeyLookupInFlight else { return }
        guard let server = StashSettings.validatedServerURL(from: currentServerURL ?? "") else {
            if interactive {
                showMessage("Sign in first", "Set a server and sign in on the page, then try again.")
            }
            return
        }
        guard let endpoint = StashHTTPFraming.directURL(server: server, path: graphqlPath(), query: nil) else { return }
        if let note {
            StashDebugLog.shared.add(.request, "API key page lookup failed (\(note)). Trying the server directly.")
        }
        apiKeyLookupInFlight = true
        WKWebsiteDataStore.default().httpCookieStore.getAllCookies { [weak self] cookies in
            DispatchQueue.main.async {
                self?.sendKeyQuery(endpoint: endpoint, server: server, cookies: cookies, interactive: interactive)
            }
        }
    }

    private func sendKeyQuery(endpoint: URL, server: URL, cookies: [HTTPCookie], interactive: Bool) {
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = 20
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = try? JSONSerialization.data(withJSONObject: ["query": StashHTTPFraming.readAPIKeyQuery])
        if let apiKey = StashSettings.apiKey, !apiKey.isEmpty {
            request.setValue(apiKey, forHTTPHeaderField: "ApiKey")
        }
        let storage = HTTPCookieStorage()
        storage.cookieAcceptPolicy = .always
        let serverHost = server.host?.lowercased() ?? ""
        for cookie in cookies {
            let domain = cookie.domain.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased()
            if domain == serverHost {
                storage.setCookie(cookie)
            }
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = storage
        configuration.httpShouldSetCookies = true
        let delegate = StashTrustDelegate(server: server, allowUntrusted: StashSettings.trustServerCertificate)
        let session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
        keyFetchDelegate = delegate
        keyFetchSession = session
        session.dataTask(with: request) { [weak self] data, response, error in
            session.finishTasksAndInvalidate()
            DispatchQueue.main.async {
                guard let self else { return }
                self.apiKeyLookupInFlight = false
                if self.keyFetchSession === session {
                    self.keyFetchSession = nil
                    self.keyFetchDelegate = nil
                }
                if let error {
                    StashDebugLog.shared.add(.error, "API key lookup failed: \(error.localizedDescription)", isError: true)
                    if interactive {
                        self.showMessage("Couldn't read the API key", error.localizedDescription)
                    }
                    return
                }
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                self.handleAPIKeyRead(status: status, body: data ?? Data(), interactive: interactive)
            }
        }.resume()
    }

    private func graphqlPath() -> String {
        guard let server = StashSettings.validatedServerURL(from: currentServerURL ?? "") else { return "/graphql" }
        let base = URLComponents(url: server, resolvingAgainstBaseURL: false)?.percentEncodedPath ?? ""
        let trimmed = base.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if trimmed.isEmpty { return "/graphql" }
        return "/" + trimmed + "/graphql"
    }

    private struct PageError: Error {
        var message: String
    }

    private func runPageGraphQL(_ query: String, completion: @escaping (Result<(status: Int, body: Data), PageError>) -> Void) {
        let script = """
        const response = await fetch(path, {
          method: "POST",
          credentials: "include",
          headers: { "Content-Type": "application/json", "Accept": "application/json" },
          body: JSON.stringify({ query: query })
        });
        const text = await response.text();
        return { status: response.status, body: text };
        """
        webView.callAsyncJavaScript(
            script,
            arguments: ["path": graphqlPath(), "query": query],
            in: nil,
            in: .page
        ) { result in
            DispatchQueue.main.async {
                switch result {
                case .failure(let error):
                    completion(.failure(PageError(message: error.localizedDescription)))
                case .success(let value):
                    guard let payload = value as? [String: Any] else {
                        completion(.failure(PageError(message: "The page did not return a result.")))
                        return
                    }
                    let status = (payload["status"] as? NSNumber)?.intValue ?? 0
                    let text = payload["body"] as? String ?? ""
                    completion(.success((status, Data(text.utf8))))
                }
            }
        }
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        if message.name == Self.pullHandlerName {
            refreshWebView()
            return
        }
        if message.name == Self.consoleHandlerName {
            handleConsole(message.body)
            return
        }
        if message.name == Self.netHandlerName {
            handleNetLog(message.body)
            return
        }
        guard message.name == Self.settingsHandlerName else { return }
        openSettings()
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
    ) {
        if let url = navigationAction.request.url {
            lastDecideURL = StashHTTPFraming.sanitizedURLString(url)
            StashDebugLog.shared.add(.navigation, "decide \(lastDecideURL)")
        }
        decisionHandler(.allow)
    }

    func webView(
        _ webView: WKWebView,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        let server = StashSettings.validatedServerURL(from: currentServerURL ?? "")
        StashTrust.decide(
            challenge: challenge,
            server: server,
            allowUntrusted: StashSettings.trustServerCertificate,
            completion: completionHandler
        )
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse, decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        if let http = navigationResponse.response as? HTTPURLResponse {
            let frame = navigationResponse.isForMainFrame ? "main" : "frame"
            let address = http.url.map { StashHTTPFraming.sanitizedURLString($0) } ?? ""
            StashDebugLog.shared.add(.navigation, "response \(frame) \(http.statusCode) \(address)")
            if navigationResponse.isForMainFrame {
                mainFrameHTTPStatus = http.statusCode
            }
        }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        rememberNavigation(navigation)
        StashDebugLog.shared.add(.navigation, "didStart \(lastDecideURL)")
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        let address = webView.url.map { StashHTTPFraming.sanitizedURLString($0) } ?? ""
        StashDebugLog.shared.add(.navigation, "didCommit \(address)")
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        let finishedGeneration = navigationGeneration(navigation)
        if let navigation {
            navigationGenerations.removeValue(forKey: ObjectIdentifier(navigation))
        }
        guard finishedGeneration == loadGeneration else { return }
        disarmLoadTimeout()
        endRefreshing()
        let address = webView.url.map { StashHTTPFraming.sanitizedURLString($0) } ?? ""
        StashDebugLog.shared.add(.navigation, "didFinish \(address)")
        guard let scheme = webView.url?.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            return
        }
        let generation = loadGeneration
        let status = mainFrameHTTPStatus ?? 200
        if (300..<400).contains(status) {
            showLoadError("The server sent a redirect (HTTP \(status)) and the page did not open it.")
            return
        }
        guard status >= 400 else {
            hideLoadError()
            if let page = webView.url {
                refreshSessionCookie(server: nil)
                maybeFetchAPIKey(from: page)
            }
            return
        }
        webView.evaluateJavaScript("document.body ? document.body.innerText : ''") { [weak self] result, _ in
            guard let self, self.loadGeneration == generation else { return }
            let body = (result as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let clipped = body.count > 300 ? String(body.prefix(300)) : body
            let message = clipped.isEmpty ? "The server replied with HTTP \(status)." : clipped
            self.showLoadError(message)
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        finishFailed(navigation, error: error)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        finishFailed(navigation, error: error)
    }

    private func finishFailed(_ navigation: WKNavigation!, error: Error) {
        let generation = navigationGeneration(navigation)
        navigationGenerations.removeValue(forKey: ObjectIdentifier(navigation))
        guard generation == loadGeneration else { return }
        disarmLoadTimeout()
        endRefreshing()
        if Self.isBenignNavigationError(error) {
            StashDebugLog.shared.add(.navigation, "didFail cancelled")
            return
        }
        StashDebugLog.shared.add(.navigation, "didFail \(error.localizedDescription)", isError: true)
        showLoadError(error.localizedDescription)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        disarmLoadTimeout()
        endRefreshing()
        StashDebugLog.shared.add(.navigation, "processTerminated", isError: true)
        showLoadError("The page stopped. Try again.")
    }

    private func handleConsole(_ body: Any) {
        guard let payload = body as? [String: Any] else { return }
        let level = payload["level"] as? String ?? "log"
        let text = payload["message"] as? String ?? ""
        let failed = level == "error"
        StashDebugLog.shared.add(.console, "\(level) \(text)", isError: failed)
        if failed {
            notePageProblem(text)
        }
    }

    private func handleNetLog(_ body: Any) {
        guard let payload = body as? [String: Any] else { return }
        let name = payload["name"] as? String ?? ""
        let kind = payload["kind"] as? String ?? "resource"
        let status = Self.number(payload["status"])
        let received = Self.number(payload["received"])
        let decoded = Self.number(payload["decoded"])
        let duration = Self.number(payload["duration"])
        let statusText = status > 0 ? "\(status)" : "?"
        let line = "page \(kind) \(name) -> \(statusText) received=\(received) decoded=\(decoded) \(duration)ms"
        let failed = status >= 400
        StashDebugLog.shared.add(.request, line, isError: failed)
        if failed {
            notePageProblem("Resource HTTP \(status): \(name)")
        }
    }

    private static func number(_ value: Any?) -> Int {
        if let number = value as? NSNumber { return number.intValue }
        if let number = value as? Int { return number }
        if let number = value as? Double { return Int(number) }
        return 0
    }

    private static let debugScript = """
    (function() {
      if (window.__stashDebug) return;
      window.__stashDebug = true;
      function text(value) {
        if (value == null) return "";
        if (typeof value === "string") return value;
        try { return JSON.stringify(value); } catch (e) { return String(value); }
      }
      function send(level, message) {
        try {
          window.webkit.messageHandlers.consoleLog.postMessage({level: level, message: String(message)});
        } catch (e) {}
      }
      ["log", "warn", "error"].forEach(function(level) {
        var original = console[level];
        console[level] = function() {
          var parts = [];
          for (var i = 0; i < arguments.length; i++) parts.push(text(arguments[i]));
          send(level, parts.join(" "));
          if (original) {
            try { original.apply(console, arguments); } catch (e) {}
          }
        };
      });
      window.addEventListener("error", function(event) {
        var target = event.target;
        if (target && target !== window) {
          var url = target.src || target.href || "";
          send("error", "Resource failed: " + (target.tagName || "resource") + " " + url);
          return;
        }
        send("error", "Uncaught: " + (event.message || "error") + " " + (event.filename || "") + ":" + (event.lineno || 0));
      }, true);
      window.addEventListener("unhandledrejection", function(event) {
        var reason = event.reason;
        var message = reason && reason.message ? reason.message : text(reason);
        send("error", "Unhandled rejection: " + message);
      });
      if (window.PerformanceObserver) {
        try {
          var observer = new PerformanceObserver(function(list) {
            var entries = list.getEntries();
            for (var i = 0; i < entries.length; i++) {
              var entry = entries[i];
              if (!entry.name || entry.entryType !== "resource") continue;
              try {
                window.webkit.messageHandlers.netLog.postMessage({
                  name: String(entry.name),
                  kind: String(entry.initiatorType || "resource"),
                  duration: entry.duration || 0,
                  received: entry.transferSize || 0,
                  decoded: entry.decodedBodySize || 0,
                  status: (typeof entry.responseStatus === "number") ? entry.responseStatus : 0
                });
              } catch (e) {}
            }
          });
          observer.observe({type: "resource", buffered: true});
        } catch (e) {}
      }
    })();
    """

    private static let pullScript = """
    (function() {
      if (window.__stashPullToRefresh) return;
      window.__stashPullToRefresh = true;
      var startY = 0;
      var tracking = false;
      var triggered = false;
      function atTop(node) {
        var current = node;
        while (current && current !== document.body && current !== document.documentElement) {
          if (current.scrollHeight > current.clientHeight + 2) {
            var overflow = window.getComputedStyle(current).overflowY;
            if ((overflow === "auto" || overflow === "scroll" || overflow === "overlay") && current.scrollTop > 2) {
              return false;
            }
          }
          current = current.parentElement;
        }
        var root = document.scrollingElement || document.documentElement;
        return !root || root.scrollTop <= 2;
      }
      document.addEventListener("touchstart", function(event) {
        if (!event.touches || event.touches.length !== 1) { tracking = false; return; }
        var target = event.target;
        if (target && target.closest && target.closest("input, textarea, select, [contenteditable='true']")) {
          tracking = false;
          return;
        }
        startY = event.touches[0].clientY;
        triggered = false;
        tracking = atTop(target);
      }, {passive: true, capture: true});
      document.addEventListener("touchmove", function(event) {
        if (!tracking || triggered || !event.touches || event.touches.length !== 1) return;
        if (event.touches[0].clientY - startY > 90) {
          triggered = true;
          tracking = false;
          try { window.webkit.messageHandlers.pullRefresh.postMessage("refresh"); } catch (e) {}
        }
      }, {passive: true, capture: true});
      document.addEventListener("touchend", function() { tracking = false; }, {passive: true, capture: true});
      document.addEventListener("touchcancel", function() { tracking = false; }, {passive: true, capture: true});
    })();
    """

    private static let welcomeHTML = """
    <!DOCTYPE html>
    <html>
    <head>
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <meta name="color-scheme" content="light dark">
        <style>
            :root { color-scheme: light dark; }
            body {
                font-family: -apple-system, BlinkMacSystemFont, sans-serif;
                padding: 72px 24px 40px;
                text-align: center;
                background: #f2f2f7;
                color: #1c1c1e;
                margin: 0;
            }
            h1 { color: #007aff; font-weight: 600; }
            p { line-height: 1.4; }
            .button {
                background: #007aff;
                color: #fff;
                padding: 12px 24px;
                border-radius: 10px;
                text-decoration: none;
                display: inline-block;
                margin-top: 12px;
            }
            @media (prefers-color-scheme: dark) {
                body { background: #000; color: #f2f2f7; }
                h1 { color: #0a84ff; }
                .button { background: #0a84ff; }
            }
        </style>
    </head>
    <body>
        <h1>Welcome to Stash</h1>
        <p>Connect to your own Stash server to get started.</p>
        <p>Use the gear at the top right, or the button below, to enter the server address.</p>
        <a href="#" onclick="window.webkit.messageHandlers.settings.postMessage('open'); return false;" class="button">Open Settings</a>
    </body>
    </html>
    """
}

private final class ToastLabel: UILabel {
    override var intrinsicContentSize: CGSize {
        let size = super.intrinsicContentSize
        return CGSize(width: size.width + 28, height: max(36, size.height + 16))
    }
}

private final class WeakScriptMessageHandler: NSObject, WKScriptMessageHandler {
    weak var target: WKScriptMessageHandler?

    init(target: WKScriptMessageHandler) {
        self.target = target
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.userContentController(userContentController, didReceive: message)
    }
}
