import Foundation
import Shared

/// What agents see of the tools. None of them ever returns a secret: those reach programs only through `run`.
enum Tools {
    static let instructions = """
        \(Product.name) is how you use the person's 1Password without seeing a secret: passwords, API keys and tokens for your commands, \
        sign-ins and new accounts in their Chrome, and new keys saved straight into 1Password. Use it first whenever a task needs any of these.
        For a command, find the items, ask for access to all of them at once, then run:
        \(command) run --secret NAME=op://vault/item/field -- <command>
        The secret is in the variable NAME for that command and hidden in its output.
        On a website, login signs in, confirm_identity answers a site that asks again for the two-factor code or the password, create_account registers, save_secret creates an API key and saves it, and enable_two_factor turns on \
        two-factor codes. They work in a window of the person's Chrome that you cannot see, and your own tabs in that profile are signed in afterwards.
        change_item corrects what is not secret in an item, such as a username or a website.
        The person approves on this Mac. If they refuse, talk to them instead of trying another way.
        """

    static let list: JSON = [
        [
            "name": "search_items", "title": "Search 1Password items",
            "description": "Find items by title, vault, website or tag. Every word must match. Returns names and references, never secrets.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "query": ["type": "string", "description": "One or more words, e.g. \"stripe test\""],
                    "vault": ["type": "string", "description": "Only this vault, by name or ID"],
                ],
                "required": ["query"], "additionalProperties": false,
            ],
            "annotations": ["readOnlyHint": true, "openWorldHint": false],
        ],
        [
            "name": "show_item", "title": "Show an item without its secrets",
            "description": "List an item's fields with their references, without values.",
            "inputSchema": ["type": "object", "properties": ["item": item], "required": ["item"], "additionalProperties": false],
            "annotations": ["readOnlyHint": true, "openWorldHint": false],
        ],
        [
            "name": "request_access", "title": "Ask to use items",
            "description": """
                Ask the person to let your commands use these items. Opens an approval window on their Mac and waits for up to two minutes. \
                Returns each item's fields and the command that uses them. Name every item the task needs, and only those.
                """,
            "inputSchema": [
                "type": "object",
                "properties": [
                    "items": ["type": "array", "items": item, "minItems": 1, "maxItems": 12],
                    "reason": ["type": "string", "description": "What you will use them for, in one short sentence in the person's language. They see it in the window."],
                ],
                "required": ["items", "reason"], "additionalProperties": false,
            ],
            "annotations": ["readOnlyHint": false, "destructiveHint": false, "idempotentHint": true, "openWorldHint": false],
        ],
        [
            "name": "change_item", "title": "Change an item",
            "description": """
                Change what is not secret in a 1Password item: plain text fields such as the username, the title, or one more website. The person sees \
                the old and the new values and approves. Never for passwords or keys: save_secret saves those.
                """,
            "inputSchema": [
                "type": "object",
                "properties": [
                    "item": item,
                    "fields": [
                        "type": "array", "maxItems": 5, "description": "Fields to set; a missing one is created as plain text",
                        "items": [
                            "type": "object",
                            "properties": ["field": one("Its name as show_item lists it, or the ID at the end of its reference", 200), "value": one(nil, 200)],
                            "required": ["field", "value"], "additionalProperties": false,
                        ],
                    ],
                    "title": one("New title", 200),
                    "add_website": one("https address of a site to add, so that login can use this item there. Only an address you know belongs to the service.", 2000),
                    "reason": one("Why, in one short sentence in the person's language. They see it in the window.", 200),
                ],
                "required": ["item", "reason"], "additionalProperties": false,
            ],
            "annotations": ["readOnlyHint": false, "destructiveHint": true, "idempotentHint": true, "openWorldHint": false],
        ],
        site(
            "login", "Sign in to a website",
            """
            Sign the person's Chrome in to a website with a login from 1Password. They approve on this Mac and the form is filled in a separate \
            window you cannot see. You get a status, never the password.
            """, ["account": account]),
        site(
            "confirm_identity", "Confirm on a website that it is the person",
            """
            For a page that asks an account that is already signed in to confirm who is there, with a two-factor code or the password, for example \
            GitHub's "Confirm access". Opens the url in its own window, types what the site asks for once and sends it. Afterwards load the page again \
            in your own tab. Say in the reason what is being confirmed. Use login when nobody is signed in.
            """, ["account": account]),
        site(
            "create_account", "Create an account on a website",
            """
            Register a new account. A password is generated and saved in 1Password, the form is filled in a separate window, and the person \
            accepts the terms and submits it. Use it only when the person asked for the account, with details they gave you.
            """,
            [
                "title": one("Name of the new 1Password item, e.g. the service's name", 100),
                "username": one("Email or username the account will sign in with", 200),
                "email": one("Only when the username is not the email", 200),
                "first_name": one(nil, 200), "last_name": one(nil, 200), "company": one(nil, 200), "phone": one(nil, 200),
            ], required: ["title", "username"]),
        site(
            "save_secret", "Create a key on a website and save it",
            """
            Generate an API key or token on a website and save it in 1Password without seeing it, instead of pressing the button that reveals it \
            yourself. Opens the url in its own window, presses the buttons you name and saves the new value. It cannot type, so the person completes \
            what is missing. The 1Password item must exist.
            """,
            [
                "clicks": several("Exact visible texts of what to press, in order: buttons, and entries of lists and menus after what opens them, e.g. [\"Create token\", \"30 days\", \"Never\", \"Confirm\"]", 1, 5),
                "prefix": one("How the key starts, if the documentation says so, e.g. ghp_", 20),
                "item": item,
                "field": one("Field to save it in; created when missing, overwritten when present", 100),
            ], required: ["clicks", "item", "field"]),
        site(
            "enable_two_factor", "Turn on two-factor codes",
            """
            Turn on sign-in with authenticator codes for an account whose login is in 1Password, instead of opening the QR code or the recovery codes \
            in your own tab. Presses the buttons you name in its own window, saves the secret in 1Password, confirms it with the first code and saves \
            the recovery codes. Types the password once if the site asks for it again. First sign in and check in your own tab that this very account is active. Use it only when the person asked for it.
            """,
            [
                "account": account,
                "clicks": several(
                    "Exact visible texts of the buttons that lead to the QR code, on to the code field and to the recovery codes, in order.", 0, 5),
                "finish_clicks": several("Buttons to press once the recovery codes are saved, in order, e.g. [\"Download\", \"I have saved my codes\"]. A file that Download makes is deleted.", 0, 3),
            ], required: ["clicks"]),
        site(
            "save_recovery_codes", "Save recovery codes",
            """
            Save the recovery codes of an account that already has two-factor sign-in, without seeing them. Opens the page that shows them in its own \
            window, so do not open it in your tab. Sign in first.
            """,
            ["account": account, "clicks": several("Buttons to press before the codes show up. Generating new codes voids the old ones.", 0, 5)]),
        [
            "name": "confirm_account", "title": "Mark a new account as working",
            "description": "Mark the login of a create_account or login task as working in 1Password. Only after you saw in your own tab that the account is signed in.",
            "inputSchema": ["type": "object", "properties": ["task_id": ["type": "string"]], "required": ["task_id"], "additionalProperties": false],
            "annotations": ["readOnlyHint": false, "destructiveHint": false, "idempotentHint": true, "openWorldHint": false],
        ],
        [
            "name": "wait", "title": "Wait for a website task",
            "description": "Wait for a website task that is awaiting approval or in progress.",
            "inputSchema": ["type": "object", "properties": ["task_id": ["type": "string"]], "required": ["task_id"], "additionalProperties": false],
            "annotations": ["readOnlyHint": true, "openWorldHint": false],
        ],
    ]

    private static func site(_ name: String, _ title: String, _ description: String, _ more: [String: JSON], required: [JSON] = []) -> JSON {
        var properties = more
        properties["url"] = ["type": "string", "description": "https address of the page with the form or the buttons"]
        properties["reason"] = one("What it is needed for, in one short sentence in the person's language. They see it in the window.", 200)
        return [
            "name": .string(name), "title": .string(title), "description": .string(description),
            "inputSchema": ["type": "object", "properties": .object(properties), "required": .array(["url", "reason"] + required), "additionalProperties": false],
            "annotations": ["readOnlyHint": false, "destructiveHint": .bool(name != "login"), "idempotentHint": false, "openWorldHint": true],
        ]
    }

    private static let account = one("Username or 1Password title of the account to use. Give it whenever you know which one is meant.", 200)

    private static func one(_ description: String?, _ limit: Int) -> JSON {
        var schema: [String: JSON] = ["type": "string", "maxLength": .int(limit)]
        schema["description"] = description.map(JSON.string)
        return .object(schema)
    }

    private static func several(_ description: String, _ least: Int, _ most: Int) -> JSON {
        ["type": "array", "items": ["type": "string", "maxLength": 60], "minItems": .int(least), "maxItems": .int(most), "description": .string(description)]
    }

    /// What each status of a website task means for the agent.
    private static let nextStep = [
        "awaiting_approval": "The person has not answered the approval window yet. Call wait with this task_id.",
        "in_progress": "The window is still open and may need the person, for example for a code from an email or a CAPTCHA. Tell them, then call wait with this task_id.",
        "submitted": "The form was sent and the site moved on to this page. That does not prove anyone is signed in: reload your own tab and check. For a new account, call confirm_account once you saw that it works.",
        "nothing_to_confirm": "The page did not ask who is there. Load it again in your own tab. If it still asks there, pass the address of a page that asks as soon as it is opened.",
        "code_only": "This page asks a signed-in account to confirm who is there. Use confirm_identity with the same url.",
        "account_confirmed": "The login is no longer marked as unconfirmed in 1Password.",
        "rejected": "The site refused the saved login. Tell the person; do not retry.",
        "cancelled": "The person closed the window. Do not retry unless they ask.",
        "denied": "The person said no. Do not retry unless they ask.",
        "unanswered": "Nobody answered the approval window. Ask the person before trying again.",
        "timed_out": "Nobody finished the form in time. Ask the person whether to try again.",
        "site_mismatch": "The page is on another address than the approved or saved one. For a new key, pass the address of the page that creates it. For a new account, pass the address of the form itself. For an existing login, check that the address belongs to the service, then add it with change_item.",
        "no_login_saved": "No login is saved for exactly this address, or for the named account. Do not try another account. If the form is on another address of the same site, pass that one. If a login of this service exists without this address, add it with change_item. Otherwise tell the person.",
        "already_registered": "This account is already in 1Password. Use login.",
        "failed": "Tell the person what failed.",
        "saved": "The key is in 1Password under this reference. Use it with run; ask for access to the item first.",
        "two_factor_on": "1Password has the code and the site accepted it. Check in your own tab that two-factor sign-in shows as on. If recovery_codes is not_found, use save_recovery_codes with the page that shows them. If codes_file is left, ask the person to delete the file with the codes from Downloads.",
        "two_factor_unfinished": "1Password has a new code marked as unconfirmed, but the site was not seen to turn it on. Do not try again. If the window is still open, the person can finish there. Then check in your own tab and tell them.",
        "recovery_codes_saved": "The recovery codes are in the 1Password item, in a concealed field.",
        "not_saved": "A key or recovery codes may have been generated without being saved. Do not try again. Tell the person to look at the window that was left open.",
    ]

    private static let item: JSON = ["type": "string", "description": "op://vault/item, a title or an ID"]

    /// The full path, since the command is not on every shell's search path.
    private static let command = {
        let path = Bundle.main.executableURL?.resolvingSymlinksInPath().path ?? Product.command
        return path.wholeMatch(of: /[A-Za-z0-9_.\/-]+/) != nil ? path : "'" + path.replacing("'", with: "'\\''") + "'"
    }()

    /// Nil when there is no such tool. Throws `Failure` with words for the agent.
    static func run(_ name: String, _ arguments: JSON, _ call: Call) throws -> String? {
        switch name {
        case "search_items":
            let words = arguments["query"]?.string?.split(whereSeparator: \.isWhitespace).map(String.init) ?? []
            guard !words.isEmpty else { throw Failure(message: "query needs at least one word") }
            guard case .found(let found, let more, let unreadable) = try call.send(.search(words: words, vault: arguments["vault"]?.string))
            else { throw Failure.unexpected }
            if found.isEmpty { return nothingFound(unreadable) }
            return text(found) + (more > 0 ? "\(more) more; add a word or a vault\n" : "")

        case "show_item":
            guard let item = arguments["item"]?.string.flatMap(ItemQuery.init) else { throw Failure(message: "item needs op://vault/item, a title or an ID") }
            guard case .outline(let outline) = try call.send(.show(item)) else { throw Failure.unexpected }
            return text(outline)

        case "request_access":
            let named = arguments["items"]?.array ?? []
            let items = named.compactMap { $0.string.flatMap(ItemQuery.init) }
            guard !items.isEmpty, items.count == named.count else { throw Failure(message: "items needs a list of op://vault/item, titles or IDs") }
            guard case .granted(let what, let outlines) = try call.send(.access(items, reason: arguments["reason"]?.string)) else { throw Failure.unexpected }
            return "Allowed. \(what)\n\n" + outlines.map(text).joined(separator: "\n") + "\nUse a field in a command:\n\(command) run --secret NAME=<reference> -- <command>\n"

        case "change_item":
            guard let item = arguments["item"]?.string.flatMap(ItemQuery.init) else { throw Failure(message: "item needs op://vault/item, a title or an ID") }
            let named = arguments["fields"]?.array ?? []
            let fields = named.compactMap { field in field["field"]?.string.flatMap { name in field["value"]?.string.map { ItemChange.Field(label: name, value: $0) } } }
            guard fields.count == named.count, fields.count <= 5 else { throw Failure(message: "fields needs up to 5 objects with field and value") }
            let change = ItemChange(title: arguments["title"]?.string, website: arguments["add_website"]?.string, fields: fields)
            guard case .changed(let outline) = try call.send(.change(item, change, reason: arguments["reason"]?.string)) else { throw Failure.unexpected }
            return "Changed.\n\n" + text(outline)

        case "confirm_account", "wait":
            guard let task = arguments["task_id"]?.string else { throw Failure(message: "task_id is missing") }
            return try browse(name == "wait" ? .wait(task: task) : .confirmAccount(task: task), call)

        default:
            guard let request = try siteRequest(name, arguments) else { return nil }
            return try browse(request, call)
        }
    }

    private static func siteRequest(_ name: String, _ arguments: JSON) throws -> SiteRequest? {
        func needed(_ key: String) throws -> String {
            guard let value = arguments[key]?.string, !value.isEmpty else { throw Failure(message: "\(key) is missing") }
            return value
        }
        func list(_ key: String) -> [String] { arguments[key]?.array?.compactMap(\.string) ?? [] }
        func page() throws -> SitePage { SitePage(url: try needed("url"), reason: arguments["reason"]?.string ?? "") }
        let account = arguments["account"]?.string
        switch name {
        case "login": return .login(try page(), account: account)
        case "confirm_identity": return .confirmIdentity(try page(), account: account)
        case "create_account":
            let profile = SignupProfile(
                username: try needed("username"), email: arguments["email"]?.string, firstName: arguments["first_name"]?.string,
                lastName: arguments["last_name"]?.string, company: arguments["company"]?.string, phone: arguments["phone"]?.string)
            return .createAccount(try page(), title: try needed("title"), profile)
        case "save_secret":
            guard let item = ItemQuery(try needed("item")) else { throw Failure(message: "item needs op://vault/item, a title or an ID") }
            return .saveSecret(try page(), clicks: list("clicks"), prefix: arguments["prefix"]?.string, item: item, field: try needed("field"))
        case "enable_two_factor": return .enableTwoFactor(try page(), account: account, clicks: list("clicks"), finishClicks: list("finish_clicks"))
        case "save_recovery_codes": return .saveRecoveryCodes(try page(), account: account, clicks: list("clicks"))
        default: return nil
        }
    }

    private static func browse(_ request: SiteRequest, _ call: Call) throws -> String {
        guard case .task(let id, .object(var status)) = try call.send(.site(request)) else { throw Failure.unexpected }
        status["task_id"] = .string(id)
        status["next_step"] = (status["status"]?.string).flatMap { nextStep[$0] }.map(JSON.string)
        return json(status)
    }
}
