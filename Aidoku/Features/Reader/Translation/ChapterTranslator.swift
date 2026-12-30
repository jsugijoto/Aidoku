//
//  ChapterTranslator.swift
//  Aidoku
//
//  Translate every page in the open chapter, one at a time, reusing
//  the per-page cache so cached pages are instant and free.
//

import Nuke
import UIKit

extension Notification.Name {
    /// Posted when a chapter translation finishes a page; userInfo["pageIdentity"].
    static let chapterTranslationPageFinished = Notification.Name("ChapterTranslation.pageFinished")
    /// Posted by the reader navbar menu; userInfo["pageIdentity"].
    /// The overlay showing that page translates it.
    static let translatePageRequested = Notification.Name("ChapterTranslation.pageRequested")
    /// Posted when the navbar toggle shows/hides translation chapter-wide.
    static let translationDisplayChanged = Notification.Name("ChapterTranslation.displayChanged")
}

/// Whether translated pills are shown for the open chapter. Toggled from
/// the reader navbar; reset to shown for each new chapter. Session-only,
/// not a setting: cached pages auto-show unless toggled off here.
@MainActor
enum ChapterTranslationDisplay {
    static var isShowing = true

    static func setShowing(_ showing: Bool) {
        isShowing = showing
        NotificationCenter.default.post(name: .translationDisplayChanged, object: nil)
    }
}

@MainActor
final class ChapterTranslationController: NSObject {
    struct Summary {
        var translated = 0
        var cached = 0
        var skipped = 0
        var failed = 0
        var cancelled = false
        var fatalMessage: String?
    }

    private(set) var isRunning = false
    private var task: Task<Void, Never>?

    // progress pill, added to the reader view while running
    private let pill = UIView()
    private let label = UILabel()
    private let progress = UIProgressView(progressViewStyle: .default)
    private let cancelButton = UIButton(type: .system)
    private var pillConfigured = false

    /// Rough characters per page, only for the large-chapter confirm estimate.
    static let estimatedCharactersPerPage = 500
    static let confirmThreshold = 50

    static func pageIdentity(for page: Page) -> String {
        page.imageURL ?? String(page.hashValue)
    }

    static func translatablePages(_ pages: [Page]) -> [Page] {
        pages.filter { $0.type == .imagePage && !$0.isTextPage }
    }

    static func uncachedCount(_ pages: [Page]) -> Int {
        translatablePages(pages).filter {
            PageTranslationCache.get(pageIdentity: pageIdentity(for: $0)) == nil
        }.count
    }

    /// Start translating. Confirms first when there are many uncached pages,
    /// unless `confirmLarge` is false (auto-translate on open).
    func start(
        pages: [Page],
        sourceKey: String?,
        presenter: UIViewController,
        confirmLarge: Bool = true
    ) {
        guard !isRunning else { return }
        let targets = Self.translatablePages(pages)
        guard !targets.isEmpty else {
            showAlert(presenter, message: "No image pages to translate in this chapter.")
            return
        }
        guard AppSettings.translation.hasAPIKey else {
            showAlert(presenter, message: PageTranslationError.noAPIKey.errorDescription ?? "")
            return
        }
        let uncached = Self.uncachedCount(targets)
        if uncached == 0 {
            showAlert(
                presenter,
                message: "Every page in this chapter is already translated (cached).\n\n"
                    + AppSettings.translation.quotaSummaryText
            )
            return
        }
        let estimateCharacters = uncached * Self.estimatedCharactersPerPage
        let settings = AppSettings.translation
        if settings.warnBeforeExceedingQuota.get(),
           settings.wouldExceedQuota(estimatedCharacters: estimateCharacters) {
            // hard guard before starting; default cancel, never auto-bill
            let alert = UIAlertController(
                title: "Exceed Free Quota?",
                message: "Translating this chapter needs roughly "
                    + "~\(estimateCharacters.formatted()) characters.\n\n"
                    + settings.quotaWarningText(estimatedCharacters: estimateCharacters),
                preferredStyle: .alert
            )
            let cancel = UIAlertAction(title: "Cancel", style: .cancel)
            alert.addAction(cancel)
            alert.addAction(UIAlertAction(title: "Translate Anyway", style: .destructive) { [weak self] _ in
                self?.run(
                    pages: targets,
                    sourceKey: sourceKey,
                    presenter: presenter,
                    allowExceedingQuota: true
                )
            })
            alert.preferredAction = cancel
            presenter.present(alert, animated: true)
        } else if confirmLarge, uncached > Self.confirmThreshold {
            let estimate = (uncached * Self.estimatedCharactersPerPage).formatted()
            let alert = UIAlertController(
                title: "Translate Chapter?",
                message: "\(targets.count) pages, \(uncached) not cached yet. "
                    + "Rough estimate up to ~\(estimate) characters of quota. "
                    + "Cached pages are free and instant.\n\n"
                    + AppSettings.translation.quotaSummaryText,
                preferredStyle: .alert
            )
            alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
            alert.addAction(UIAlertAction(title: "Translate", style: .default) { [weak self] _ in
                self?.run(pages: targets, sourceKey: sourceKey, presenter: presenter)
            })
            presenter.present(alert, animated: true)
        } else {
            run(pages: targets, sourceKey: sourceKey, presenter: presenter)
        }
    }

    func cancel() {
        task?.cancel()
    }

    private func run(
        pages: [Page],
        sourceKey: String?,
        presenter: UIViewController,
        allowExceedingQuota: Bool = false
    ) {
        isRunning = true
        let usageAtStart = AppSettings.translation.charactersUsedForQuota
        showPill(in: presenter.view, total: pages.count)
        task = Task { [weak self] in
            var summary = Summary()
            for (index, page) in pages.enumerated() {
                guard let self else { return }
                if Task.isCancelled {
                    summary.cancelled = true
                    break
                }
                self.updatePill(done: index, total: pages.count)
                let identity = Self.pageIdentity(for: page)
                if PageTranslationCache.get(pageIdentity: identity) != nil {
                    summary.cached += 1
                    continue
                }
                do {
                    guard let image = try await Self.loadImage(page: page, sourceKey: sourceKey) else {
                        summary.skipped += 1
                        continue
                    }
                    if Task.isCancelled {
                        summary.cancelled = true
                        break
                    }
                    let blocks = try await PageTranslator.translate(
                        image: image,
                        allowExceedingQuota: allowExceedingQuota
                    )
                    PageTranslationCache.set(blocks, pageIdentity: identity)
                    summary.translated += 1
                    NotificationCenter.default.post(
                        name: .chapterTranslationPageFinished,
                        object: nil,
                        userInfo: ["pageIdentity": identity]
                    )
                } catch PageTranslationError.noTextFound {
                    summary.skipped += 1
                } catch let error as PageTranslationError {
                    switch error {
                        case .noAPIKey, .invalidAPIKey, .quotaExceeded, .wouldExceedQuota:
                            // wouldExceedQuota: pause at the free-quota boundary
                            // instead of silently billing the rest of the chapter
                            // no point hammering the rest of the chapter
                            summary.failed += 1
                            summary.fatalMessage = error.errorDescription
                        default:
                            summary.failed += 1
                    }
                    if summary.fatalMessage != nil { break }
                } catch {
                    if Task.isCancelled {
                        summary.cancelled = true
                        break
                    }
                    summary.failed += 1
                }
            }
            guard let self else { return }
            self.isRunning = false
            self.task = nil
            self.hidePill()
            // reader already closed (cancel on close): don't pop an alert over the library
            if summary.cancelled, presenter.view.window == nil { return }
            self.showSummary(
                summary,
                total: pages.count,
                charactersUsed: max(0, AppSettings.translation.charactersUsedForQuota - usageAtStart),
                presenter: presenter
            )
        }
    }

    /// Load a page image through the same Nuke pipeline the reader uses,
    /// so already-displayed/prefetched pages come from cache.
    private static func loadImage(page: Page, sourceKey: String?) async throws -> UIImage? {
        if let image = page.image {
            return image
        }
        if let urlString = page.imageURL, let url = URL(string: urlString), page.zipURL == nil {
            let request = await ReaderPageView.imageRequest(
                url: url,
                context: page.context,
                sourceKey: sourceKey ?? page.sourceId
            )
            return try await ImagePipeline.shared.image(for: request)
        }
        if let base64 = page.base64, let data = Data(base64Encoded: base64) {
            return UIImage(data: data)
        }
        // zip-archived pages need the reader's temporary store; skip them
        return nil
    }

    // MARK: - Progress pill

    private func showPill(in view: UIView, total: Int) {
        if !pillConfigured {
            pillConfigured = true
            pill.backgroundColor = UIColor.black.withAlphaComponent(0.75)
            pill.layer.cornerRadius = 18
            pill.translatesAutoresizingMaskIntoConstraints = false

            label.textColor = .white
            label.font = .systemFont(ofSize: 13, weight: .medium)
            label.translatesAutoresizingMaskIntoConstraints = false

            progress.progressTintColor = .white
            progress.trackTintColor = UIColor.white.withAlphaComponent(0.3)
            progress.translatesAutoresizingMaskIntoConstraints = false

            cancelButton.setImage(UIImage(systemName: "xmark.circle.fill"), for: .normal)
            cancelButton.tintColor = .white
            cancelButton.accessibilityLabel = "Cancel chapter translation"
            cancelButton.translatesAutoresizingMaskIntoConstraints = false
            cancelButton.addTarget(self, action: #selector(cancelTapped), for: .touchUpInside)

            pill.addSubview(label)
            pill.addSubview(progress)
            pill.addSubview(cancelButton)
            NSLayoutConstraint.activate([
                label.topAnchor.constraint(equalTo: pill.topAnchor, constant: 8),
                label.leadingAnchor.constraint(equalTo: pill.leadingAnchor, constant: 14),
                cancelButton.centerYAnchor.constraint(equalTo: label.centerYAnchor),
                cancelButton.leadingAnchor.constraint(equalTo: label.trailingAnchor, constant: 10),
                cancelButton.trailingAnchor.constraint(equalTo: pill.trailingAnchor, constant: -10),
                cancelButton.widthAnchor.constraint(equalToConstant: 28),
                cancelButton.heightAnchor.constraint(equalToConstant: 28),
                progress.topAnchor.constraint(equalTo: label.bottomAnchor, constant: 6),
                progress.leadingAnchor.constraint(equalTo: pill.leadingAnchor, constant: 14),
                progress.trailingAnchor.constraint(equalTo: pill.trailingAnchor, constant: -14),
                progress.bottomAnchor.constraint(equalTo: pill.bottomAnchor, constant: -10),
                pill.widthAnchor.constraint(greaterThanOrEqualToConstant: 200)
            ])
        }
        pill.removeFromSuperview()
        view.addSubview(pill)
        NSLayoutConstraint.activate([
            pill.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            pill.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -64)
        ])
        pill.isHidden = false
        updatePill(done: 0, total: total)
    }

    private func updatePill(done: Int, total: Int) {
        label.text = "Translating chapter \(done)/\(total)"
        progress.progress = total > 0 ? Float(done) / Float(total) : 0
    }

    private func hidePill() {
        pill.isHidden = true
        pill.removeFromSuperview()
    }

    @objc private func cancelTapped() {
        cancel()
    }

    // MARK: - Alerts

    private func showSummary(
        _ summary: Summary,
        total: Int,
        charactersUsed: Int,
        presenter: UIViewController
    ) {
        var parts = ["\(summary.translated) translated"]
        if summary.cached > 0 { parts.append("\(summary.cached) already cached") }
        if summary.skipped > 0 { parts.append("\(summary.skipped) skipped (no text)") }
        if summary.failed > 0 { parts.append("\(summary.failed) failed") }
        var message = parts.joined(separator: ", ") + " of \(total) pages."
        if summary.cancelled {
            message = "Cancelled. " + message
        }
        if let fatalMessage = summary.fatalMessage {
            message += "\n" + fatalMessage
        }
        message += "\n\nUsed about \(charactersUsed.formatted()) characters. "
            + AppSettings.translation.quotaSummaryText
        showAlert(presenter, message: message)
    }

    private func showAlert(_ presenter: UIViewController, message: String) {
        var target: UIViewController? = presenter
        if target?.view.window == nil {
            target = UIApplication.shared.firstKeyWindow?.rootViewController
        }
        while let presented = target?.presentedViewController {
            target = presented
        }
        let alert = UIAlertController(title: "Translate Chapter", message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        target?.present(alert, animated: true)
    }
}
