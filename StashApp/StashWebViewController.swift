import UIKit
import WebKit

final class StashWebViewController: UIViewController, WKNavigationDelegate, SettingsDelegate, WKScriptMessageHandler {
    private var webView: WKWebView!
    private let settingsButton = UIButton(type: .system)
    private var currentServerURL: String?
    private var currentAPIKey: String?
    private static let settingsHandlerName = "settings"

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        setupWebView()
        setupSettingsButton()
        loadContent()
    }

    deinit {
        webView?.configuration.userContentController.removeScriptMessageHandler(forName: Self.settingsHandlerName)
    }

    private func setupWebView() {
        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        config.userContentController.add(WeakScriptMessageHandler(target: self), name: Self.settingsHandlerName)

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
        settingsButton.accessibilityHint = "Opens server, API key, and appearance settings"
        settingsButton.translatesAutoresizingMaskIntoConstraints = false
        settingsButton.addTarget(self, action: #selector(openSettings), for: .touchUpInside)
        view.addSubview(settingsButton)

        NSLayoutConstraint.activate([
            settingsButton.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 6),
            settingsButton.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -10),
            settingsButton.widthAnchor.constraint(equalToConstant: 44),
            settingsButton.heightAnchor.constraint(equalToConstant: 44)
        ])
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

    private func loadStashServer(_ urlString: String) {
        guard let serverURL = StashSettings.validatedServerURL(from: urlString) else {
            endRefreshing()
            showWelcomeScreen()
            showError("That server address isn't valid. Use an http or https address.")
            return
        }

        StashProxy.shared.update(server: serverURL, apiKey: currentAPIKey)
        do {
            let localURL = try StashProxy.shared.localPageURL(for: serverURL)
            webView.load(URLRequest(url: localURL))
        } catch {
            endRefreshing()
            showError(error.localizedDescription)
        }
    }

    private func showWelcomeScreen() {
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
        if let url = webView.url, url.scheme == "http" || url.scheme == "https" {
            if let serverURL = StashSettings.validatedServerURL(from: currentServerURL ?? "") {
                StashProxy.shared.update(server: serverURL, apiKey: currentAPIKey)
            }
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
        webView.scrollView.refreshControl?.endRefreshing()
    }

    private func showError(_ message: String) {
        guard view.window != nil else {
            DispatchQueue.main.async { [weak self] in
                guard let self, self.view.window != nil else { return }
                self.showError(message)
            }
            return
        }
        guard presentedViewController == nil else { return }

        let alert = UIAlertController(title: "Couldn't open Stash", message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        present(alert, animated: true)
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
        guard message.name == Self.settingsHandlerName else { return }
        openSettings()
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        endRefreshing()
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        endRefreshing()
        guard !Self.isBenignNavigationError(error) else { return }
        showError(error.localizedDescription)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        endRefreshing()
        guard !Self.isBenignNavigationError(error) else { return }
        showError(error.localizedDescription)
    }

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
