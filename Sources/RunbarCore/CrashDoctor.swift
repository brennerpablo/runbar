import Foundation

/// A command that fixes what stopped a service, run in a folder before starting it again.
public struct Repair: Sendable, Equatable {
    /// What runs, in the service's login shell: `npm install`, `uv sync`, `npx prisma generate`.
    public var command: String
    /// Absolute folder it runs in.
    public var cwd: String
    /// The button in full: "Install and start".
    public var label: String
    /// The button where there's little room: "Install".
    public var short: String
    /// What the row says while it runs: "Installing".
    public var doing: String

    public init(command: String, cwd: String, label: String, short: String, doing: String) {
        self.command = command
        self.cwd = cwd
        self.label = label
        self.short = short
        self.doing = doing
    }
}

/// Why a service's command ended on its own, read from what it printed since it started, and the command
/// that fixes it when there is one.
public struct CrashDiagnosis: Sendable, Equatable {
    public enum Kind: String, Sendable {
        /// `node_modules` is missing, or a package in it.
        case dependencies
        /// The virtualenv the command runs from is missing, or was made with a Python that's gone.
        case venv
        /// A Python module, or the program the command runs, isn't installed in the venv.
        case pythonModule
        /// The Prisma client was never generated.
        case prisma
        /// Docker isn't running.
        case docker
        /// A port it binds was taken.
        case port
        /// `package.json` has no such script.
        case script
        /// The program isn't installed, isn't on the login shell's PATH, or isn't where the command says.
        case program
        /// The file the command runs isn't executable.
        case permission
    }

    public var kind: Kind
    /// A few words for the row: "node_modules is missing", "npm not found".
    public var reason: String
    /// What happened, in a sentence or two, and what to do when there's no fix to run.
    public var detail: String
    /// What `fix` does about it ("npm install brings it back."). Separate, so it can be swapped for "it
    /// didn't help" when it ran and the service crashed the same way.
    public var advice: String?
    /// The port the log says was taken (`port`).
    public var port: Int?
    public var fix: Repair?

    public init(kind: Kind, reason: String, detail: String, advice: String? = nil, port: Int? = nil, fix: Repair? = nil) {
        self.kind = kind
        self.reason = reason
        self.detail = detail
        self.advice = advice
        self.port = port
        self.fix = fix
    }

    /// What happened and what to do, for people.
    public var text: String { [detail, advice].compactMap { $0 }.joined(separator: " ") }

    /// The fix ran fine and the service crashed the same way: it isn't offered again.
    public mutating func fixDidNotHelp() {
        guard let command = fix?.command else { return }
        fix = nil
        advice = "Runbar ran \(command) and it still ends this way: the log has the details."
    }
}

/// Reads why a service crashed from its output and its folder: what's missing and what puts it back.
public enum CrashDoctor {
    /// - Parameters:
    ///   - lines: what the run printed (Runbar's own `── Runbar` lines are skipped).
    ///   - root: the project's folder, where a monorepo keeps its lockfile.
    ///   - shell: the shell that runs the commands, for advice about its PATH.
    public static func diagnose(_ lines: [String], exitCode: Int32?, service: ServiceConfig, root: String?,
                                shell: String = "/bin/zsh") -> CrashDiagnosis? {
        let doctor = Doctor(service: service, root: root, shell: shell)
        let output = lines.suffix(400).filter { !$0.hasPrefix("── Runbar") }
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        // The most telling first: without node_modules, npm also says the script failed.
        let checks: [(String) -> CrashDiagnosis?] = [
            doctor.prisma, doctor.badInterpreter, doctor.missingProgram, doctor.missingFile, doctor.permission,
            doctor.nodeModule, doctor.pythonModule, doctor.docker, doctor.portInUse, doctor.missingScript,
        ]
        for check in checks {
            for line in output {
                if let found = check(line) { return found }
            }
        }
        return nil
    }

    /// Programs a project doesn't install: one missing is about the Mac's PATH, not `node_modules`.
    static let systemTools: Set<String> = [
        "node", "npm", "npx", "pnpm", "pnpx", "yarn", "bun", "bunx", "corepack", "deno",
        "python", "python3", "pip", "pip3", "uv", "uvx", "poetry", "pipenv",
        "docker", "docker-compose", "podman", "colima", "java", "mvn", "gradle", "go", "cargo",
        "ruby", "bundle", "rails", "php", "composer", "dotnet", "gcloud", "aws", "kubectl", "psql",
        "cloud-sql-proxy", "cloud_sql_proxy", "redis-server", "postgres", "make", "git", "brew",
    ]

    /// Installed per user by a version manager, often loaded only in `~/.zshrc`.
    static let managedTools: Set<String> = [
        "node", "npm", "npx", "pnpm", "pnpx", "yarn", "corepack", "python", "python3", "pip", "pip3",
        "ruby", "bundle", "rails", "java", "go",
    ]

    static let lockfiles = ["pnpm-lock.yaml", "yarn.lock", "bun.lock", "bun.lockb", "package-lock.json"]
}

private struct Doctor {
    let service: ServiceConfig
    /// Both standardized, so one is found inside the other whatever the config wrote.
    let cwd: String
    let root: String?
    let shell: String

    init(service: ServiceConfig, root: String?, shell: String) {
        self.service = service
        self.cwd = DiskScanner.standard(service.cwd)
        self.root = root.map(DiskScanner.standard)
        self.shell = shell
    }

    private var fm: FileManager { .default }

    // MARK: - Checks, one line at a time

    func prisma(_ line: String) -> CrashDiagnosis? {
        let lower = line.lowercased()
        let notGenerated = (lower.contains("prisma generate") && (lower.contains("did not initialize") || lower.contains("please run")))
            || line.contains("Cannot find module '.prisma/client")
        guard notGenerated, let folder = nearest("package.json") else { return nil }
        let command = "\(ServiceFinder.exec(packageManager(folder))) prisma generate"
        return CrashDiagnosis(
            kind: .prisma, reason: "Prisma client not generated",
            detail: "The Prisma client hasn't been generated from schema.prisma.", advice: "\(command) makes it.",
            fix: Repair(command: command, cwd: folder, label: "Generate and start", short: "Generate", doing: "Generating"))
    }

    /// `zsh:1: /…/.venv/bin/uvicorn: bad interpreter: /opt/homebrew/…/python3.11: no such file or directory`
    func badInterpreter(_ line: String) -> CrashDiagnosis? {
        guard let m = Self.match(#"(\S+): bad interpreter: (\S+?):? no such file or directory"#, line, caseless: true)
                ?? Self.match(#"(\S+): (\S+): bad interpreter: No such file or directory"#, line, caseless: true) else { return nil }
        let script = m[0]
        let interpreter = m[1]
        guard let venv = venv(of: script) else {
            return CrashDiagnosis(kind: .program, reason: "\(name(script))'s interpreter is gone",
                                  detail: "\(script) starts with \(interpreter), which isn't there anymore.")
        }
        return venvSetUp(venv, binary: script, broken: interpreter)
    }

    /// `zsh:1: command not found: npm`, `sh: next: command not found`, `env: python: No such file or directory`.
    func missingProgram(_ line: String) -> CrashDiagnosis? {
        let program = Self.match(#"^(?:\S*/)?[\w.-]+(?::\d+)?: command not found: (\S+)$"#, line)?[0]
            ?? Self.match(#"^(?:\S*/)?(?:zsh|bash|sh)(?::\d+)?: (?:line \d+: )?(\S+): command not found$"#, line)?[0]
            ?? Self.match(#"^env: (\S+): No such file or directory$"#, line)?[0]
            ?? (line.contains("ERR_PNPM") ? Self.match(#"Command "(\S+)" not found"#, line)?[0] : nil)
        guard let program else { return nil }
        if program.contains("/") { return missingPath(program) }
        let reason = "\(program) not found"

        // A dependency's binary: npm puts node_modules/.bin on the PATH, so it's missing from there.
        if !CrashDoctor.systemTools.contains(program), let folder = nodeFolder(), !hasBin(program) {
            return nodeInstall(in: folder,
                               reason: hasNodeModules() ? "\(program) isn't installed" : "node_modules is missing",
                               detail: hasNodeModules()
                                   ? "\(program) isn't in node_modules/.bin: package.json likely changed since the last install."
                                   : "There's no node_modules in \(place(folder)), so \(program) isn't there to run.")
        }
        // A venv's program, run by name: the login shell doesn't activate venvs.
        for venv in [".venv", "venv"] where fm.isExecutableFile(atPath: "\(cwd)/\(venv)/bin/\(program)") {
            return CrashDiagnosis(kind: .program, reason: reason,
                                  detail: "\(program) is in \(venv)/bin, but the login shell doesn't activate venvs: write \(venv)/bin/\(program) in the command.")
        }
        var detail = "\(program) isn't installed, or isn't on the PATH of the login shell Runbar runs commands in (\(shellName) -l reads \(profile), not \(rc))."
        if CrashDoctor.managedTools.contains(program) {
            detail += " If a version manager (nvm, fnm, asdf, pyenv…) sets it up in \(rc), set it up in \(profile) too."
        }
        return CrashDiagnosis(kind: .program, reason: reason, detail: detail)
    }

    /// `zsh:1: no such file or directory: .venv/bin/uvicorn`, `sh: ./node_modules/.bin/next: No such file or directory`.
    func missingFile(_ line: String) -> CrashDiagnosis? {
        guard let path = Self.match(#"^(?:\S*/)?(?:zsh|bash|sh)(?::\d+)?: no such file or directory: (\S+)$"#, line)?[0]
                ?? Self.match(#"^(?:\S*/)?(?:zsh|bash|sh)(?::\d+)?: (?:line \d+: )?(\S+): No such file or directory$"#, line)?[0]
        else { return nil }
        return missingPath(path)
    }

    /// `zsh:1: permission denied: ./start.sh`, `bash: ./start.sh: Permission denied`.
    func permission(_ line: String) -> CrashDiagnosis? {
        guard let path = Self.match(#"^(?:\S*/)?(?:zsh|bash|sh)(?::\d+)?: permission denied: (\S+)$"#, line)?[0]
                ?? Self.match(#"^(?:\S*/)?(?:zsh|bash|sh)(?::\d+)?: (?:line \d+: )?(\S+): Permission denied$"#, line)?[0]
        else { return nil }
        if path.contains("node_modules/"), let folder = nodeFolder() {
            return nodeInstall(in: folder, reason: "node_modules is broken",
                               detail: "\(path) can't be run: node_modules is likely half installed.")
        }
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: resolve(path), isDirectory: &isDir), !isDir.boolValue else { return nil }
        let command = "chmod +x \(DiskScanner.shellQuote(path))"
        return CrashDiagnosis(
            kind: .permission, reason: "\(name(path)) isn't executable",
            detail: "\(path) can't be run because it isn't marked executable.", advice: "\(command) makes it so.",
            fix: Repair(command: command, cwd: cwd, label: "Make it executable and start", short: "Fix", doing: "Fixing"))
    }

    /// `Error: Cannot find module 'zod'`, `Error [ERR_MODULE_NOT_FOUND]: Cannot find package 'zod' imported from …`.
    func nodeModule(_ line: String) -> CrashDiagnosis? {
        guard !line.contains("TS2307"),
              let spec = Self.match(#"Cannot find (?:module|package) '([^']+)'"#, line)?[0],
              let folder = nodeFolder() else { return nil }
        var package: String
        if spec.hasPrefix("/") {
            // A file inside node_modules; any other absolute path is the project's own (a build not made yet).
            guard let r = spec.range(of: "/node_modules/", options: .backwards) else { return nil }
            package = String(spec[r.upperBound...])
        } else {
            package = spec
        }
        let parts = package.split(separator: "/").map(String.init)
        package = parts.first?.hasPrefix("@") == true ? parts.prefix(2).joined(separator: "/") : (parts.first ?? "")
        guard Self.match(#"^(@[A-Za-z0-9][\w.-]*/)?[A-Za-z0-9][\w.-]*$"#, package) != nil, !package.hasPrefix("node:") else { return nil }

        guard hasNodeModules() else {
            return nodeInstall(in: folder, reason: "node_modules is missing",
                               detail: "There's no node_modules in \(place(folder)), so \(package) isn't there.")
        }
        let installed = folders.contains { fm.fileExists(atPath: "\($0)/node_modules/\(package)/package.json") }
        if installed {
            return nodeInstall(in: folder, reason: "node_modules is incomplete",
                               detail: "\(package) is in node_modules but \(spec) isn't: the install is likely half done or out of date.")
        }
        guard declaredPackages().contains(package) else {
            let add = "\(packageManager(folder) == "npm" ? "npm install" : "\(packageManager(folder)) add") \(package)"
            return CrashDiagnosis(kind: .dependencies, reason: "\(package) isn't installed",
                                  detail: "The code imports \(package), and package.json doesn't list it. Add it with \(add), then start.")
        }
        return nodeInstall(in: folder, reason: "\(package) isn't installed",
                           detail: "\(package) is in package.json but not in node_modules: package.json likely changed since the last install.")
    }

    /// `ModuleNotFoundError: No module named 'httpx'`.
    func pythonModule(_ line: String) -> CrashDiagnosis? {
        guard let full = Self.match(#"ModuleNotFoundError: No module named '([^']+)'"#, line)?[0] else { return nil }
        let module = String(full.split(separator: ".").first ?? "")
        // One of the project's own modules: the import path is wrong, not the install.
        guard !module.isEmpty, !fm.fileExists(atPath: "\(cwd)/\(module)"), !fm.fileExists(atPath: "\(cwd)/\(module).py") else { return nil }
        let reason = "\(module) isn't installed"
        let words = service.command.split(whereSeparator: \.isWhitespace).map(String.init)
        if words.first == "uv", words.dropFirst().first == "run" {
            return CrashDiagnosis(kind: .pythonModule, reason: reason, detail: "\(module) isn't installed in the project's environment.", advice: "uv sync installs what pyproject.toml lists.",
                                  fix: Repair(command: "uv sync", cwd: cwd, label: "Install and start", short: "Install", doing: "Installing"))
        }
        if words.first == "poetry", words.dropFirst().first == "run" {
            return CrashDiagnosis(kind: .pythonModule, reason: reason, detail: "\(module) isn't installed in the project's environment.", advice: "poetry install installs what pyproject.toml lists.",
                                  fix: Repair(command: "poetry install", cwd: cwd, label: "Install and start", short: "Install", doing: "Installing"))
        }
        if let binary = words.first(where: { $0.contains("/bin/") }), let venv = venv(of: binary) {
            return venvSetUp(venv, binary: binary, module: module)
        }
        let local = [".venv", "venv"].first { fm.fileExists(atPath: "\(cwd)/\($0)/pyvenv.cfg") }
        let detail = local.map {
            "\(module) isn't installed for the Python the command runs, which isn't \($0)'s: the login shell doesn't activate venvs. Write \($0)/bin/… in the command."
        } ?? "\(module) isn't installed for the Python the command runs. Make a .venv, install the project's requirements in it and write .venv/bin/… in the command."
        return CrashDiagnosis(kind: .pythonModule, reason: reason, detail: detail)
    }

    func docker(_ line: String) -> CrashDiagnosis? {
        let lower = line.lowercased()
        guard lower.contains("cannot connect to the docker daemon") || lower.contains("is the docker daemon running")
                || lower.contains("docker daemon is not running") else { return nil }
        let apps = [("OrbStack", "OrbStack.app"), ("Docker", "Docker.app")]
        let home = Paths.home
        if let app = apps.first(where: { a in ["/Applications", "\(home)/Applications"].contains { fm.fileExists(atPath: "\($0)/\(a.1)") } }) {
            return CrashDiagnosis(
                kind: .docker, reason: "Docker isn't running",
                detail: "Docker isn't running, so the containers can't start.", advice: "Runbar can open \(app.0) and start once Docker answers.",
                fix: Repair(command: "open -ga \(app.0) && until docker info >/dev/null 2>&1; do sleep 1; done", cwd: cwd,
                            label: "Open \(app.0) and start", short: "Open \(app.0)", doing: "Opening \(app.0)"))
        }
        if ["/opt/homebrew/bin/colima", "/usr/local/bin/colima"].contains(where: fm.isExecutableFile) {
            return CrashDiagnosis(
                kind: .docker, reason: "Docker isn't running",
                detail: "Docker isn't running, so the containers can't start.", advice: "colima start starts it.",
                fix: Repair(command: "colima start", cwd: cwd, label: "Start colima and start", short: "Start colima", doing: "Starting colima"))
        }
        return CrashDiagnosis(kind: .docker, reason: "Docker isn't running",
                              detail: "Docker isn't running, so the containers can't start. Open Docker and try again.")
    }

    /// `listen EADDRINUSE: address already in use :::3013`, `[Errno 48] … ('127.0.0.1', 8000): address already in use`.
    func portInUse(_ line: String) -> CrashDiagnosis? {
        let lower = line.lowercased()
        let port: Int?
        if let p = Self.match(#"[Pp]ort (\d{2,5}) (?:is|was) already in use"#, line) {
            port = Int(p[0])
        } else if lower.contains("eaddrinuse") || lower.contains("address already in use") || lower.contains("port is already in use") {
            port = (Self.match(#"\(['"][^'"]*['"],\s*(\d{2,5})\)"#, line) ?? Self.match(#":(\d{2,5})\b"#, line)).flatMap { Int($0[0]) }
                ?? service.port
        } else {
            return nil
        }
        guard let port else { return nil }
        return CrashDiagnosis(kind: .port, reason: ":\(port) was in use", detail: "Port :\(port) was in use when it started.", port: port)
    }

    /// `npm error Missing script: "dev"`, `error Command "dev" not found.`, `Couldn't find a script named "dev"`.
    func missingScript(_ line: String) -> CrashDiagnosis? {
        guard let script = Self.match(#"Missing script: "?([^"\s]+)"?"#, line)?[0]
                ?? Self.match(#"^error Command "([^"]+)" not found"#, line)?[0]
                ?? Self.match(#"Couldn't find a script named "([^"]+)""#, line)?[0]
                ?? Self.match(#"Script not found "([^"]+)""#, line)?[0] else { return nil }
        let folder = nearest("package.json") ?? cwd
        // yarn and bun look for a binary by that name too: with no node_modules, that's what's missing.
        if !line.contains("Missing script"), !hasNodeModules(), let installFolder = nodeFolder() {
            return nodeInstall(in: installFolder, reason: "node_modules is missing",
                               detail: "There's no node_modules in \(place(installFolder)), so \(script) isn't there to run.")
        }
        return CrashDiagnosis(kind: .script, reason: "no \"\(script)\" script",
                              detail: "package.json in \(place(folder)) has no \"\(script)\" script. Check the command and cwd in config.json.")
    }

    // MARK: - Node

    /// cwd and each folder above it, up to the project's root.
    private var folders: [String] {
        var out = [cwd]
        guard let root, cwd.hasPrefix(root + "/") else { return out }
        var folder = cwd
        while folder != root, folder != "/" {
            folder = (folder as NSString).deletingLastPathComponent
            out.append(folder)
        }
        return out
    }

    private func nearest(_ file: String) -> String? {
        folders.first { fm.fileExists(atPath: "\($0)/\(file)") }
    }

    /// Where the install goes: the folder with the lockfile, cwd's own or a workspace's above it; else cwd
    /// when it has a package.json. Nil when this isn't a Node project.
    private func nodeFolder() -> String? {
        let hasPackage = fm.fileExists(atPath: "\(cwd)/package.json")
        for folder in folders where CrashDoctor.lockfiles.contains(where: { fm.fileExists(atPath: "\(folder)/\($0)") }) {
            if folder == cwd || isWorkspaceRoot(folder) { return folder }
        }
        return hasPackage ? cwd : nil
    }

    private func isWorkspaceRoot(_ folder: String) -> Bool {
        if fm.fileExists(atPath: "\(folder)/pnpm-workspace.yaml") { return true }
        return packageJSON(folder)?["workspaces"] != nil
    }

    private func hasBin(_ program: String) -> Bool {
        folders.contains { fm.fileExists(atPath: "\($0)/node_modules/.bin/\(program)") }
    }

    private func hasNodeModules() -> Bool {
        folders.contains { fm.fileExists(atPath: "\($0)/node_modules") }
    }

    /// Every package the package.json files from cwd up to the root depend on.
    private func declaredPackages() -> Set<String> {
        var out = Set<String>()
        for folder in folders {
            guard let pkg = packageJSON(folder) else { continue }
            for key in ["dependencies", "devDependencies", "peerDependencies", "optionalDependencies"] {
                out.formUnion(pkg[key]?.objectValue?.keys ?? [])
            }
        }
        return out
    }

    private func packageJSON(_ folder: String) -> JSONObject? {
        guard let text = ServiceFinder.read("\(folder)/package.json"), case .object(let pkg)? = try? JSONParser.parse(text) else { return nil }
        return pkg
    }

    private func packageManager(_ folder: String) -> String {
        ServiceFinder.packageManager(folder, root: root ?? folder, pkg: packageJSON(folder) ?? JSONObject())
    }

    /// The install that puts node_modules back: the service's own `install`, else the one its lockfile says.
    private func nodeInstall(in folder: String, reason: String, detail: String) -> CrashDiagnosis {
        let picked = service.install.map { ($0, cwd) }
            ?? DiskScanner.installCommand(dependency: "node_modules", folder: folder, serviceCommand: service.command, exact: false).map { ($0.command, folder) }
        guard let (command, at) = picked else { return CrashDiagnosis(kind: .dependencies, reason: reason, detail: detail) }
        let closing = reason.hasPrefix("node_modules") ? "brings it back" : "brings it in"
        return CrashDiagnosis(kind: .dependencies, reason: reason, detail: detail, advice: "\(command) \(closing).",
                              fix: Repair(command: command, cwd: at, label: "Install and start", short: "Install", doing: "Installing"))
    }

    // MARK: - Python

    /// The venv a path like `.venv/bin/uvicorn` runs from, absolute, when it is one (or was: gone, it's
    /// recognized by its name).
    private func venv(of binary: String) -> String? {
        guard let r = binary.range(of: "/bin/", options: .backwards) else { return nil }
        let venv = resolve(String(binary[..<r.lowerBound]))
        if fm.fileExists(atPath: venv + "/pyvenv.cfg") { return venv }
        return [".venv", "venv", "env"].contains(name(venv)) && !fm.fileExists(atPath: venv) ? venv : nil
    }

    /// Makes the venv, or makes it again, and installs the project into it.
    private func venvSetUp(_ venv: String, binary: String, broken interpreter: String? = nil, module: String? = nil) -> CrashDiagnosis {
        let venvName = name(venv)
        let parent = (venv as NSString).deletingLastPathComponent
        let exists = fm.fileExists(atPath: venv + "/pyvenv.cfg")
        // The service's own `install`, else one from uv.lock, requirements.txt or pyproject.toml.
        var command: String?
        var at = cwd
        var source = "the project"
        if let custom = service.install {
            command = custom
        } else if let picked = DiskScanner.installCommand(dependency: venvName, folder: parent, serviceCommand: service.command) {
            command = picked.command
            at = parent
            source = picked.source
        }

        // The Python it was made from is gone (a Homebrew upgrade): its own python is a dead link.
        let home = exists ? DiskScanner.pyvenvConfig(venv)?["home"] : nil
        let gone = interpreter != nil || home.map { !fm.fileExists(atPath: $0) } == true
        let madeWith = home.map { "the Python in \(Paths.abbreviate($0))" } ?? interpreter ?? "a Python"

        let kind: CrashDiagnosis.Kind
        let reason: String
        var detail: String
        var advice: String?
        var label = "Install and start", short = "Install", doing = "Installing"
        if gone {
            kind = .venv
            reason = "\(venvName)'s Python is gone"
            detail = "\(venvName) was made with \(madeWith), which isn't there anymore (a Homebrew upgrade, usually)."
            if command == nil { detail += " Make it again." } else { advice = "Make it again and install \(source) in it." }
            if service.install == nil { command = command?.replacingOccurrences(of: " -m venv ", with: " -m venv --clear ") }
            (label, short, doing) = ("Rebuild and start", "Rebuild", "Rebuilding \(venvName)")
        } else if !exists {
            kind = .venv
            reason = "\(venvName) is missing"
            detail = "The command runs \(binary), and there's no \(venvName) in \(place(parent))."
            if command == nil { detail += " There's no requirements.txt or pyproject.toml to make it from." } else { advice = "Make it and install \(source) in it." }
            (label, short, doing) = ("Set up and start", "Set up", "Setting up \(venvName)")
        } else {
            kind = .pythonModule
            // The venv is fine: install in it, without making it again.
            if service.install == nil, let c = command, let r = c.range(of: " -m venv \(venvName) && ") { command = String(c[r.upperBound...]) }
            let missing = module ?? name(binary)
            reason = module == nil ? "\(missing) isn't installed in \(venvName)" : "\(missing) isn't installed"
            detail = "\(missing) isn't installed in \(venvName)."
            if command != nil { advice = "Installing \(source) in it usually brings it in." }
        }
        guard let command else { return CrashDiagnosis(kind: kind, reason: reason, detail: detail) }
        return CrashDiagnosis(kind: kind, reason: reason, detail: detail, advice: advice,
                              fix: Repair(command: command, cwd: at, label: label, short: short, doing: doing))
    }

    // MARK: - Paths and words

    /// A program the command names by path that isn't there.
    private func missingPath(_ path: String) -> CrashDiagnosis? {
        if path.contains("node_modules/"), let folder = nodeFolder() {
            return nodeInstall(in: folder, reason: hasNodeModules() ? "\(name(path)) isn't installed" : "node_modules is missing",
                               detail: hasNodeModules() ? "\(path) isn't in node_modules." : "There's no node_modules in \(place(folder)).")
        }
        if path.contains("/bin/"), let venv = venv(of: path) {
            return venvSetUp(venv, binary: path)
        }
        return CrashDiagnosis(kind: .program, reason: "\(name(path)) not found",
                              detail: "The command runs \(path), which isn't in \(place(cwd)). Check the command and cwd in config.json.")
    }

    private func resolve(_ path: String) -> String {
        let expanded = Paths.expand(path)
        return DiskScanner.standard(expanded.hasPrefix("/") ? expanded : "\(cwd)/\(expanded)")
    }

    private func name(_ path: String) -> String { (path as NSString).lastPathComponent }

    /// "edro-app": relative to the project's root, the root by its name, any other folder by its path.
    private func place(_ folder: String) -> String {
        if let root, folder.hasPrefix(root + "/") { return String(folder.dropFirst(root.count + 1)) }
        if folder == root { return name(folder) }
        return Paths.abbreviate(folder)
    }

    private var shellName: String { name(shell) }
    private var profile: String { shellName == "bash" ? "~/.bash_profile" : "~/.zprofile" }
    private var rc: String { shellName == "bash" ? "~/.bashrc" : "~/.zshrc" }

    static func match(_ pattern: String, _ text: String, caseless: Bool = false) -> [String]? {
        guard let re = try? NSRegularExpression(pattern: pattern, options: caseless ? [.caseInsensitive] : []),
              let m = re.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
        return (1..<m.numberOfRanges).map { i in Range(m.range(at: i), in: text).map { String(text[$0]) } ?? "" }
    }
}
