import Darwin
import MessageUI
import Network
import UIKit

/// One address for debug mail. The log stays on the device until the person sends it.
final class StashDebugMail: NSObject, MFMailComposeViewControllerDelegate {
    static let address = "crazyp@mail.grokbot.com"
    static let shared = StashDebugMail()

    private static let dayStamp: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    static func subject() -> String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
        return "Stash4iOS debug log \(version) (\(build)) \(dayStamp.string(from: Date()))"
    }

    static func summary() -> String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
        let proxy = StashHTTPFraming.shouldUseProxy(
            apiKeyIsSet: StashSettings.apiKey != nil,
            apiKeyWasTyped: StashSettings.apiKeyOrigin == .manual,
            hasCookieSession: StashSettings.hasSessionCookie,
            trustCertificate: StashSettings.trustServerCertificate,
            bypass: StashSettings.bypassProxy
        )
        return [
            "App: Stash4iOS \(version) (\(build))",
            "iOS: \(UIDevice.current.systemVersion)",
            "Device: \(deviceModel())",
            "Server: \(StashHTTPFraming.serverHost(from: StashSettings.serverURL))",
            "Proxy: \(proxy ? "on" : "off")",
            "Last error: \(StashDebugLog.shared.lastErrorText)"
        ].joined(separator: "\n")
    }

    func present(from controller: UIViewController) {
        let summary = Self.summary()
        let subject = Self.subject()
        let log = StashDebugLog.shared.exportText()
        if MFMailComposeViewController.canSendMail() {
            let mail = MFMailComposeViewController()
            mail.mailComposeDelegate = self
            mail.setToRecipients([Self.address])
            mail.setSubject(subject)
            mail.setMessageBody(summary, isHTML: false)
            if let data = log.data(using: .utf8) {
                mail.addAttachmentData(data, mimeType: "text/plain", fileName: "stash4ios-debug-log.txt")
            }
            controller.present(mail, animated: true)
            return
        }
        let alert = UIAlertController(
            title: "Mail isn't set up",
            message: "This iPhone can't send mail from the app. Open a draft in your mail app, or share the log file.",
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: "Open Mail Draft", style: .default) { [weak self, weak controller] _ in
            guard let self, let controller else { return }
            self.openMailto(subject: subject, body: summary, from: controller)
        })
        alert.addAction(UIAlertAction(title: "Share Log", style: .default) { [weak self, weak controller] _ in
            guard let self, let controller else { return }
            self.shareLog(from: controller)
        })
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        controller.present(alert, animated: true)
    }

    func mailComposeController(
        _ controller: MFMailComposeViewController,
        didFinishWith result: MFMailComposeResult,
        error: Error?
    ) {
        controller.dismiss(animated: true)
    }

    func shareLog(from controller: UIViewController) {
        let url = Self.writeLogFile()
        let activity = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        if let popover = activity.popoverPresentationController {
            popover.sourceView = controller.view
            popover.sourceRect = CGRect(x: controller.view.bounds.midX, y: controller.view.bounds.midY, width: 1, height: 1)
        }
        controller.present(activity, animated: true)
    }

    private func openMailto(subject: String, body: String, from controller: UIViewController) {
        var components = URLComponents()
        components.scheme = "mailto"
        components.path = Self.address
        components.queryItems = [
            URLQueryItem(name: "subject", value: subject),
            URLQueryItem(name: "body", value: body)
        ]
        guard let url = components.url else {
            shareLog(from: controller)
            return
        }
        UIApplication.shared.open(url, options: [:]) { [weak self, weak controller] opened in
            guard let self, let controller, !opened, controller.presentedViewController == nil else { return }
            self.shareLog(from: controller)
        }
    }

    static func writeLogFile() -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("stash4ios-debug-log.txt")
        let text = StashDebugLog.shared.exportText()
        try? text.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    private static func deviceModel() -> String {
        var system = utsname()
        uname(&system)
        let machine = withUnsafePointer(to: &system.machine) {
            $0.withMemoryRebound(to: CChar.self, capacity: 1) {
                String(cString: $0)
            }
        }
        let kind = UIDevice.current.model
        if machine.isEmpty { return kind }
        return "\(kind) (\(machine))"
    }
}

final class StashDebugViewController: UIViewController {
    private let statusLabel = UILabel()
    private let bypassSwitch = UISwitch()
    private let diagButton = UIButton(type: .system)
    private let logView = UITextView()
    private var diagnosticGeneration = 0
    private var probe: PageProbe?
    private var pageHTML = ""
    private var assetScore = 0

    deinit {
        diagnosticGeneration += 1
        probe?.cancel()
        if StashDebugLog.shared.onUpdate != nil {
            StashDebugLog.shared.onUpdate = nil
        }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Debug"
        view.backgroundColor = .systemBackground
        if navigationController?.viewControllers.first == self {
            navigationItem.leftBarButtonItem = UIBarButtonItem(barButtonSystemItem: .close, target: self, action: #selector(close))
        }
        setup()
        StashDebugLog.shared.onUpdate = { [weak self] in
            self?.reloadLog()
        }
        reloadLog()
    }

    private func setup() {
        statusLabel.font = .preferredFont(forTextStyle: .subheadline)
        statusLabel.textColor = .secondaryLabel
        statusLabel.numberOfLines = 0
        statusLabel.adjustsFontForContentSizeCategory = true

        let bypassTitle = UILabel()
        bypassTitle.text = "Bypass proxy"
        bypassTitle.font = .preferredFont(forTextStyle: .body)
        bypassTitle.numberOfLines = 0
        bypassTitle.adjustsFontForContentSizeCategory = true
        bypassSwitch.isOn = StashSettings.bypassProxy
        bypassSwitch.accessibilityLabel = "Bypass proxy"
        bypassSwitch.addTarget(self, action: #selector(bypassChanged), for: .valueChanged)
        let bypassRow = UIStackView(arrangedSubviews: [bypassTitle, bypassSwitch])
        bypassRow.axis = .horizontal
        bypassRow.alignment = .center
        bypassRow.spacing = 12
        bypassTitle.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let bypassNote = UILabel()
        bypassNote.text = "Load the server address directly, even when an API key or the certificate switch would use the on-device proxy."
        bypassNote.font = .preferredFont(forTextStyle: .footnote)
        bypassNote.textColor = .secondaryLabel
        bypassNote.numberOfLines = 0
        bypassNote.adjustsFontForContentSizeCategory = true

        diagButton.addTarget(self, action: #selector(runDiagnostics), for: .touchUpInside)
        style(diagButton, title: "Run diagnostics", kind: .tinted)
        let copyButton = UIButton(type: .system)
        copyButton.addTarget(self, action: #selector(copyLog), for: .touchUpInside)
        style(copyButton, title: "Copy log", kind: .gray)
        let shareButton = UIButton(type: .system)
        shareButton.addTarget(self, action: #selector(shareLog), for: .touchUpInside)
        style(shareButton, title: "Share log", kind: .gray)
        let sendButton = UIButton(type: .system)
        sendButton.addTarget(self, action: #selector(sendLog), for: .touchUpInside)
        style(sendButton, title: "Send to Developer", kind: .filled)

        logView.isEditable = false
        logView.alwaysBounceVertical = true
        logView.font = UIFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        logView.textColor = .label
        logView.backgroundColor = .secondarySystemBackground
        logView.layer.cornerRadius = 10
        logView.textContainerInset = UIEdgeInsets(top: 10, left: 8, bottom: 10, right: 8)
        logView.accessibilityLabel = "Debug log"

        let controls = UIStackView(arrangedSubviews: [
            statusLabel, bypassRow, bypassNote, diagButton, copyButton, shareButton, sendButton
        ])
        controls.axis = .vertical
        controls.spacing = 12
        controls.setCustomSpacing(4, after: bypassRow)
        controls.translatesAutoresizingMaskIntoConstraints = false
        logView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(controls)
        view.addSubview(logView)

        NSLayoutConstraint.activate([
            controls.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 16),
            controls.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 20),
            controls.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -20),

            logView.topAnchor.constraint(equalTo: controls.bottomAnchor, constant: 16),
            logView.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 20),
            logView.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -20),
            logView.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -12)
        ])
        updateStatus()
    }

    private enum ButtonKind {
        case filled, tinted, gray
    }

    private func style(_ button: UIButton, title: String, kind: ButtonKind) {
        var config: UIButton.Configuration
        switch kind {
        case .filled: config = .filled()
        case .tinted: config = .tinted()
        case .gray: config = .gray()
        }
        config.title = title
        config.cornerStyle = .medium
        config.buttonSize = .large
        button.configuration = config
        button.accessibilityLabel = title
    }

    private func updateStatus() {
        let proxy = StashHTTPFraming.shouldUseProxy(
            apiKeyIsSet: StashSettings.apiKey != nil,
            apiKeyWasTyped: StashSettings.apiKeyOrigin == .manual,
            hasCookieSession: StashSettings.hasSessionCookie,
            trustCertificate: StashSettings.trustServerCertificate,
            bypass: bypassSwitch.isOn
        )
        statusLabel.text = proxy
            ? "Page loads go through the on-device proxy."
            : "Page loads open the server directly."
    }

    @objc private func bypassChanged() {
        StashSettings.bypassProxy = bypassSwitch.isOn
        updateStatus()
        StashDebugLog.shared.add(.navigation, "bypass proxy \(bypassSwitch.isOn ? "on" : "off")")
        NotificationCenter.default.post(name: .stashProxyBypassChanged, object: nil)
    }

    @objc private func close() {
        dismiss(animated: true)
    }

    @objc private func copyLog() {
        UIPasteboard.general.string = StashDebugLog.shared.exportText()
        let alert = UIAlertController(title: "Log copied", message: nil, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        present(alert, animated: true)
    }

    @objc private func shareLog() {
        StashDebugMail.shared.shareLog(from: self)
    }

    @objc private func sendLog() {
        StashDebugMail.shared.present(from: self)
    }

    private func reloadLog() {
        let text = StashDebugLog.shared.exportText()
        logView.text = text
        let length = (logView.text as NSString).length
        logView.scrollRangeToVisible(NSRange(location: length, length: 0))
    }

    @objc private func runDiagnostics() {
        guard diagnosticGeneration >= 0 else { return }
        guard let server = StashSettings.serverURL.flatMap({ StashSettings.validatedServerURL(from: $0) }) else {
            StashDebugLog.shared.add(.diagnostic, "FAIL diagnostics no server is saved", isError: true)
            return
        }
        diagnosticGeneration += 1
        probe?.cancel()
        pageHTML = ""
        assetScore = 0
        setDiagnosing(true)
        StashProxy.shared.update(server: server, apiKey: StashSettings.apiKey)
        StashDebugLog.shared.add(.diagnostic, "diagnostics started")
        let generation = diagnosticGeneration
        let root = Self.rooted("/", server: server)
        let login = Self.rooted("/login", server: server)
        checkDNS(server: server) { [weak self] in
            guard let self, self.diagnosticGeneration == generation else { return }
            self.checkPage(server: server, path: root.path, query: root.query, label: "GET \(root.path)") { [weak self] in
                guard let self, self.diagnosticGeneration == generation else { return }
                self.checkPage(server: server, path: login.path, query: nil, label: "GET \(login.path)") { [weak self] in
                    guard let self, self.diagnosticGeneration == generation else { return }
                    self.checkGraphQL(server: server) { [weak self] in
                        guard let self, self.diagnosticGeneration == generation else { return }
                        self.checkAssets(server: server) { [weak self] in
                            guard let self, self.diagnosticGeneration == generation else { return }
                            StashDebugLog.shared.add(.diagnostic, "diagnostics finished")
                            self.setDiagnosing(false)
                        }
                    }
                }
            }
        }
    }

    private func setDiagnosing(_ running: Bool) {
        diagButton.isEnabled = !running
        var config = diagButton.configuration ?? .tinted()
        config.showsActivityIndicator = running
        config.title = "Run diagnostics"
        diagButton.configuration = config
    }

    private func checkDNS(server: URL, done: @escaping () -> Void) {
        let scheme = server.scheme?.lowercased() ?? "https"
        guard let host = server.host,
              let port = NWEndpoint.Port(rawValue: UInt16(server.port ?? (scheme == "https" ? 443 : 80))) else {
            StashDebugLog.shared.add(.diagnostic, "FAIL DNS/TLS missing host", isError: true)
            done()
            return
        }
        let connection = NWConnection(
            host: NWEndpoint.Host(host),
            port: port,
            using: StashProxy.shared.upstreamParameters(server: server)
        )
        let gate = Gate()
        let finish: (String, Bool) -> Void = { line, failed in
            DispatchQueue.main.async {
                guard gate.claim() else { return }
                connection.cancel()
                StashDebugLog.shared.add(.diagnostic, line, isError: failed)
                done()
            }
        }
        connection.stateUpdateHandler = { state in
            switch state {
            case .ready:
                finish("PASS DNS/TLS \(host):\(port.rawValue)", false)
            case .failed(let error):
                finish("FAIL DNS/TLS \(host):\(port.rawValue) \(error.localizedDescription)", true)
            default:
                break
            }
        }
        connection.start(queue: DispatchQueue(label: "stash.diagnostics.dns"))
        DispatchQueue.global().asyncAfter(deadline: .now() + 8) {
            finish("FAIL DNS/TLS \(host):\(port.rawValue) timed out", true)
        }
    }

    private func checkPage(server: URL, path: String, query: String?, label: String, done: @escaping () -> Void) {
        compare(server: server, path: path, query: query, method: "GET", body: nil, label: label) { [weak self] direct in
            if let direct {
                self?.considerHTML(direct.body)
            }
            done()
        }
    }

    private func checkGraphQL(server: URL, done: @escaping () -> Void) {
        let body = Data(#"{"query":"{ version { version } }"}"#.utf8)
        let endpoint = Self.rooted("/graphql", server: server)
        compare(server: server, path: endpoint.path, query: nil, method: "POST", body: body, label: "POST \(endpoint.path)") { direct in
            if let direct, let version = Self.versionText(direct.body) {
                StashDebugLog.shared.add(.diagnostic, "POST /graphql version \(version)")
            }
            done()
        }
    }

    private func checkAssets(server: URL, done: @escaping () -> Void) {
        let refs = StashHTTPFraming.referencedAssets(in: pageHTML)
        let capped = Array(refs.prefix(40))
        if refs.count > capped.count {
            StashDebugLog.shared.add(.diagnostic, "note \(refs.count - capped.count) more assets not fetched")
        }
        if capped.isEmpty {
            StashDebugLog.shared.add(.diagnostic, "FAIL assets no script or stylesheet found in the page", isError: true)
            done()
            return
        }
        fetchAssets(server: server, refs: capped, index: 0, done: done)
    }

    private func fetchAssets(server: URL, refs: [String], index: Int, done: @escaping () -> Void) {
        guard index < refs.count else {
            done()
            return
        }
        let reference = refs[index]
        guard let asset = StashHTTPFraming.resolveAsset(reference, server: server) else {
            StashDebugLog.shared.add(.diagnostic, "FAIL asset \(reference) could not be read", isError: true)
            fetchAssets(server: server, refs: refs, index: index + 1, done: done)
            return
        }
        let next = { [weak self] in
            self?.fetchAssets(server: server, refs: refs, index: index + 1, done: done)
        }
        if StashHTTPFraming.isSameServer(asset, server) {
            let components = URLComponents(url: asset, resolvingAgainstBaseURL: false)
            let path = components?.percentEncodedPath ?? "/"
            compare(server: server, path: path.isEmpty ? "/" : path, query: components?.percentEncodedQuery, method: "GET", body: nil, label: "asset \(reference)") { _ in
                next()
            }
        } else {
            fetch(asset, method: "GET", body: nil, server: server) { [weak self] result in
                guard let self else { return }
                let (line, _) = self.describe("asset \(reference) external", result)
                StashDebugLog.shared.add(.diagnostic, line, isError: line.hasPrefix("FAIL"))
                next()
            }
        }
    }

    private func compare(
        server: URL,
        path: String,
        query: String?,
        method: String,
        body: Data?,
        label: String,
        done: @escaping (PageProbe.Result?) -> Void
    ) {
        guard let directURL = StashHTTPFraming.directURL(server: server, path: path, query: query) else {
            StashDebugLog.shared.add(.diagnostic, "FAIL \(label) direct address could not be built", isError: true)
            done(nil)
            return
        }
        fetch(directURL, method: method, body: body, server: server) { [weak self] direct in
            guard let self else { return }
            let (directLine, _) = self.describe("\(label) direct", direct)
            StashDebugLog.shared.add(.diagnostic, directLine, isError: directLine.hasPrefix("FAIL"))
            let local: URL
            do {
                local = try StashProxy.shared.localPageURL(for: server, path: path, query: query)
            } catch {
                StashDebugLog.shared.add(.diagnostic, "FAIL \(label) proxy \(error.localizedDescription)", isError: true)
                done(direct)
                return
            }
            self.fetch(local, method: method, body: body, server: server) { [weak self] proxy in
                guard let self else { return }
                let (proxyLine, _) = self.describe("\(label) proxy", proxy)
                StashDebugLog.shared.add(.diagnostic, proxyLine, isError: proxyLine.hasPrefix("FAIL"))
                if direct.truncated || proxy.truncated {
                    StashDebugLog.shared.add(.diagnostic, "FAIL \(label) body too large to compare", isError: true)
                } else if direct.bytes == proxy.bytes && direct.error == nil && proxy.error == nil {
                    StashDebugLog.shared.add(.diagnostic, "PASS \(label) sizes match \(direct.bytes)")
                } else {
                    StashDebugLog.shared.add(
                        .diagnostic,
                        "FAIL \(label) sizes direct=\(direct.bytes) proxy=\(proxy.bytes)",
                        isError: true
                    )
                }
                done(direct)
            }
        }
    }

    private func fetch(_ url: URL, method: String, body: Data?, server: URL, done: @escaping (PageProbe.Result) -> Void) {
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.httpBody = body
        request.timeoutInterval = 15
        request.cachePolicy = .reloadIgnoringLocalCacheData
        if method == "POST" {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue("application/json", forHTTPHeaderField: "Accept")
        }
        if let apiKey = StashSettings.apiKey, !apiKey.isEmpty, !StashHTTPFraming.isLoopback(url) {
            request.setValue(apiKey, forHTTPHeaderField: "ApiKey")
        }
        let probe = PageProbe()
        self.probe = probe
        probe.start(request: request, server: server, allowUntrusted: StashSettings.trustServerCertificate) { [weak self] result in
            if self?.probe === probe {
                self?.probe = nil
            }
            done(result)
        }
    }

    private func describe(_ label: String, _ result: PageProbe.Result) -> (String, Bool) {
        if let error = result.error, result.status == 0 {
            return ("FAIL \(label) \(error)", false)
        }
        let codes = result.redirects.map(String.init) + ["\(result.status)"]
        let status = codes.joined(separator: " -> ")
        let encoding = result.encoding.isEmpty ? "identity" : result.encoding
        let mime = result.mime.isEmpty ? "unknown" : result.mime
        var line = "\(label) \(status) \(mime) encoding=\(encoding) \(result.bytes) bytes \(result.milliseconds)ms"
        if result.truncated {
            line += " truncated"
        }
        if let error = result.error {
            line += " error=\(error)"
        }
        let ok = result.error == nil && ((200...399).contains(result.status) || result.status == 401 || result.status == 403)
        return ((ok ? "PASS " : "FAIL ") + line, ok)
    }

    /// `/` is the saved server path. `/login` and `/graphql` hang off that path.
    private static func rooted(_ suffix: String, server: URL) -> (path: String, query: String?) {
        let components = URLComponents(url: server, resolvingAgainstBaseURL: false)
        let base = components?.percentEncodedPath ?? ""
        let root = (base.isEmpty || base == "/") ? "" : (base.hasSuffix("/") ? String(base.dropLast()) : base)
        if suffix == "/" || suffix.isEmpty {
            return (root.isEmpty ? "/" : root, components?.percentEncodedQuery)
        }
        let extra = suffix.hasPrefix("/") ? suffix : "/" + suffix
        return (root + extra, nil)
    }

    private func considerHTML(_ data: Data) {
        guard let text = String(data: data, encoding: .utf8), text.contains("<") else { return }
        let score = StashHTTPFraming.referencedAssets(in: text).count
        if score >= assetScore {
            pageHTML = text
            assetScore = score
        }
    }

    private static func versionText(_ data: Data) -> String? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let payload = json["data"] as? [String: Any] else { return nil }
        if let version = (payload["version"] as? [String: Any])?["version"] as? String, !version.isEmpty {
            return version
        }
        if let version = payload["version"] as? String, !version.isEmpty {
            return version
        }
        return nil
    }
}

private final class Gate {
    private let lock = NSLock()
    private var claimed = false

    func claim() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if claimed { return false }
        claimed = true
        return true
    }
}

private final class PageProbe: NSObject, URLSessionDataDelegate {
    struct Result {
        var redirects: [Int]
        var status: Int
        var mime: String
        var encoding: String
        var bytes: Int
        var milliseconds: Int
        var body: Data
        var error: String?
        var truncated: Bool
    }

    private var redirects: [Int] = []
    private var data = Data()
    private var response: HTTPURLResponse?
    private var truncated = false
    private let maxBytes = 16 * 1024 * 1024
    private let started = Date()
    private var completion: ((Result) -> Void)?
    private var session: URLSession?
    private var server: URL?
    private var allowUntrusted = false

    func start(request: URLRequest, server: URL?, allowUntrusted: Bool, completion: @escaping (Result) -> Void) {
        self.server = server
        self.allowUntrusted = allowUntrusted
        self.completion = completion
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 15
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.waitsForConnectivity = false
        let session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
        self.session = session
        session.dataTask(with: request).resume()
    }

    func cancel() {
        session?.invalidateAndCancel()
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        self.response = response as? HTTPURLResponse
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard !truncated else { return }
        if self.data.count + data.count > maxBytes {
            truncated = true
            return
        }
        self.data.append(data)
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        redirects.append(response.statusCode)
        completionHandler(request)
    }

    func urlSession(
        _ session: URLSession,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        StashTrust.decide(
            challenge: challenge,
            server: server,
            allowUntrusted: allowUntrusted,
            completion: completionHandler
        )
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let status = response?.statusCode ?? 0
        let result = Result(
            redirects: redirects,
            status: status,
            mime: response?.value(forHTTPHeaderField: "Content-Type") ?? "",
            encoding: response?.value(forHTTPHeaderField: "Content-Encoding") ?? "",
            bytes: data.count,
            milliseconds: Int(Date().timeIntervalSince(started) * 1000),
            body: data,
            error: error.map { $0.localizedDescription },
            truncated: truncated
        )
        let completion = self.completion
        self.completion = nil
        session.finishTasksAndInvalidate()
        self.session = nil
        DispatchQueue.main.async {
            completion?(result)
        }
    }
}
