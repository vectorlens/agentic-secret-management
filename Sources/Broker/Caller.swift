import Foundation
import Security

/// Who a call comes from. Everything but the process is a label for the person, not a basis for a rule.
public struct Caller: Codable, Equatable {
    public var agent: String
    public var process: ProcessName
    /// The conversation's title, or the process number when it is not known.
    public var title: String
    public var project: String?
    /// Opens the conversation in the agent's app.
    public var link: String?
    /// The last thing the person wrote there.
    public var task: String?
    /// How the agent described the command it is running.
    public var step: String?

    public init(agent: String, process: ProcessName, title: String, project: String? = nil, link: String? = nil, task: String? = nil, step: String? = nil) {
        (self.agent, self.process, self.title, self.project) = (agent, process, title, project)
        (self.link, self.task, self.step) = (link, task, step)
    }
}

/// An agent program, recognised by who signed it.
public struct Agent {
    public var name: String
    var recognises: (pid_t) -> Bool
    /// Adds what the agent's own files say about the conversation.
    var describe: (inout Caller) -> Void = { _ in }
    /// Files the agent reads a command's output from.
    var isTranscript: (String) -> Bool = { _ in false }

    public init(name: String, recognises: @escaping (pid_t) -> Bool) { (self.name, self.recognises) = (name, recognises) }

    /// `team` is the developer team in the program's Apple signature.
    public init(name: String, team: String) {
        var requirement: SecRequirement?
        let text = "anchor apple generic and certificate leaf[subject.OU] = \"\(team)\""
        SecRequirementCreateWithString(text as CFString, [], &requirement)
        self.init(name: name) { pid in
            var code: SecCode?
            guard let requirement, SecCodeCopyGuestWithAttributes(nil, [kSecGuestAttributePid: pid] as CFDictionary, [], &code) == errSecSuccess, let code
            else { return false }
            return SecCodeCheckValidity(code, [], requirement) == errSecSuccess
        }
    }

    public static let known = [claude, Agent(name: "Codex", team: "2DC432GLL2")]
}

/// Finds the agent above a process.
public struct Recogniser {
    private let agents: [Agent]
    private let home: String

    public init(agents: [Agent] = Agent.known, home: String = NSHomeDirectory()) { (self.agents, self.home) = (agents, home) }

    func caller(above start: pid_t) -> (caller: Caller, agent: Agent)? {
        var pid = start
        while pid > 1, let info = information(pid) {
            if let agent = agents.first(where: { $0.recognises(pid) }), let process = ProcessName(pid) {
                let folder = repository(ofFolder: workingFolder(pid) ?? "/")
                var caller = Caller(agent: agent.name, process: process, title: "\(agent.name) (\(pid))", project: project(ofFolder: folder, home: home))
                agent.describe(&caller)
                return (caller, agent)
            }
            pid = pid_t(info.pbi_ppid)
        }
        return nil
    }
}

extension Agent {
    /// Whether what the process writes to standard output lands in the conversation.
    func hears(_ client: pid_t, agentProcess: pid_t) -> Bool {
        switch Destination(1, of: client) {
        case .file(let path): isTranscript(path)
        case .terminal: true
        case .channel(let end): holds(end, agentProcess)
        case .other: false
        }
    }
}

/// Follows a git worktree back to the repository it belongs to, so that a task's own folder counts as the project.
func repository(ofFolder folder: String) -> String {
    var path = URL(fileURLWithPath: folder)
    while path.path != "/" {
        if let link = try? String(contentsOf: path.appending(path: ".git"), encoding: .utf8),
            let match = link.firstMatch(of: /gitdir: (.+)\/\.git\/worktrees\//)
        {
            return String(match.1)
        }
        path.deleteLastPathComponent()
    }
    return folder
}

/// The folder's name, or nil for the home folder and the places apps keep their own files, which many tasks share.
func project(ofFolder folder: String, home: String) -> String? {
    guard folder != home, folder != "/", !folder.hasPrefix("/private/"), !folder.hasPrefix(home + "/Library/"), !folder.hasPrefix(home + "/.") else { return nil }
    return line((folder as NSString).lastPathComponent, limit: 60)
}
