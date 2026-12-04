import UIKit

enum StashLibraryKind {
    case scenes
    case performers

    var title: String {
        switch self {
        case .scenes: return "Scenes"
        case .performers: return "Performers"
        }
    }

    var searchPlaceholder: String {
        switch self {
        case .scenes: return "Search scenes"
        case .performers: return "Search performers"
        }
    }
}

final class StashLibraryViewController: UIViewController, UITableViewDataSource, UITableViewDelegate, UISearchBarDelegate {
    let kind: StashLibraryKind
    weak var browsing: StashBrowsing?

    private let titleLabel = UILabel()
    private let switcher = UISegmentedControl(items: ["Web", "Scenes", "Performers"])
    private let searchBar = UISearchBar()
    private let tableView = UITableView(frame: .zero, style: .plain)
    private let statusLabel = UILabel()
    private let retryButton = UIButton(type: .system)
    private let refreshControl = UIRefreshControl()
    private var scenes: [StashScene] = []
    private var performers: [StashPerformer] = []
    private var totalCount = 0
    private var page = 1
    private var query = ""
    private var isLoading = false
    private var requestGeneration = 0
    private var searchTimer: Timer?
    private var loadedServer = ""
    private var server: URL? {
        StashSettings.serverURL.flatMap { StashSettings.validatedServerURL(from: $0) }
    }

    init(kind: StashLibraryKind) {
        self.kind = kind
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        return nil
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground

        titleLabel.text = kind.title
        titleLabel.font = .preferredFont(forTextStyle: .title2)
        titleLabel.adjustsFontForContentSizeCategory = true

        switcher.selectedSegmentIndex = kind == .scenes ? 1 : 2
        switcher.addTarget(self, action: #selector(switcherChanged), for: .valueChanged)

        searchBar.placeholder = kind.searchPlaceholder
        searchBar.searchBarStyle = .minimal
        searchBar.autocapitalizationType = .none
        searchBar.autocorrectionType = .no
        searchBar.delegate = self

        tableView.dataSource = self
        tableView.delegate = self
        tableView.keyboardDismissMode = .onDrag
        tableView.rowHeight = 76
        tableView.register(StashThumbCell.self, forCellReuseIdentifier: StashThumbCell.reuseID)
        refreshControl.addTarget(self, action: #selector(reloadFromStart), for: .valueChanged)
        tableView.refreshControl = refreshControl

        statusLabel.font = .preferredFont(forTextStyle: .body)
        statusLabel.textColor = .secondaryLabel
        statusLabel.numberOfLines = 0
        statusLabel.textAlignment = .center
        retryButton.setTitle("Try again", for: .normal)
        retryButton.addTarget(self, action: #selector(reloadFromStart), for: .touchUpInside)
        retryButton.isHidden = true

        let statusStack = UIStackView(arrangedSubviews: [statusLabel, retryButton])
        statusStack.axis = .vertical
        statusStack.spacing = 8
        statusStack.alignment = .center
        statusStack.translatesAutoresizingMaskIntoConstraints = false
        let statusContainer = UIView()
        statusContainer.addSubview(statusStack)
        NSLayoutConstraint.activate([
            statusStack.centerXAnchor.constraint(equalTo: statusContainer.centerXAnchor),
            statusStack.centerYAnchor.constraint(equalTo: statusContainer.centerYAnchor),
            statusStack.leadingAnchor.constraint(greaterThanOrEqualTo: statusContainer.leadingAnchor, constant: 24),
            statusStack.trailingAnchor.constraint(lessThanOrEqualTo: statusContainer.trailingAnchor, constant: -24)
        ])
        tableView.backgroundView = statusContainer

        let header = UIStackView(arrangedSubviews: [titleLabel, switcher, searchBar])
        header.axis = .vertical
        header.spacing = 8
        header.translatesAutoresizingMaskIntoConstraints = false
        tableView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(header)
        view.addSubview(tableView)

        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 12),
            header.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            header.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -64),
            tableView.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 8),
            tableView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            tableView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            tableView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])

        loadedServer = server?.absoluteString ?? ""
        reloadFromStart()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        prepareForDisplay()
    }

    func prepareForDisplay() {
        switcher.selectedSegmentIndex = kind == .scenes ? 1 : 2
        refreshIfNeeded()
    }

    private func refreshIfNeeded() {
        let current = server?.absoluteString ?? ""
        guard current != loadedServer else { return }
        loadedServer = current
        reloadFromStart()
    }

    @objc private func switcherChanged() {
        switch switcher.selectedSegmentIndex {
        case 0: browsing?.showWeb()
        case 1: browsing?.showScenes()
        case 2: browsing?.showPerformers()
        default: break
        }
    }

    @objc private func reloadFromStart() {
        page = 1
        scenes = []
        performers = []
        totalCount = 0
        tableView.reloadData()
        loadPage(reset: true)
    }

    private func loadNextPage() {
        let loaded = kind == .scenes ? scenes.count : performers.count
        guard !isLoading, loaded < totalCount else { return }
        page += 1
        loadPage(reset: false)
    }

    private func loadPage(reset: Bool) {
        guard server != nil else {
            showStatus("Set a server in Settings first.", canRetry: false)
            refreshControl.endRefreshing()
            return
        }
        if reset { requestGeneration += 1 }
        let generation = requestGeneration
        isLoading = true
        if reset { showStatus("Loading…", canRetry: false) }
        let finish: (Result<(items: Int, count: Int), Error>) -> Void = { [weak self] result in
            DispatchQueue.main.async {
                guard let self, self.requestGeneration == generation else { return }
                self.isLoading = false
                self.refreshControl.endRefreshing()
                switch result {
                case .failure(let error):
                    if reset {
                        self.showStatus(error.localizedDescription, canRetry: true)
                    }
                case .success(let page):
                    self.totalCount = page.count
                    self.showStatus(page.count == 0 ? "Nothing matched." : "", canRetry: false)
                    self.tableView.reloadData()
                }
            }
        }

        switch kind {
        case .scenes:
            StashAPI.shared.findScenes(matching: query, page: page) { [weak self] result in
                DispatchQueue.main.async {
                    guard let self, self.requestGeneration == generation else { return }
                    switch result {
                    case .success(let payload):
                        if reset { self.scenes = payload.items } else { self.scenes.append(contentsOf: payload.items) }
                        finish(.success((self.scenes.count, payload.count)))
                    case .failure(let error):
                        finish(.failure(error))
                    }
                }
            }
        case .performers:
            StashAPI.shared.findPerformers(matching: query, page: page) { [weak self] result in
                DispatchQueue.main.async {
                    guard let self, self.requestGeneration == generation else { return }
                    switch result {
                    case .success(let payload):
                        if reset { self.performers = payload.items } else { self.performers.append(contentsOf: payload.items) }
                        finish(.success((self.performers.count, payload.count)))
                    case .failure(let error):
                        finish(.failure(error))
                    }
                }
            }
        }
    }

    private func showStatus(_ text: String, canRetry: Bool) {
        statusLabel.text = text
        statusLabel.isHidden = text.isEmpty
        retryButton.isHidden = !canRetry
    }

    func searchBar(_ searchBar: UISearchBar, textDidChange searchText: String) {
        searchTimer?.invalidate()
        searchTimer = Timer.scheduledTimer(withTimeInterval: 0.35, repeats: false) { [weak self] _ in
            self?.query = searchText
            self?.reloadFromStart()
        }
    }

    func searchBarSearchButtonClicked(_ searchBar: UISearchBar) {
        searchBar.resignFirstResponder()
    }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        kind == .scenes ? scenes.count : performers.count
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        guard let cell = tableView.dequeueReusableCell(withIdentifier: StashThumbCell.reuseID, for: indexPath) as? StashThumbCell else {
            return UITableViewCell()
        }
        guard let server else { return cell }
        switch kind {
        case .scenes:
            let scene = scenes[indexPath.row]
            let imageURL = StashMediaURL.resolve(scene.paths?.screenshot, server: server)
            cell.configure(title: scene.displayTitle, detail: scene.subtitle, imageURL: imageURL, server: server, symbol: "film")
        case .performers:
            let performer = performers[indexPath.row]
            let imageURL = StashMediaURL.resolve(performer.imagePath, server: server)
            cell.configure(title: performer.displayTitle, detail: performer.subtitle, imageURL: imageURL, server: server, symbol: "person")
        }
        return cell
    }

    func tableView(_ tableView: UITableView, willDisplay cell: UITableViewCell, forRowAt indexPath: IndexPath) {
        let count = kind == .scenes ? scenes.count : performers.count
        if indexPath.row >= count - 8 {
            loadNextPage()
        }
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard let server else { return }
        let subject: StashDetailViewController.Subject
        switch kind {
        case .scenes:
            let scene = scenes[indexPath.row]
            subject = .scene(scene, imageURL: StashMediaURL.resolve(scene.paths?.screenshot, server: server), server: server)
        case .performers:
            let performer = performers[indexPath.row]
            subject = .performer(performer, imageURL: StashMediaURL.resolve(performer.imagePath, server: server), server: server)
        }
        let detail = StashDetailViewController(subject: subject)
        detail.browsing = browsing
        let navigation = UINavigationController(rootViewController: detail)
        present(navigation, animated: true)
    }
}

private final class StashThumbCell: UITableViewCell {
    static let reuseID = "StashThumbCell"
    private let thumb = UIImageView()
    private let titleLabel = UILabel()
    private let detailLabel = UILabel()
    private var imageTask: URLSessionDataTask?
    private var imageURL: URL?

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        accessoryType = .disclosureIndicator
        thumb.contentMode = .scaleAspectFill
        thumb.clipsToBounds = true
        thumb.layer.cornerRadius = 8
        thumb.backgroundColor = .secondarySystemBackground
        thumb.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = .preferredFont(forTextStyle: .body)
        titleLabel.adjustsFontForContentSizeCategory = true
        detailLabel.font = .preferredFont(forTextStyle: .subheadline)
        detailLabel.textColor = .secondaryLabel
        detailLabel.adjustsFontForContentSizeCategory = true
        let text = UIStackView(arrangedSubviews: [titleLabel, detailLabel])
        text.axis = .vertical
        text.spacing = 2
        text.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(thumb)
        contentView.addSubview(text)
        NSLayoutConstraint.activate([
            thumb.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 16),
            thumb.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            thumb.widthAnchor.constraint(equalToConstant: 56),
            thumb.heightAnchor.constraint(equalToConstant: 56),
            text.leadingAnchor.constraint(equalTo: thumb.trailingAnchor, constant: 12),
            text.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -8),
            text.centerYAnchor.constraint(equalTo: contentView.centerYAnchor)
        ])
    }

    required init?(coder: NSCoder) {
        return nil
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        imageTask?.cancel()
        imageTask = nil
        imageURL = nil
        thumb.image = nil
        titleLabel.text = nil
        detailLabel.text = nil
    }

    func configure(title: String, detail: String, imageURL: URL?, server: URL, symbol: String) {
        titleLabel.text = title
        detailLabel.text = detail
        self.imageURL = imageURL
        thumb.image = UIImage(systemName: symbol)
        thumb.tintColor = .tertiaryLabel
        thumb.contentMode = .center
        guard let imageURL else { return }
        imageTask = StashImageLoader.shared.load(imageURL, server: server) { [weak self] image in
            guard let self, self.imageURL == imageURL else { return }
            if let image {
                self.thumb.contentMode = .scaleAspectFill
                self.thumb.image = image
            }
        }
    }
}
