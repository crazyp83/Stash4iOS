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
    private var mainFrameHTTPStatus: Int?
    private static let settingsHandlerName = "settings"
    private static let pullHandlerName = "pullRefresh"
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
        let controller = webView?.configuration.userContentController
        controller?.removeScriptMessageHandler(forName: Self.settingsHandlerName)
        controller?.removeScriptMessageHandler(forName: Self.pullHandlerName)
    }

    private func setupWebView() {
        let config = WKWebViewConfiguration()
        // Persistent store so the login cookie survives leaving the page and relaunching.
        config.websiteDataStore = .default()
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        let controller = config.userContentController
        controller.addUserScript(WKUserScript(source: Self.pullScript, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        controller.add(WeakScriptMessageHandler(target: self), name: Self.settingsHandlerName)
        controller.add(WeakScriptMessageHandler(target: self), name: Self.pullHandlerName)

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

        let stack = UIStackView(arrangedSubviews: [loadErrorLabel, retryButton])
        stack.axis = .vertical
        stack.spacing = 16
        stack.translatesAutoresizingMaskIntoConstraints = false
        loadErrorPanel.addSubview(stack)
        view.addSubview(loadErrorPanel)

        NSLayoutConstraint.activate([
            loadErrorPanel.topAnchor.constraint(equalTo: view.topAnchor),
            loadErrorPanel.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            loadErrorPanel.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            loadErrorPanel.trailingAnchor.constraint(equalTo: view.trailingAnchor),

            stack.centerYAnchor.constraint(equalTo: loadErrorPanel.centerYAnchor),
            stack.leadingAnchor.constraint(equalTo: loadErrorPanel.safeAreaLayoutGuide.leadingAnchor, constant: 24),
            stack.trailingAnchor.constraint(equalTo: loadErrorPanel.safeAreaLayoutGuide.trailingAnchor, constant: -24),
            retryButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44)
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
        StashProxy.shared.update(server: server, apiKey: currentAPIKey)
        beginPageLoad()
        do {
            let local = try StashProxy.shared.localPageURL(for: server, path: path)
            webView.load(URLRequest(url: local))
        } catch {
            showError(error.localizedDescription)
        }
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
        hideLoadError()
    }

    private func loadStashServer(_ urlString: String) {
        guard let serverURL = StashSettings.validatedServerURL(from: urlString) else {
            endRefreshing()
            showWelcomeScreen()
            showError("That server address isn't valid. Use an http or https address.")
            return
        }

        StashProxy.shared.update(server: serverURL, apiKey: currentAPIKey)
        beginPageLoad()
        do {
            let localURL = try StashProxy.shared.localPageURL(for: serverURL)
            webView.load(URLRequest(url: localURL))
        } catch {
            endRefreshing()
            showError(error.localizedDescription)
        }
    }

    private func showWelcomeScreen() {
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
        if let url = webView.url, url.scheme == "http" || url.scheme == "https" {
            if let serverURL = StashSettings.validatedServerURL(from: currentServerURL ?? "") {
                StashProxy.shared.update(server: serverURL, apiKey: currentAPIKey)
            }
            beginPageLoad()
            webView.reload()
            return
        }

        if let serverURL = currentServerURL {
            loadStashServer(serverURL)
            return
        }

        endRefreshing()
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
        let clipped = message.count > 300 ? String(message.prefix(300)) : message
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

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        if message.name == Self.pullHandlerName {
            refreshWebView()
            return
        }
        guard message.name == Self.settingsHandlerName else { return }
        openSettings()
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse, decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        if navigationResponse.isForMainFrame, let http = navigationResponse.response as? HTTPURLResponse {
            mainFrameHTTPStatus = http.statusCode
        }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        endRefreshing()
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
        endRefreshing()
        guard !Self.isBenignNavigationError(error) else { return }
        showLoadError(error.localizedDescription)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        endRefreshing()
        guard !Self.isBenignNavigationError(error) else { return }
        showLoadError(error.localizedDescription)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        endRefreshing()
        showLoadError("The page stopped. Try again.")
    }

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

private final class WeakScriptMessageHandler: NSObject, WKScriptMessageHandler {
    weak var target: WKScriptMessageHandler?

    init(target: WKScriptMessageHandler) {
        self.target = target
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.userContentController(userContentController, didReceive: message)
    }
}
