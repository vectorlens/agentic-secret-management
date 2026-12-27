import AppKit
import Broker
import Combine
import Shared
import SwiftUI

/// The window that leads through setting up. While it is open, the app is in the Dock like any other.
final class SetupWindow: NSObject, NSWindowDelegate {
    private let window: NSWindow
    private let setup: Setup
    private let closed: () -> Void
    private var following: AnyCancellable?

    init(_ setup: Setup, closed: @escaping () -> Void) {
        (self.setup, self.closed) = (setup, closed)
        window = NSWindow(contentRect: .zero, styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView], backing: .buffered, defer: false)
        super.init()
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.title = t("Set up %@", Product.name)
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.contentViewController = NSHostingController(rootView: SetupView(setup: setup, finish: { [weak self] in
            setup.finish()
            self?.window.close()
        }))
        window.center()
        following = setup.$staysInFront.removeDuplicates().dropFirst().sink { [weak self] in self?.stand(inFront: $0) }
    }

    /// Out of the way at the bottom left: Chrome's switch for Developer mode is at the top right.
    private func stand(inFront: Bool) {
        window.level = inFront ? .floating : .normal
        guard let screen = window.screen?.visibleFrame else { return }
        if inFront { window.setFrameOrigin(NSPoint(x: screen.minX + 24, y: screen.minY + 24)) } else {
            window.center()
            if setup.hasChrome { NSApp.activate() }
        }
    }

    func show() {
        NSApp.setActivationPolicy(.regular)
        setup.watch()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    func windowWillClose(_ notification: Notification) {
        setup.stopWatching()
        NSApp.setActivationPolicy(.accessory)
        closed()
    }
}

struct SetupView: View {
    @ObservedObject var setup: Setup
    var finish: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 14) {
                Image(nsImage: NSWorkspace.shared.icon(forFile: Bundle.main.bundlePath)).resizable().frame(width: 56, height: 56)
                VStack(alignment: .leading, spacing: 3) {
                    Text(t("Set up %@", Product.name)).font(.title2.weight(.semibold))
                    Text(t("Agents use your passwords and keys. You approve, they never see them.")).foregroundStyle(.secondary)
                }
            }
            .padding(EdgeInsets(top: 34, leading: 28, bottom: 22, trailing: 28))
            ForEach(Setup.Step.allCases, id: \.self) { step in
                Divider()
                StepView(setup: setup, step: step, finish: finish)
            }
        }
        .frame(width: 560)
        .fixedSize(horizontal: false, vertical: true)
    }
}

private struct StepView: View {
    @ObservedObject var setup: Setup
    let step: Setup.Step
    var finish: () -> Void

    private var isOpen: Bool { setup.open == step }
    private var isDone: Bool { setup.isDone(step) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button { setup.opened = step } label: {
                HStack(spacing: 14) {
                    badge
                    Text(title).font(.headline).foregroundStyle(isOpen || isDone ? .primary : .secondary)
                    Spacer()
                    Text(summary).foregroundStyle(.secondary)
                }
                .padding(.horizontal, 28).padding(.vertical, 14)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if isOpen {
                VStack(alignment: .leading, spacing: 14) { content }
                    .padding(EdgeInsets(top: 2, leading: 68, bottom: 22, trailing: 28))
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private var badge: some View {
        ZStack {
            Circle().fill(isDone ? Color.green : isOpen ? Color.accentColor : Color.secondary.opacity(0.18))
            if isDone { Image(systemName: "checkmark").font(.system(size: 12, weight: .bold)).foregroundStyle(.white) } else {
                Text("\(step.rawValue + 1)").font(.system(size: 13, weight: .semibold)).foregroundStyle(isOpen ? Color.white : Color.secondary)
            }
        }
        .frame(width: 26, height: 26)
        .accessibilityLabel(isDone ? t("done") : t("step %d", step.rawValue + 1))
    }

    private var title: String {
        switch step {
        case .onePassword: t("Connect 1Password")
        case .agents: t("Connect your agents")
        case .chrome: t("Let agents sign in to websites")
        case .tryIt: t("Try it")
        }
    }

    private var summary: String {
        switch step {
        case .onePassword: isDone ? setup.accountName : ""
        case .agents: Integration.all.filter { setup.connected.contains($0.agent) }.map(\.title).joined(separator: ", ")
        case .chrome: isDone ? "Chrome" : setup.isChromeSkipped ? t("skipped") : t("optional")
        case .tryIt: ""
        }
    }

    @ViewBuilder private var content: some View {
        switch step {
        case .onePassword: onePassword
        case .agents: agents
        case .chrome: chrome
        case .tryIt: tryIt
        }
    }

    /// Only the first step to do has the main button.
    private var isCurrent: Bool { setup.current == step }

    @ViewBuilder private var onePassword: some View {
        Points([
            t("In 1Password, open **Settings > Developer** and turn on **Integrate with 1Password SDKs**."),
            t("Type your account’s name as shown at the top of 1Password’s sidebar."),
        ])
        HStack {
            TextField(t("Account name"), text: $setup.account).textFieldStyle(.roundedBorder).onSubmit(setup.connectAccount)
            Button(t("Open 1Password"), action: setup.openOnePassword)
        }
        HStack(spacing: 12) {
            MainButton(setup.hasAccount ? t("Change account") : t("Connect"), isMain: isCurrent, action: setup.connectAccount)
                .disabled(setup.isConnecting || setup.account.trimmingCharacters(in: .whitespaces).isEmpty)
            if setup.isConnecting { Waiting(t("Approve in 1Password’s window")) }
        }
        Problem(setup.accountProblem)
    }

    @ViewBuilder private var agents: some View {
        Text(t("Only the agents you connect here can ask for your passwords and keys. Every other program is turned away."))
            .fixedSize(horizontal: false, vertical: true)
        ForEach(Integration.all, id: \.agent) { integration in
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(integration.title).fontWeight(.medium)
                    Text(integration.place).font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                if setup.agentInProgress == integration.agent { Waiting(t("A few seconds")) }
                if setup.withoutTools.contains(integration.agent) {
                    Button(t("Add again")) { setup.connect(integration) }.disabled(setup.agentInProgress != nil)
                }
                if setup.connected.contains(integration.agent) {
                    Button(t("Disconnect")) { setup.disconnect(integration) }.disabled(setup.agentInProgress != nil)
                } else {
                    MainButton(t("Connect"), isMain: isCurrent && integration.agent == Integration.all[0].agent) { setup.connect(integration) }.disabled(setup.agentInProgress != nil)
                }
            }
            if integration.needsRestart, setup.connected.contains(integration.agent) {
                Text(t("If %@ is open, quit it and open it again once.", integration.title)).font(.callout).foregroundStyle(.secondary)
            }
            if setup.withoutTools.contains(integration.agent), setup.agentInProgress == nil {
                Problem(t("%@ may still ask, but its settings no longer have the tools.", integration.title))
            }
            if let problem = setup.agentProblem, problem.agent == integration.agent {
                Problem(problem.text)
                Link(t("Get %@", integration.title), destination: integration.website)
            }
        }
        if let checkers = Integration.checkers(of: setup.connected) {
            Toggle(isOn: $setup.checksRequests) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(t("Check every request with %@ first", checkers))
                    Text(t("A request that does not fit the task gets a yellow triangle. The model of the agent that asks gets the request’s details and your last message, never a secret."))
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        Text(t("New conversations will have it; ones that are open now will not. Disconnecting works at once."))
            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var chrome: some View {
        if setup.hasChrome {
            Text(t("The extension is connected. Keep Developer mode on in Chrome, or it turns off."))
        } else {
            Text(t("A Chrome extension fills in passwords in a window of its own. It also creates accounts and saves two-factor codes."))
            if setup.isChromeOpened {
                HStack(alignment: .top, spacing: 18) {
                    ExtensionIcon(folder: BrowserFiles.extensionFolder)
                    Points([
                        t("On the page that opened, turn on **Developer mode** in the top right corner."),
                        t("Drag this icon onto that page."),
                    ])
                }
                Text(t("If that does not work, click **Load unpacked** there and drop the icon into the window that opens.").markdown)
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 12) {
                    Waiting(t("Waiting for the extension"))
                    Spacer()
                    Button(t("Open again"), action: setup.openChrome)
                    Button(t("Show in Finder"), action: setup.showExtension)
                }
            } else {
                HStack(spacing: 12) {
                    MainButton(t("Add to Chrome"), isMain: isCurrent, action: setup.openChrome)
                    if !setup.isChromeSkipped { Button(t("Skip"), action: setup.skipChrome) }
                }
            }
        }
        Problem(setup.chromeProblem)
        if setup.hasChrome || setup.isChromeOpened {
            // Said rather than checked: macOS blocks a look at Chrome's settings and tells the person about it.
            Text(t("In Chrome’s menu, keep **View > Developer > Allow JavaScript from Apple Events** off, so that no other program can look into its pages.").markdown)
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder private var tryIt: some View {
        Text(t("Open a new conversation with your agent and ask for something that needs a key or a password. For example:"))
        Prompt(t("Which API keys do I have in 1Password? Show me the names."))
        Prompt(t("Run the tests here with the API key from my 1Password."))
        if setup.hasChrome { Prompt(t("Sign me in to GitHub in Chrome.")) }
        Toggle(t("Open %@ when this Mac starts", Product.name), isOn: $setup.opensAtLogin)
        HStack(spacing: 12) {
            MainButton(t("Done"), isMain: isCurrent, action: finish).disabled(!setup.hasAccount)
            Text(t("You will find it in the menu bar, under the key.")).foregroundStyle(.secondary)
        }
    }
}

private struct MainButton: View {
    let title: String
    let isMain: Bool
    let action: () -> Void
    init(_ title: String, isMain: Bool, action: @escaping () -> Void) { (self.title, self.isMain, self.action) = (title, isMain, action) }
    var body: some View {
        if isMain { Button(title, action: action).buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction).controlSize(.large) } else { Button(title, action: action).controlSize(.large) }
    }
}

private extension String {
    var markdown: AttributedString { (try? AttributedString(markdown: self)) ?? AttributedString(self) }
}

private struct Points: View {
    let texts: [String]
    init(_ texts: [String]) { self.texts = texts }
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(texts.enumerated()), id: \.offset) { index, text in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("\(index + 1).").foregroundStyle(.secondary).monospacedDigit()
                    Text(text.markdown).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}

private struct Waiting: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text(text).foregroundStyle(.secondary).fixedSize()
        }
    }
}

private struct Problem: View {
    let text: String?
    init(_ text: String?) { self.text = text }
    var body: some View {
        if let text { Label(text, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
    }
}

/// Something to paste into a conversation.
private struct Prompt: View {
    let text: String
    @State private var isCopied = false
    init(_ text: String) { self.text = text }
    var body: some View {
        HStack {
            Text(text).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            Spacer()
            Button(isCopied ? t("Copied") : t("Copy")) {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
                isCopied = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) { isCopied = false }
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.1)))
    }
}

/// The extension's folder, to be dropped on Chrome's page of extensions.
private struct ExtensionIcon: View {
    let folder: URL
    var body: some View {
        VStack(spacing: 6) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: Bundle.main.bundlePath)).resizable().frame(width: 52, height: 52)
            Text(t("Drag me")).font(.callout.weight(.medium))
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 1.5, dash: [5, 4])))
        .contentShape(Rectangle())
        .onDrag { NSItemProvider(object: folder as NSURL) }
        .accessibilityLabel(t("The extension’s folder, to drag onto Chrome’s page"))
    }
}
