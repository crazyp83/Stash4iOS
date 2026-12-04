import UIKit

protocol StashBrowsing: AnyObject {
    func showWeb()
    func showScenes()
    func showPerformers()
    func openStashPath(_ path: String)
}

final class StashDetailViewController: UIViewController {
    enum Subject {
        case scene(StashScene, imageURL: URL?, server: URL)
        case performer(StashPerformer, imageURL: URL?, server: URL)

        var title: String {
            switch self {
            case .scene(let scene, _, _): return scene.displayTitle
            case .performer(let performer, _, _): return performer.displayTitle
            }
        }

        var detail: String {
            switch self {
            case .scene(let scene, _, _): return scene.subtitle
            case .performer(let performer, _, _): return performer.subtitle
            }
        }

        var imageURL: URL? {
            switch self {
            case .scene(_, let imageURL, _), .performer(_, let imageURL, _): return imageURL
            }
        }

        var server: URL {
            switch self {
            case .scene(_, _, let server), .performer(_, _, let server): return server
            }
        }

        var stashPath: String {
            switch self {
            case .scene(let scene, _, _):
                return "/scenes/\(scene.id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? scene.id)"
            case .performer(let performer, _, _):
                return "/performers/\(performer.id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? performer.id)"
            }
        }
    }

    weak var browsing: StashBrowsing?
    private let subject: Subject
    private let imageView = UIImageView()
    private var imageTask: URLSessionDataTask?

    init(subject: Subject) {
        self.subject = subject
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        return nil
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        navigationItem.leftBarButtonItem = UIBarButtonItem(barButtonSystemItem: .close, target: self, action: #selector(close))

        imageView.contentMode = .scaleAspectFit
        imageView.backgroundColor = .secondarySystemBackground
        imageView.layer.cornerRadius = 12
        imageView.clipsToBounds = true
        imageView.translatesAutoresizingMaskIntoConstraints = false

        let titleLabel = UILabel()
        titleLabel.text = subject.title
        titleLabel.font = .preferredFont(forTextStyle: .title2)
        titleLabel.numberOfLines = 0
        titleLabel.adjustsFontForContentSizeCategory = true

        let detailLabel = UILabel()
        detailLabel.text = subject.detail.isEmpty ? "No more details from Stash." : subject.detail
        detailLabel.font = .preferredFont(forTextStyle: .body)
        detailLabel.textColor = .secondaryLabel
        detailLabel.numberOfLines = 0
        detailLabel.adjustsFontForContentSizeCategory = true

        var buttonConfig = UIButton.Configuration.filled()
        buttonConfig.title = "Open in Stash"
        buttonConfig.cornerStyle = .medium
        let openButton = UIButton(configuration: buttonConfig)
        openButton.addTarget(self, action: #selector(openInStash), for: .touchUpInside)

        let stack = UIStackView(arrangedSubviews: [imageView, titleLabel, detailLabel, openButton])
        stack.axis = .vertical
        stack.spacing = 16
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)

        NSLayoutConstraint.activate([
            imageView.heightAnchor.constraint(equalToConstant: 220),
            stack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 20),
            stack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -20)
        ])

        if let imageURL = subject.imageURL {
            imageTask = StashImageLoader.shared.load(imageURL, server: subject.server) { [weak self] image in
                self?.imageView.image = image ?? UIImage(systemName: "photo")
            }
        } else {
            imageView.image = UIImage(systemName: "photo")
            imageView.tintColor = .tertiaryLabel
            imageView.contentMode = .center
        }
    }

    @objc private func close() {
        dismiss(animated: true)
    }

    @objc private func openInStash() {
        let path = subject.stashPath
        dismiss(animated: true) {
            self.browsing?.openStashPath(path)
        }
    }
}
