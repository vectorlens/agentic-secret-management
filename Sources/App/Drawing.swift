import AppKit
import Broker

/// Sample approval windows as pictures, to check the layout in each language without clicking.
func drawWindows(into folder: String) {
    guard let process = ProcessName(getpid()) else { return }
    let caller = Caller(
        agent: "Claude", process: process, title: "Fix the checkout page", project: "shop-website",
        task: "the pay button does nothing on phones, find out why and fix it", step: "Run the payment tests against the sandbox")
    let vault = VaultName(id: "v1", name: "Development")
    let stripe = ItemName(id: "i1", title: "Stripe sandbox key", vault: vault)
    let registry = ItemName(id: "i2", title: "Package registry token", vault: VaultName(id: "v2", name: "Infrastructure"))
    var bare = caller
    (bare.project, bare.task, bare.step) = (nil, nil, nil)
    for (name, question) in [
        ("one", Question(caller: caller, action: .run, items: [stripe], program: "pytest")),
        ("several", Question(caller: caller, action: .access, items: [stripe, registry])),
        ("bare", Question(caller: bare, action: .read, items: [stripe])),
    ] {
        let window = ApprovalWindow.window(for: question).0
        window.layout()
        guard let view = window.window.contentView, let image = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { continue }
        view.cacheDisplay(in: view.bounds, to: image)
        try? image.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "\(folder)/\(name).png"))
    }
}
