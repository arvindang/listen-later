import SwiftUI
import UIKit

final class ShareViewController: UIViewController {
    private let model = ShareModel()
    private var finished = false

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        let host = UIHostingController(rootView: ShareView(model: model))
        host.view.backgroundColor = .clear
        host.view.frame = view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        addChild(host)
        view.addSubview(host.view)
        host.didMove(toParent: self)

        model.onClose = { [weak self] in self?.finish() }
        model.start(extensionContext?.inputItems.compactMap { $0 as? NSExtensionItem } ?? [])
    }

    // Covers the sheet being swiped away.
    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        finish()
    }

    private func finish() {
        guard !finished else { return }
        finished = true
        let context = extensionContext
        Task { [model] in
            await model.settle()
            context?.completeRequest(returningItems: nil)
        }
    }
}
