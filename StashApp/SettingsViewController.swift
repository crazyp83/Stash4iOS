import UIKit

protocol SettingsDelegate: AnyObject {
    func settingsDidSave(serverURL: String, apiKey: String)
    func settingsDidRequestAPIKey()
}

final class SettingsViewController: UIViewController, UITextFieldDelegate {
    weak var delegate: SettingsDelegate?

    private let scrollView = UIScrollView()
    private let urlTextField = UITextField()
    private let apiKeyTextField = UITextField()
    private let revealKeyButton = UIButton(type: .system)
    private let appearanceSegmentedControl = UISegmentedControl(items: ["System", "Light", "Dark"])
    private let trustSwitch = UISwitch()
    private let testButton = UIButton(type: .system)
    private var connectionTask: URLSessionDataTask?
    private var connectionGeneration = 0
    private var trustDelegate: StashTrustDelegate?
    private var trustSession: URLSession?

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Settings"
        view.backgroundColor = .systemBackground
        setupUI()
        loadSavedSettings()
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(keyboardWillChange),
            name: UIResponder.keyboardWillChangeFrameNotification,
            object: nil
        )
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        if isBeingDismissed || navigationController?.isBeingDismissed == true {
            connectionTask?.cancel()
        }
    }

    private func setupUI() {
        navigationItem.leftBarButtonItem = UIBarButtonItem(barButtonSystemItem: .cancel, target: self, action: #selector(cancel))
        navigationItem.rightBarButtonItem = UIBarButtonItem(barButtonSystemItem: .save, target: self, action: #selector(saveTapped))

        urlTextField.borderStyle = .roundedRect
        urlTextField.placeholder = "https://stash.example.com"
        urlTextField.keyboardType = .URL
        urlTextField.autocapitalizationType = .none
        urlTextField.autocorrectionType = .no
        urlTextField.textContentType = .URL
        urlTextField.returnKeyType = .next
        urlTextField.clearButtonMode = .whileEditing
        urlTextField.delegate = self
        urlTextField.accessibilityLabel = "Server URL"

        apiKeyTextField.borderStyle = .roundedRect
        apiKeyTextField.placeholder = "Optional"
        apiKeyTextField.isSecureTextEntry = true
        apiKeyTextField.autocapitalizationType = .none
        apiKeyTextField.autocorrectionType = .no
        apiKeyTextField.returnKeyType = .done
        apiKeyTextField.delegate = self
        apiKeyTextField.accessibilityLabel = "API key"

        revealKeyButton.setImage(UIImage(systemName: "eye"), for: .normal)
        revealKeyButton.accessibilityLabel = "Show API key"
        revealKeyButton.frame = CGRect(x: 0, y: 0, width: 36, height: 36)
        revealKeyButton.addTarget(self, action: #selector(toggleAPIKeyVisibility), for: .touchUpInside)
        apiKeyTextField.rightView = revealKeyButton
        apiKeyTextField.rightViewMode = .always

        appearanceSegmentedControl.addTarget(self, action: #selector(appearanceChanged), for: .valueChanged)

        var testConfig = UIButton.Configuration.tinted()
        testConfig.title = "Test Connection"
        testConfig.cornerStyle = .medium
        testConfig.buttonSize = .large
        testButton.configuration = testConfig
        testButton.addTarget(self, action: #selector(testConnection), for: .touchUpInside)

        var debugConfig = UIButton.Configuration.gray()
        debugConfig.title = "Debug"
        debugConfig.cornerStyle = .medium
        debugConfig.buttonSize = .large
        let debugButton = UIButton(configuration: debugConfig)
        debugButton.addTarget(self, action: #selector(openDebug), for: .touchUpInside)
        debugButton.accessibilityLabel = "Debug"

        var getKeyConfig = UIButton.Configuration.tinted()
        getKeyConfig.title = "Get API key from Stash"
        getKeyConfig.cornerStyle = .medium
        getKeyConfig.buttonSize = .large
        let getKeyButton = UIButton(configuration: getKeyConfig)
        getKeyButton.addTarget(self, action: #selector(getAPIKeyFromStash), for: .touchUpInside)
        getKeyButton.accessibilityLabel = "Get API key from Stash"

        let footnote = UILabel()
        footnote.text = "Optional. A key typed here is added to page requests when you are not signed in. Leave it empty to sign in on the page. After you sign in, the app can save the key from your Stash account and keep the page on that server."
        footnote.font = .preferredFont(forTextStyle: .footnote)
        footnote.textColor = .secondaryLabel
        footnote.numberOfLines = 0
        footnote.adjustsFontForContentSizeCategory = true

        let trustTitle = UILabel()
        trustTitle.text = "Trust this server's certificate"
        trustTitle.font = .preferredFont(forTextStyle: .body)
        trustTitle.numberOfLines = 0
        trustTitle.adjustsFontForContentSizeCategory = true
        trustSwitch.accessibilityLabel = "Trust this server's certificate"
        let trustRow = UIStackView(arrangedSubviews: [trustTitle, trustSwitch])
        trustRow.axis = .horizontal
        trustRow.alignment = .center
        trustRow.spacing = 12
        trustTitle.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let trustWarning = UILabel()
        trustWarning.text = "Only for the server address above. Turn this on when that server uses a self-signed or private certificate you expect. It does not trust any other server. Leave it off for a normal public certificate."
        trustWarning.font = .preferredFont(forTextStyle: .footnote)
        trustWarning.textColor = .systemOrange
        trustWarning.numberOfLines = 0
        trustWarning.adjustsFontForContentSizeCategory = true

        let serverGroup = labeledField(title: "Server", field: urlTextField)
        let keyGroup = labeledField(title: "API key", field: apiKeyTextField)
        let appearanceGroup = labeledField(title: "Appearance", field: appearanceSegmentedControl)

        let stack = UIStackView(arrangedSubviews: [
            serverGroup,
            keyGroup,
            getKeyButton,
            footnote,
            trustRow,
            trustWarning,
            appearanceGroup,
            testButton,
            debugButton
        ])
        stack.axis = .vertical
        stack.spacing = 20
        stack.setCustomSpacing(8, after: keyGroup)
        stack.setCustomSpacing(8, after: trustRow)
        stack.translatesAutoresizingMaskIntoConstraints = false

        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.keyboardDismissMode = .interactive
        scrollView.alwaysBounceVertical = true
        view.addSubview(scrollView)
        scrollView.addSubview(stack)

        let tap = UITapGestureRecognizer(target: self, action: #selector(dismissKeyboard))
        tap.cancelsTouchesInView = false
        view.addGestureRecognizer(tap)

        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            stack.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor, constant: 24),
            stack.leadingAnchor.constraint(equalTo: scrollView.frameLayoutGuide.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: scrollView.frameLayoutGuide.trailingAnchor, constant: -20),
            stack.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor, constant: -24)
        ])

    }

    private func labeledField(title: String, field: UIView) -> UIStackView {
        let label = UILabel()
        label.text = title
        label.font = .preferredFont(forTextStyle: .subheadline)
        label.textColor = .secondaryLabel
        label.adjustsFontForContentSizeCategory = true

        let stack = UIStackView(arrangedSubviews: [label, field])
        stack.axis = .vertical
        stack.spacing = 6
        return stack
    }

    private func loadSavedSettings() {
        if let savedURL = StashSettings.serverURL {
            urlTextField.text = savedURL
        } else {
            urlTextField.text = "https://"
        }
        apiKeyTextField.text = StashSettings.apiKey
        trustSwitch.isOn = StashSettings.trustServerCertificate
        appearanceSegmentedControl.selectedSegmentIndex = AppAppearance.saved.rawValue
    }

    @objc private func appearanceChanged(_ sender: UISegmentedControl) {
        let mode = AppAppearance(rawValue: sender.selectedSegmentIndex) ?? .system
        mode.save()
        mode.apply(to: view.window)
    }

    @objc private func toggleAPIKeyVisibility() {
        let current = apiKeyTextField.text
        apiKeyTextField.isSecureTextEntry.toggle()
        apiKeyTextField.text = current
        let hidden = apiKeyTextField.isSecureTextEntry
        revealKeyButton.setImage(UIImage(systemName: hidden ? "eye" : "eye.slash"), for: .normal)
        revealKeyButton.accessibilityLabel = hidden ? "Show API key" : "Hide API key"
    }

    @objc private func getAPIKeyFromStash() {
        let delegate = delegate
        dismiss(animated: true) {
            delegate?.settingsDidRequestAPIKey()
        }
    }

    @objc private func openDebug() {
        navigationController?.pushViewController(StashDebugViewController(), animated: true)
    }

    @objc private func testConnection() {
        view.endEditing(true)
        guard let serverURL = StashSettings.validatedServerURL(from: urlTextField.text ?? "") else {
            showAlert(
                "Check the address",
                "Enter a full server address, like https://stash.example.com or http://your-server:9999."
            )
            return
        }

        connectionGeneration += 1
        let generation = connectionGeneration
        connectionTask?.cancel()
        setTesting(true)

        var request = URLRequest(url: graphqlEndpoint(for: serverURL))
        request.httpMethod = "POST"
        request.timeoutInterval = 15
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let apiKey = apiKeyTextField.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !apiKey.isEmpty {
            request.setValue(apiKey, forHTTPHeaderField: "ApiKey")
        }

        do {
            request.httpBody = try JSONSerialization.data(withJSONObject: ["query": "{ version { version } }"])
        } catch {
            setTesting(false)
            showAlert("Couldn't test", "The connection check could not be built.")
            return
        }

        let delegate = StashTrustDelegate(server: serverURL, allowUntrusted: trustSwitch.isOn)
        let session = URLSession(configuration: .ephemeral, delegate: delegate, delegateQueue: nil)
        trustDelegate = delegate
        trustSession = session
        connectionTask = session.dataTask(with: request) { [weak self] data, response, error in
            DispatchQueue.main.async {
                guard let self, self.connectionGeneration == generation else { return }
                if let error = error as NSError?, error.domain == NSURLErrorDomain, error.code == NSURLErrorCancelled {
                    return
                }
                self.setTesting(false)
                guard self.viewIfLoaded?.window != nil else { return }
                let result = self.connectionResult(data: data, response: response, error: error)
                self.showAlert(result.title, result.message)
            }
        }
        connectionTask?.resume()
    }

    private func graphqlEndpoint(for server: URL) -> URL {
        let path = server.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if path == "graphql" || path.hasSuffix("/graphql") {
            return server
        }
        return server.appendingPathComponent("graphql")
    }

    private func connectionResult(data: Data?, response: URLResponse?, error: Error?) -> (title: String, message: String) {
        if let error {
            return ("Couldn't reach server", error.localizedDescription)
        }

        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard let data, !data.isEmpty else {
            if status == 401 || status == 403 {
                return (
                    "Server reachable",
                    "Stash answered HTTP \(status) and wants a sign-in. Leave the API key empty to sign in on the page, or paste an API key."
                )
            }
            return ("No response", "The server returned an empty response (HTTP \(status)).")
        }

        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let dataDict = json["data"] as? [String: Any] {
                let version = (dataDict["version"] as? [String: Any])?["version"] as? String
                    ?? dataDict["version"] as? String
                if let version, !version.isEmpty {
                    return ("Connected", "This looks like Stash \(version).")
                }
            }

            if let errors = json["errors"] as? [[String: Any]],
               let message = errors.first?["message"] as? String,
               !message.isEmpty {
                let rejected = status == 401 || status == 403
                    || message.localizedCaseInsensitiveContains("denied")
                    || message.localizedCaseInsensitiveContains("unauthorized")
                if rejected {
                    return ("Server reachable", "Stash responded, but it did not accept the API key. \(message)")
                }
                return ("Server reachable", "Stash responded, but the version check failed. \(message)")
            }
        }

        if (200...399).contains(status) {
            return ("Server reachable", "Got HTTP \(status), but the reply was not a Stash version. Check the address.")
        }
        return ("Couldn't verify server", "The server replied with HTTP \(status). Check the address and API key.")
    }

    private func setTesting(_ testing: Bool) {
        testButton.isEnabled = !testing
        var config = testButton.configuration ?? UIButton.Configuration.tinted()
        config.showsActivityIndicator = testing
        config.title = "Test Connection"
        testButton.configuration = config
    }

    @objc private func saveTapped() {
        view.endEditing(true)
        guard let url = StashSettings.validatedServerURL(from: urlTextField.text ?? "") else {
            showAlert(
                "Server address required",
                "Enter a full address, like https://stash.example.com or http://your-server:9999."
            )
            return
        }

        let apiKey = apiKeyTextField.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let savedURL = urlTextField.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? url.absoluteString
        let previousURL = StashSettings.serverURL
        let previousKey = StashSettings.apiKey
        let previousOrigin = StashSettings.apiKeyOrigin
        if previousURL != savedURL {
            StashSettings.hasSessionCookie = false
        }
        if apiKey.isEmpty {
            StashSettings.apiKeyOrigin = nil
        } else if apiKey == previousKey && previousOrigin == .account {
            StashSettings.apiKeyOrigin = .account
        } else {
            StashSettings.apiKeyOrigin = .manual
        }
        StashSettings.trustServerCertificate = trustSwitch.isOn
        delegate?.settingsDidSave(serverURL: savedURL, apiKey: apiKey)
        dismiss(animated: true)
    }

    @objc private func cancel() {
        dismiss(animated: true)
    }

    @objc private func dismissKeyboard() {
        view.endEditing(true)
    }

    @objc private func keyboardWillChange(_ note: Notification) {
        guard let frame = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect else { return }
        let inView = view.convert(frame, from: nil)
        let overlap = max(0, view.bounds.maxY - inView.minY)
        scrollView.contentInset.bottom = overlap
        scrollView.verticalScrollIndicatorInsets.bottom = overlap
    }

    private func showAlert(_ title: String, _ message: String) {
        guard presentedViewController == nil else { return }
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        present(alert, animated: true)
    }

    func textFieldDidBeginEditing(_ textField: UITextField) {
        guard textField == urlTextField else { return }
        if textField.text?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true {
            textField.text = "https://"
        }
        let current = textField.text ?? ""
        guard current == "https://" || current == "http://" else { return }
        DispatchQueue.main.async {
            let end = textField.endOfDocument
            textField.selectedTextRange = textField.textRange(from: end, to: end)
        }
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        if textField == urlTextField {
            apiKeyTextField.becomeFirstResponder()
        } else {
            textField.resignFirstResponder()
        }
        return true
    }
}
