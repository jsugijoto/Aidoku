//
//  TranslationOverlayController.swift
//  Aidoku
//
//  Translated text pills over a reader page image. No controls here:
//  translation actions live in the reader navbar menu (tap to show the
//  bars), so nothing floats over pages while scrolling. Used by both
//  the paged reader and the webtoon reader.
//

import UIKit

@MainActor
final class TranslationOverlayController: NSObject {
    /// The image view the overlay sits on. Pills are positioned in its bounds.
    weak var imageView: UIView? {
        didSet { attach() }
    }
    /// For presenting error alerts.
    weak var presenter: UIViewController?

    private var image: UIImage?
    private var pageIdentity: String?
    private var blocks: [TranslatedTextBlock] = []
    private var showingTranslation = false
    private var task: Task<Void, Never>?

    private lazy var containerView = UIView()
    // only visible while a page translation is running
    private lazy var translatingPill = UIView()
    private lazy var spinner = UIActivityIndicatorView(style: .medium)
    private lazy var translatingLabel = UILabel()
    private var didConfigureViews = false

    // nonisolated so reader nodes can create this off the main actor;
    // views are configured lazily on first attach
    nonisolated override init() {
        super.init()
    }

    private func configureViewsIfNeeded() {
        guard !didConfigureViews else { return }
        didConfigureViews = true
        containerView.backgroundColor = .clear
        // pills are display-only; never block scrolling or reader tap zones
        containerView.isUserInteractionEnabled = false

        translatingPill.backgroundColor = UIColor.black.withAlphaComponent(0.65)
        translatingPill.layer.cornerRadius = 20
        translatingPill.isUserInteractionEnabled = false
        translatingPill.isHidden = true
        spinner.color = .white
        spinner.hidesWhenStopped = true
        translatingLabel.text = "Translating\u{2026}"
        translatingLabel.textColor = .white
        translatingLabel.font = .systemFont(ofSize: 14, weight: .medium)
        translatingPill.addSubview(spinner)
        translatingPill.addSubview(translatingLabel)

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(translatePageRequested(_:)),
            name: .translatePageRequested,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(chapterPageFinished(_:)),
            name: .chapterTranslationPageFinished,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(translationDisplayChanged),
            name: .translationDisplayChanged,
            object: nil
        )
    }

    private func attach() {
        configureViewsIfNeeded()
        containerView.removeFromSuperview()
        translatingPill.removeFromSuperview()
        guard let imageView else { return }
        containerView.frame = imageView.bounds
        containerView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        imageView.addSubview(containerView)
        imageView.addSubview(translatingPill)
        imageView.bringSubviewToFront(translatingPill)
        layoutTranslatingPill()
        updateVisibility()
    }

    private func layoutTranslatingPill() {
        guard let imageView, imageView.bounds.width > 0, imageView.bounds.height > 0 else { return }
        let labelSize = translatingLabel.intrinsicContentSize
        let width = labelSize.width + 56
        let height: CGFloat = 40
        // bottom-center, clear of the reader bottom bar; only shown
        // while translating, never as standing chrome
        translatingPill.frame = CGRect(
            x: (imageView.bounds.width - width) / 2,
            y: imageView.bounds.height - height - 28,
            width: width,
            height: height
        )
        translatingPill.autoresizingMask = [.flexibleLeftMargin, .flexibleRightMargin, .flexibleTopMargin]
        spinner.frame = CGRect(x: 14, y: (height - 20) / 2, width: 20, height: 20)
        translatingLabel.frame = CGRect(
            x: 42,
            y: (height - labelSize.height) / 2,
            width: labelSize.width,
            height: labelSize.height
        )
    }

    /// Call when a page image is displayed. Resets state for the new page.
    func setPage(image: UIImage?, pageIdentity: String?) {
        task?.cancel()
        task = nil
        self.image = image
        self.pageIdentity = pageIdentity
        blocks = []
        showingTranslation = false
        setTranslating(false)
        render()
        updateVisibility()

        guard image != nil, AppSettings.translation.enable.get() else { return }
        if let pageIdentity, let cached = PageTranslationCache.get(pageIdentity: pageIdentity) {
            // already translated: just show it, whatever the
            // auto-translate toggle says, unless translation is
            // toggled off chapter-wide from the navbar menu
            blocks = cached
            showingTranslation = ChapterTranslationDisplay.isShowing
            render()
            updateVisibility()
        } else if AppSettings.translation.autoTranslate.get(), ChapterTranslationDisplay.isShowing {
            translate()
        }
    }

    func clear() {
        task?.cancel()
        task = nil
        blocks = []
        showingTranslation = false
        image = nil
        pageIdentity = nil
        setTranslating(false)
        render()
        updateVisibility()
    }

    /// Re-render after the image view changes size.
    func layoutChanged() {
        layoutTranslatingPill()
        // dictionary overlay subviews can be added after us; stay on top
        if let imageView {
            imageView.bringSubviewToFront(containerView)
            imageView.bringSubviewToFront(translatingPill)
        }
        render()
    }

    private func updateVisibility() {
        let enabled = AppSettings.translation.enable.get() && image != nil
        containerView.isHidden = !enabled || !showingTranslation
    }

    /// Navbar menu asked to translate the current page; only the overlay
    /// showing that page acts on it.
    @objc private func translatePageRequested(_ notification: Notification) {
        guard
            let identity = notification.userInfo?["pageIdentity"] as? String,
            identity == pageIdentity,
            AppSettings.translation.enable.get()
        else { return }
        if !blocks.isEmpty {
            showingTranslation = true
            render()
            updateVisibility()
        } else if let pageIdentity, let cached = PageTranslationCache.get(pageIdentity: pageIdentity) {
            blocks = cached
            showingTranslation = true
            render()
            updateVisibility()
        } else {
            translate()
        }
    }

    @objc private func chapterPageFinished(_ notification: Notification) {
        // chapter translation just cached this page; show its pills
        guard
            blocks.isEmpty,
            let identity = notification.userInfo?["pageIdentity"] as? String,
            identity == pageIdentity,
            ChapterTranslationDisplay.isShowing,
            let cached = PageTranslationCache.get(pageIdentity: identity)
        else { return }
        blocks = cached
        showingTranslation = true
        render()
        updateVisibility()
    }

    @objc private func translationDisplayChanged() {
        if ChapterTranslationDisplay.isShowing {
            // chapter toggle on: show this page too, loading from cache
            // if it was translated while hidden
            if blocks.isEmpty, let pageIdentity,
               let cached = PageTranslationCache.get(pageIdentity: pageIdentity) {
                blocks = cached
            }
            showingTranslation = !blocks.isEmpty
        } else {
            showingTranslation = false
        }
        render()
        updateVisibility()
    }

    private func translate(allowExceedingQuota: Bool = false) {
        guard let image else {
            showError(PageTranslationError.noTextFound)
            return
        }
        guard task == nil else { return }
        setTranslating(true)
        task = Task { [weak self] in
            do {
                let result = try await PageTranslator.translate(
                    image: image,
                    allowExceedingQuota: allowExceedingQuota
                )
                guard let self, !Task.isCancelled else { return }
                guard !result.isEmpty else {
                    self.showError(PageTranslationError.noTextFound)
                    self.setTranslating(false)
                    self.task = nil
                    self.updateVisibility()
                    return
                }
                self.blocks = result
                self.showingTranslation = true
                if let pageIdentity = self.pageIdentity {
                    PageTranslationCache.set(result, pageIdentity: pageIdentity)
                }
                self.render()
            } catch let error as PageTranslationError {
                guard let self, !Task.isCancelled else { return }
                if case .wouldExceedQuota(let estimated) = error {
                    self.confirmExceedingQuota(estimatedCharacters: estimated)
                } else {
                    self.showError(error)
                }
            } catch {
                guard let self, !Task.isCancelled else { return }
                self.showError(error)
            }
            self?.setTranslating(false)
            self?.task = nil
            self?.updateVisibility()
        }
    }

    private func setTranslating(_ translating: Bool) {
        translatingPill.isHidden = !translating
        if translating {
            layoutTranslatingPill()
            if let imageView {
                imageView.bringSubviewToFront(translatingPill)
            }
            spinner.startAnimating()
        } else {
            spinner.stopAnimating()
        }
    }

    /// Default is cancel; billing past free quota needs explicit confirm.
    private func confirmExceedingQuota(estimatedCharacters: Int) {
        let alert = UIAlertController(
            title: "Exceed Free Quota?",
            message: AppSettings.translation.quotaWarningText(
                estimatedCharacters: estimatedCharacters
            ),
            preferredStyle: .alert
        )
        let cancel = UIAlertAction(title: "Cancel", style: .cancel)
        alert.addAction(cancel)
        alert.addAction(UIAlertAction(title: "Translate Anyway", style: .destructive) { [weak self] _ in
            self?.translate(allowExceedingQuota: true)
        })
        alert.preferredAction = cancel
        present(alert)
    }

    private func present(_ alert: UIAlertController) {
        var target = presenter
        if target?.view.window == nil {
            target = UIApplication.shared.firstKeyWindow?.rootViewController
        }
        while let presented = target?.presentedViewController {
            target = presented
        }
        target?.present(alert, animated: true)
    }

    private func showError(_ error: Error) {
        let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        let alert = UIAlertController(title: "Translation", message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        // presenter can be nil or off-screen (reader child VCs); present()
        // falls back to the topmost VC so errors are never silent
        present(alert)
    }

    // MARK: - Rendering

    private func render() {
        containerView.subviews.forEach { $0.removeFromSuperview() }
        guard showingTranslation, let imageView, let image else { return }
        let bounds = imageView.bounds
        guard bounds.width > 0, bounds.height > 0 else { return }

        // aspect-fit mapping of the image inside the image view
        let scale = min(bounds.width / image.size.width, bounds.height / image.size.height)
        let scaledWidth = image.size.width * scale
        let scaledHeight = image.size.height * scale
        let offsetX = (bounds.width - scaledWidth) / 2
        let offsetY = (bounds.height - scaledHeight) / 2

        for block in blocks {
            let rect = block.normalizedRect
            var frame = CGRect(
                x: offsetX + rect.origin.x * scaledWidth,
                y: offsetY + (1 - rect.origin.y - rect.height) * scaledHeight,
                width: rect.width * scaledWidth,
                height: rect.height * scaledHeight
            )
            // give the pill a little breathing room, translated text is usually longer
            frame = frame.insetBy(dx: -4, dy: -3)
            frame.size.width = max(frame.width, 44)
            frame.size.height = max(frame.height, 22)
            frame.origin.x = min(max(frame.origin.x, 2), max(bounds.width - frame.width - 2, 2))
            frame.origin.y = min(max(frame.origin.y, 2), max(bounds.height - frame.height - 2, 2))

            let label = PaddedLabel()
            label.text = block.translated
            label.numberOfLines = 0
            label.textAlignment = .center
            label.textColor = .black
            label.backgroundColor = UIColor.white.withAlphaComponent(0.94)
            label.layer.cornerRadius = 8
            label.layer.masksToBounds = true
            label.adjustsFontSizeToFitWidth = true
            label.minimumScaleFactor = 0.5
            label.font = .systemFont(ofSize: fontSize(for: frame, text: block.translated), weight: .medium)
            label.frame = frame
            label.isUserInteractionEnabled = false
            containerView.addSubview(label)
        }
    }

    private func fontSize(for frame: CGRect, text: String) -> CGFloat {
        // rough fit: bigger bubbles get bigger text, long text shrinks
        let base = min(max(frame.height / 2.2, 11), 20)
        if text.count > 80 {
            return max(base - 3, 10)
        }
        return base
    }
}

private final class PaddedLabel: UILabel {
    override func drawText(in rect: CGRect) {
        super.drawText(in: rect.insetBy(dx: 6, dy: 3))
    }
}
