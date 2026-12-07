import Darwin
import Foundation

/// The coding agent a git worktree belongs to, told by where it is, its branch or the sessions that used it.
public enum WorktreeAgent: String, Sendable, CaseIterable {
    case claudeCode, codex, cursor, conductor, other

    public var name: String {
        switch self {
        case .claudeCode: return "Claude Code"
        case .codex: return "Codex"
        case .cursor: return "Cursor"
        case .conductor: return "Conductor"
        case .other: return "No agent"
        }
    }
}

/// What still ties a worktree to a session.
public struct WorktreeUse: Sendable, Equatable {
    public enum State: Sendable, Equatable {
        /// A process works in it right now: an agent's session, a terminal, a dev server.
        case live
        /// Used in the last few days, or its Codex chat isn't archived.
        case recent
        /// Nothing has touched it for days.
        case idle
    }

    public var state: State
    /// "Claude Code session runbar-36 is working in it", "its Codex chat is archived".
    public var note: String?
    /// The last time a session, git or a file in it changed.
    public var last: Date?
}

/// A linked git worktree and what removing it would lose.
public struct Worktree: Sendable, Equatable, Identifiable {
    public var id: String { path }
    public var path: String
    /// The repository's main checkout (or its bare folder): where git commands about it run.
    public var repo: String
    public var agent: WorktreeAgent
    /// `claude/fix-panel`; nil when HEAD is detached.
    public var branch: String?
    public var head: String
    public var bytes: UInt64
    public var use: WorktreeUse
    /// Why removing it would lose something. Empty when nothing would.
    public var protects: [String]
    /// "in main", "3 commits not in main".
    public var branchNote: String?
    /// Ignored files and folders Runbar doesn't know as rebuilt, relative to the worktree. They move
    /// to the recovery folder before git removes it.
    public var kept: [String]
    public var keptBytes: UInt64

    public var repoName: String { WorktreeScanner.repoName(repo) }
    /// The folder's name, or the branch when the folder is named after the repository (Codex).
    public var label: String { WorktreeScanner.label(path: path, repo: repo, branch: branch, head: head) }
}

/// A folder that looks like a worktree, but whose repository no longer knows it.
public struct OrphanWorktree: Sendable, Equatable {
    public var path: String
    public var agent: WorktreeAgent
    public var bytes: UInt64
}

// MARK: - Finding them

/// Finds the worktrees coding agents leave behind, and what each one still holds. Reads only.
public enum WorktreeScanner {
    /// Days a change or a session keeps a worktree "still in a session".
    public static let recentDays: Double = 3
    /// Days a Codex chat that isn't archived keeps its worktree.
    public static let chatDays: Double = 30

    public struct Found: Sendable {
        public var worktrees: [Worktree] = []
        public var orphans: [OrphanWorktree] = []
        public init() {}
    }

    /// Where agents keep the worktrees they make outside the repository, two levels down
    /// (`~/.codex/worktrees/<id>/<repo>`, `~/.cursor/worktrees/<repo>/<id>`).
    public static func agentRoots(env: [String: String] = [:]) -> [(path: String, agent: WorktreeAgent)] {
        let h = Paths.home
        let codex = env["CODEX_HOME"].map(Paths.expand) ?? h + "/.codex"
        return [(codex + "/worktrees", .codex), (h + "/.cursor/worktrees", .cursor),
                (h + "/conductor/workspaces", .conductor), (h + "/.claude-worktrees", .claudeCode)]
    }

    /// `hints`: folders of the person's projects. Their repositories are searched, with those Claude
    /// Code, Codex and the editors were used in, and the folders where agents keep worktrees.
    public static func scan(git: String, hints: [String], env: [String: String] = [:], now: Date = Date()) -> Found {
        let roots = agentRoots(env: env).map { (path: DiskSize.exists($0.path) ? real($0.path) : $0.path, agent: $0.agent) }
        let sessions = SessionIndex.read(env: env, now: now)
        var repos = Set<String>()
        var candidates = Set<String>()

        func addRepo(near path: String) {
            if let repo = repository(containing: path) { repos.insert(repo) }
        }
        for hint in hints {
            let base = real(Paths.expand(hint))
            addRepo(near: base)
            // A project folder that holds several repositories (`~/Developer/acme` with `web` and `api`).
            for child in subfolders(base) {
                if DiskSize.isDirectory(child + "/.git") { repos.insert(child) }
                for grand in subfolders(child) where DiskSize.isDirectory(grand + "/.git") { repos.insert(grand) }
            }
        }
        for path in sessions.claudeProjects + sessions.codex.keys + sessions.editors.keys { addRepo(near: path) }
        for session in sessions.claudeLive { addRepo(near: session.cwd) }
        for (root, _) in roots {
            for first in subfolders(root) {
                if isLinkedCheckout(first) { candidates.insert(real(first)) }
                for second in subfolders(first) where isLinkedCheckout(second) { candidates.insert(real(second)) }
            }
        }
        for candidate in candidates { addRepo(near: candidate) }
        // Claude Code's own: `claude --worktree` puts them in <repo>/.claude/worktrees.
        for repo in repos {
            for child in subfolders(repo + "/.claude/worktrees") where isLinkedCheckout(child) { candidates.insert(real(child)) }
        }

        var listed: [(repo: String, entry: ListEntry)] = []
        var registered = Set<String>()
        var everyCheckout = Set<String>()
        for repo in repos.sorted() {
            let entries = list(repo: repo, git: git)
            for (index, entry) in entries.enumerated() {
                everyCheckout.insert(entry.path)
                if index == 0 || entry.bare || entry.prunable { continue }
                guard DiskSize.isDirectory(entry.path), registered.insert(entry.path).inserted else { continue }
                listed.append((repo, entry))
            }
        }

        let procs = liveProcesses()
        var bases: [String: (ref: String, name: String)] = [:]
        var looked = Set<String>()
        var found = Found()
        for (repo, entry) in listed {
            if looked.insert(repo).inserted, let base = defaultBranch(repo: repo, git: git) { bases[repo] = base }
            let nested = everyCheckout.contains { $0 != entry.path && $0.hasPrefix(entry.path + "/") }
            found.worktrees.append(inspect(entry, repo: repo, git: git, roots: roots, sessions: sessions, procs: procs,
                                           base: bases[repo], nested: nested, now: now))
        }
        for candidate in candidates where !registered.contains(candidate) {
            guard let gitDir = gitDir(of: candidate), !DiskSize.exists(gitDir) else { continue }
            found.orphans.append(OrphanWorktree(path: candidate, agent: agent(for: candidate, branch: nil, roots: roots),
                                                bytes: DiskSize.of(candidate)))
        }
        return found
    }

    // MARK: Inspecting one

    struct ListEntry: Sendable {
        var path: String
        var head = ""
        var branch: String?
        var bare = false
        var locked: String?
        var prunable = false
    }

    /// `git worktree list --porcelain`: the main checkout first, then each linked worktree.
    static func list(repo: String, git: String) -> [ListEntry] {
        let result = run(git, ["worktree", "list", "--porcelain"], in: repo)
        guard result.status == 0 else { return [] }
        var out: [ListEntry] = []
        var current: ListEntry?
        for raw in result.output.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = String(raw)
            if line.hasPrefix("worktree ") {
                if let current { out.append(current) }
                current = ListEntry(path: real(String(line.dropFirst(9))))
            } else if line.hasPrefix("HEAD ") {
                current?.head = String(line.dropFirst(5))
            } else if line.hasPrefix("branch ") {
                let ref = String(line.dropFirst(7))
                current?.branch = ref.hasPrefix("refs/heads/") ? String(ref.dropFirst(11)) : ref
            } else if line == "bare" {
                current?.bare = true
            } else if line == "locked" || line.hasPrefix("locked ") {
                current?.locked = line == "locked" ? "" : String(line.dropFirst(7))
            } else if line == "prunable" || line.hasPrefix("prunable ") {
                current?.prunable = true
            }
        }
        if let current { out.append(current) }
        return out
    }

    static func inspect(_ entry: ListEntry, repo: String, git: String, roots: [(path: String, agent: WorktreeAgent)],
                        sessions: SessionIndex, procs: [LiveProcess], base: (ref: String, name: String)?,
                        nested: Bool, now: Date) -> Worktree {
        let path = entry.path
        let measured = measure(path)
        var agent = agent(for: path, branch: entry.branch, roots: roots)
        let claudeLast = sessions.claudeLast(path)
        let codex = sessions.codexRecord(path)
        if agent == .other { agent = claudeLast != nil ? .claudeCode : codex != nil ? .codex : .other }

        var protects = protections(path: path, gitDir: gitDir(of: path), git: git, branch: entry.branch,
                                   head: entry.head, locked: entry.locked, repo: repo)
        if nested { protects.append("another checkout is inside it") }

        var branchNote: String?
        if let base, entry.branch != base.name, !entry.head.isEmpty {
            let ahead = Int(run(git, ["rev-list", "--count", "\(base.ref)..\(entry.head)"], in: repo).output
                .trimmingCharacters(in: .whitespacesAndNewlines)) ?? -1
            if ahead == 0 { branchNote = "in \(base.name)" }
            if ahead > 0 { branchNote = "\(ahead) \(ahead == 1 ? "commit" : "commits") not in \(base.name)" }
        }

        // When it was last used: a session, git, or a file in it.
        let gd = gitDir(of: path)
        var dates = [measured.latest, claudeLast, codex?.last, sessions.editors[path]?.last]
        if let gd { dates += [mtime(gd + "/index"), mtime(gd + "/logs/HEAD"), mtime(gd + "/HEAD")] }
        let last = dates.compactMap { $0 }.max()

        var use = WorktreeUse(state: .idle, note: nil, last: last)
        if let live = liveNote(path, sessions: sessions, procs: procs) {
            use.state = .live
            use.note = live
        } else if let codex, !codex.archived, now.timeIntervalSince(codex.last) < chatDays * 86400 {
            use.state = .recent
            use.note = "its Codex chat isn't archived"
        } else if let last, now.timeIntervalSince(last) < recentDays * 86400 {
            use.state = .recent
        } else if let codex, codex.archived {
            use.note = "its Codex chat is archived"
        } else if let editor = sessions.editors[path] {
            use.note = "last opened in \(editor.app)"
        }

        var kept: [String] = []
        var keptBytes: UInt64 = 0
        if protects.isEmpty, use.state != .live {
            kept = keptIgnored(path, git: git)
            keptBytes = kept.reduce(0) { $0 + DiskSize.of(path + "/" + $1) }
        }
        return Worktree(path: path, repo: repo, agent: agent, branch: entry.branch, head: entry.head, bytes: measured.bytes,
                        use: use, protects: protects, branchNote: branchNote, kept: kept, keptBytes: keptBytes)
    }

    /// What removing the worktree would lose: changes not committed, commits no branch keeps, a lock,
    /// git in the middle of something. Empty when nothing would.
    static func protections(path: String, gitDir: String?, git: String, branch: String?, head: String, locked: String?,
                            repo: String) -> [String] {
        var out: [String] = []
        if let locked { out.append(locked.isEmpty ? "locked with git worktree lock" : "locked: \(locked)") }
        guard let gitDir, DiskSize.isDirectory(gitDir) else { return out + ["git doesn't know it as a worktree"] }
        let busy: [(String, String)] = [("rebase-merge", "a rebase"), ("rebase-apply", "a rebase"), ("MERGE_HEAD", "a merge"),
                                        ("CHERRY_PICK_HEAD", "a cherry-pick"), ("REVERT_HEAD", "a revert"), ("BISECT_LOG", "a bisect")]
        if let hit = busy.first(where: { DiskSize.exists(gitDir + "/" + $0.0) }) { out.append("git is in the middle of \(hit.1)") }
        if DiskSize.exists(gitDir + "/index.lock") { out.append("git is working in it right now") }
        // git worktree remove refuses these, whatever is in them.
        if DiskSize.isDirectory(gitDir + "/modules") { out.append("has submodules checked out, which git won't remove") }

        let status = run(git, ["status", "--porcelain=v1", "-z", "--untracked-files=normal", "--ignore-submodules=none"], in: path)
        if status.status != 0 {
            out.append("git status didn't answer")
        } else {
            var changed = 0
            var new = 0
            var skipNext = false
            for record in status.output.split(separator: "\0") {
                if skipNext { skipNext = false; continue }
                let code = record.prefix(2)
                if code == "??" { new += 1 } else { changed += 1 }
                // A rename or copy is followed by the path it came from.
                if code.contains("R") || code.contains("C") { skipNext = true }
            }
            if changed + new > 0 {
                var parts: [String] = []
                if changed > 0 { parts.append("\(changed) \(changed == 1 ? "file" : "files") changed") }
                if new > 0 { parts.append("\(new) new") }
                out.append(parts.joined(separator: " and ") + ", not committed")
            }
        }
        if branch == nil, !head.isEmpty {
            let unique = Int(run(git, ["rev-list", "--count", head, "--not", "--branches", "--tags", "--remotes"], in: repo).output
                .trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
            if unique > 0 { out.append("\(unique) \(unique == 1 ? "commit" : "commits") on no branch") }
        }
        return out
    }

    /// Who works in it right now, or nil.
    static func liveNote(_ path: String, sessions: SessionIndex, procs: [LiveProcess]) -> String? {
        func inside(_ cwd: String) -> Bool { cwd == path || cwd.hasPrefix(path + "/") }
        if let session = sessions.claudeLive.first(where: { inside($0.cwd) }) {
            let name = session.name.map { "session \($0)" } ?? "a session"
            return "Claude Code \(name) is \(session.busy ? "working" : "open") in it"
        }
        let names = Array(Set(procs.filter { inside($0.cwd) }.map(\.name))).sorted()
        guard !names.isEmpty else { return nil }
        let shown = names.count > 3 ? Array(names.prefix(3)) + ["\(names.count - 3) more"] : names
        return "\(MacScanner.list(shown)) \(names.count == 1 ? "runs" : "run") in it"
    }

    /// The branch work lands in: origin's HEAD, or a local main, master or trunk.
    static func defaultBranch(repo: String, git: String) -> (ref: String, name: String)? {
        let symbolic = run(git, ["symbolic-ref", "-q", "refs/remotes/origin/HEAD"], in: repo).output
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if symbolic.hasPrefix("refs/remotes/origin/") {
            return (symbolic, String(symbolic.dropFirst("refs/remotes/origin/".count)))
        }
        for name in ["main", "master", "trunk"] where run(git, ["rev-parse", "-q", "--verify", "refs/heads/\(name)"], in: repo).status == 0 {
            return ("refs/heads/\(name)", name)
        }
        return nil
    }

    // MARK: Ignored files

    /// Ignored folders that every project rebuilds: they go with the worktree.
    static let rebuiltNames: Set<String> = [
        "node_modules", ".venv", "venv", "__pycache__", ".mypy_cache", ".pytest_cache", ".ruff_cache", ".tox", ".nox",
        ".next", ".turbo", ".nuxt", ".svelte-kit", ".parcel-cache", ".vite", ".angular", ".expo", ".wrangler",
        ".gradle", ".build", ".swiftpm", ".pnpm-store", ".eslintcache", ".DS_Store", "next-env.d.ts",
    ]
    static let rebuiltSuffixes = [".pyc", ".tsbuildinfo"]

    /// The ignored files and folders that aren't known to rebuild themselves (`.env`, `dist`, a local
    /// database), relative to the worktree.
    public static func keptIgnored(_ path: String, git: String) -> [String] {
        let result = run(git, ["ls-files", "-z", "--others", "--ignored", "--exclude-standard", "--directory", "--no-empty-directory"], in: path)
        guard result.status == 0 else { return [] }
        return result.output.split(separator: "\0").map { String($0.hasSuffix("/") ? $0.dropLast() : $0) }
            .filter { !$0.isEmpty && !rebuilt($0, in: path) }
            .sorted()
    }

    static func rebuilt(_ relative: String, in root: String) -> Bool {
        let parts = relative.split(separator: "/").map(String.init)
        for (index, part) in parts.enumerated() {
            if rebuiltNames.contains(part) { return true }
            // `target` counts only next to the file that makes it (Cargo.toml, pom.xml).
            if let markers = DiskScanner.buildMarkers[part] {
                let parent = ([root] + parts.prefix(index)).joined(separator: "/")
                if markers.contains(where: { DiskSize.exists(parent + "/" + $0) }) { return true }
            }
        }
        return rebuiltSuffixes.contains { relative.hasSuffix($0) }
    }

    // MARK: Paths

    public static func repoName(_ repo: String) -> String {
        let name = (repo as NSString).lastPathComponent
        return name.hasSuffix(".git") ? String(name.dropLast(4)) : name
    }

    static func label(path: String, repo: String, branch: String?, head: String) -> String {
        let folder = (path as NSString).lastPathComponent
        if folder != repoName(repo) { return folder }
        return branch ?? (((path as NSString).deletingLastPathComponent as NSString).lastPathComponent)
    }

    static func agent(for path: String, branch: String?, roots: [(path: String, agent: WorktreeAgent)]) -> WorktreeAgent {
        if path.contains("/.claude/worktrees/") { return .claudeCode }
        if let match = roots.first(where: { path.hasPrefix($0.path + "/") }) { return match.agent }
        let prefixes: [(String, WorktreeAgent)] = [("claude/", .claudeCode), ("codex/", .codex), ("cursor/", .cursor), ("conductor/", .conductor)]
        if let branch, let match = prefixes.first(where: { branch.hasPrefix($0.0) }) { return match.1 }
        return .other
    }

    /// A folder whose `.git` is a file: a linked worktree (or a submodule).
    static func isLinkedCheckout(_ path: String) -> Bool {
        var st = stat()
        return lstat(path + "/.git", &st) == 0 && (st.st_mode & S_IFMT) == S_IFREG
    }

    /// The folder its `.git` file points to (`<repo>/.git/worktrees/<name>`).
    static func gitDir(of checkout: String) -> String? {
        guard let text = try? String(contentsOfFile: checkout + "/.git", encoding: .utf8) else { return nil }
        guard let line = text.split(whereSeparator: \.isNewline).first, line.hasPrefix("gitdir:") else { return nil }
        let value = line.dropFirst(7).trimmingCharacters(in: .whitespaces)
        let absolute = value.hasPrefix("/") ? value : checkout + "/" + value
        return URL(fileURLWithPath: absolute).standardizedFileURL.path
    }

    /// The repository that holds `path`: the main checkout of the worktree it's in, or the folder with
    /// the `.git` folder above it.
    static func repository(containing path: String) -> String? {
        var dir = real(path)
        let stop: Set<String> = ["/", Paths.home, "/Users", "/Volumes"]
        while !stop.contains(dir), !dir.isEmpty {
            if DiskSize.isDirectory(dir + "/.git") { return dir }
            if isLinkedCheckout(dir) {
                guard let gd = gitDir(of: dir), let common = commonDir(gd) else { return nil }
                return common.hasSuffix("/.git") ? (common as NSString).deletingLastPathComponent : common
            }
            dir = (dir as NSString).deletingLastPathComponent
        }
        return nil
    }

    /// A worktree's git folder → the repository's (`<repo>/.git`), from its `commondir` file.
    static func commonDir(_ gitDir: String) -> String? {
        guard let text = try? String(contentsOfFile: gitDir + "/commondir", encoding: .utf8) else { return nil }
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let absolute = value.hasPrefix("/") ? value : gitDir + "/" + value
        return real(absolute)
    }

    static func subfolders(_ path: String) -> [String] {
        DiskSize.children(path).filter { !$0.hasPrefix(".") && $0 != "node_modules" }.map { path + "/" + $0 }.filter(DiskSize.isDirectory)
    }

    /// The path with links resolved (`/var` → `/private/var`), as git and the kernel report it.
    public static func real(_ path: String) -> String {
        guard let resolved = realpath(path, nil) else { return URL(fileURLWithPath: path).standardizedFileURL.path }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    static func mtime(_ path: String) -> Date? {
        var st = stat()
        guard lstat(path, &st) == 0 else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(st.st_mtimespec.tv_sec))
    }

    /// Space it takes (hard links once) and the last time a file in it changed.
    static func measure(_ path: String) -> (bytes: UInt64, latest: Date?) {
        var total: UInt64 = 0
        var latest = 0
        var seen = Set<UInt64>()
        DiskSize.walk(path) { _, st in
            let kind = st.st_mode & S_IFMT
            if kind != S_IFDIR, st.st_nlink > 1, !seen.insert(UInt64(st.st_ino)).inserted { return }
            total += UInt64(st.st_blocks) * 512
            if kind == S_IFREG { latest = max(latest, st.st_mtimespec.tv_sec) }
        }
        return (total, latest > 0 ? Date(timeIntervalSince1970: TimeInterval(latest)) : nil)
    }

    /// git, without the optional locks (`git status` would otherwise write the index an agent is using).
    static func run(_ git: String, _ args: [String], in dir: String, timeout: TimeInterval = 60,
                    mergeErrors: Bool = false) -> Command.Result {
        var env = ProcessInfo.processInfo.environment
        env["GIT_OPTIONAL_LOCKS"] = "0"
        env["GIT_TERMINAL_PROMPT"] = "0"
        env["LC_ALL"] = "C"
        return Command.run([git, "-C", dir] + args, timeout: timeout, environment: env, mergeErrors: mergeErrors)
    }

    // MARK: Processes

    struct LiveProcess: Sendable {
        var pid: Int32
        var name: String
        var cwd: String
    }

    /// The person's processes and the folder each one is in.
    static func liveProcesses() -> [LiveProcess] {
        let uid = getuid()
        let me = getpid()
        var out: [LiveProcess] = []
        for pid in ProcScanner.userPIDs() where pid != me {
            guard let sample = ProcScanner.sample(pid: pid), sample.uid == uid, sample.name != "git",
                  let cwd = ProcScanner.cwd(pid: pid), cwd != "/" else { continue }
            out.append(LiveProcess(pid: pid, name: sample.name, cwd: cwd))
        }
        return out
    }
}

// MARK: - Session records

/// What the agents and editors on this Mac remember about the folders they worked in.
struct SessionIndex: Sendable {
    struct ClaudeSession: Sendable {
        var pid: Int32
        var cwd: String
        var name: String?
        var busy: Bool
    }

    /// Claude Code sessions running now (`~/.claude/sessions/<pid>.json`).
    var claudeLive: [ClaudeSession] = []
    /// Folders Claude Code was used in (`~/.claude.json`).
    var claudeProjects: [String] = []
    /// Codex chats by folder: when last written, and whether every chat there is archived.
    var codex: [String: (last: Date, archived: Bool)] = [:]
    /// Folders opened in Cursor or VS Code, with when.
    var editors: [String: (app: String, last: Date)] = [:]

    /// The last Claude Code session in exactly this folder (`~/.claude/projects/<folder with dashes>`).
    func claudeLast(_ path: String) -> Date? {
        let encoded = String(path.unicodeScalars.map { $0.isASCII && CharacterSet.alphanumerics.contains($0) ? Character($0) : "-" })
        let dir = Paths.home + "/.claude/projects/" + encoded
        return DiskSize.children(dir).filter { $0.hasSuffix(".jsonl") }.compactMap { WorktreeScanner.mtime(dir + "/" + $0) }.max()
    }

    func codexRecord(_ path: String) -> (last: Date, archived: Bool)? {
        codex[path] ?? codex.first { $0.key.hasPrefix(path + "/") }?.value
    }

    /// Claude Code sessions whose process is still alive.
    static func readClaudeLive() -> [ClaudeSession] {
        let live = Paths.home + "/.claude/sessions"
        var out: [ClaudeSession] = []
        for name in DiskSize.children(live) where name.hasSuffix(".json") {
            guard let data = FileManager.default.contents(atPath: live + "/" + name),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let pid = (json["pid"] as? NSNumber)?.int32Value, pid > 0, let cwd = json["cwd"] as? String,
                  kill(pid, 0) == 0 || errno == EPERM else { continue }
            out.append(ClaudeSession(pid: pid, cwd: WorktreeScanner.real(cwd), name: json["name"] as? String,
                                     busy: (json["status"] as? String) == "busy"))
        }
        return out
    }

    static func read(env: [String: String], now: Date) -> SessionIndex {
        var index = SessionIndex()
        let h = Paths.home
        index.claudeLive = readClaudeLive()

        if let data = FileManager.default.contents(atPath: h + "/.claude.json"),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let projects = json["projects"] as? [String: Any] {
            index.claudeProjects = projects.keys.filter { DiskSize.isDirectory($0) }.map(WorktreeScanner.real)
        }

        // Codex writes each chat to sessions/YYYY/MM/DD/rollout-*.jsonl; its first line has the folder.
        let codexHome = env["CODEX_HOME"].map(Paths.expand) ?? h + "/.codex"
        for (folder, archived) in [(codexHome + "/sessions", false), (codexHome + "/archived_sessions", true)] {
            guard let walker = FileManager.default.enumerator(atPath: folder) else { continue }
            while let rel = walker.nextObject() as? String {
                guard rel.hasSuffix(".jsonl") else { continue }
                let file = folder + "/" + rel
                guard let cwd = codexFolder(file), let written = WorktreeScanner.mtime(file) else { continue }
                let key = WorktreeScanner.real(cwd)
                if let seen = index.codex[key] {
                    index.codex[key] = (max(seen.last, written), seen.archived && archived)
                } else {
                    index.codex[key] = (written, archived)
                }
            }
        }

        // Each window's folder, in the editors' workspaceStorage. Only the last three months.
        for (app, dir) in [("Cursor", "Cursor"), ("VS Code", "Code")] {
            let storage = h + "/Library/Application Support/\(dir)/User/workspaceStorage"
            for name in DiskSize.children(storage) {
                let file = storage + "/" + name + "/workspace.json"
                guard let last = WorktreeScanner.mtime(storage + "/" + name), now.timeIntervalSince(last) < 90 * 86400,
                      let data = FileManager.default.contents(atPath: file),
                      let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let folder = json["folder"] as? String, let url = URL(string: folder), url.isFileURL,
                      DiskSize.isDirectory(url.path) else { continue }
                let key = WorktreeScanner.real(url.path)
                if index.editors[key].map({ $0.last < last }) ?? true { index.editors[key] = (app, last) }
            }
        }
        return index
    }

    /// The `cwd` in a Codex chat's first line, read from its first 16 KB.
    static func codexFolder(_ file: String) -> String? {
        guard let handle = FileHandle(forReadingAtPath: file) else { return nil }
        defer { try? handle.close() }
        let head = String(decoding: handle.readData(ofLength: 16_384), as: UTF8.self)
        guard let range = head.range(of: #""cwd"\s*:\s*"((?:[^"\\]|\\.)*)""#, options: .regularExpression) else { return nil }
        let match = String(head[range])
        guard let colon = match.firstIndex(of: ":") else { return nil }
        let literal = match[match.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        return (try? JSONSerialization.jsonObject(with: Data(literal.utf8), options: .fragmentsAllowed)) as? String
    }
}

// MARK: - Removing one

public enum WorktreeCleaner {
    public struct Refused: Error, CustomStringConvertible {
        public var description: String
        public init(_ description: String) { self.description = description }
    }

    /// Where the ignored files of removed worktrees are kept: one folder per worktree.
    public static var recoveryRoot: String { Paths.supportDir.appendingPathComponent("Recovered worktrees").path }

    /// Removes a linked worktree with `git worktree remove`. Everything is checked again first: that git
    /// lists it as a worktree of `repo`, that nothing is uncommitted, on no branch, locked or under way,
    /// and that no process works in it. Ignored files that aren't rebuilt move to the recovery folder
    /// first, and back if git refuses. The branch stays. Returns the recovery folder, if one was made.
    @discardableResult
    public static func remove(_ path: String, repo: String, git: String) throws -> String? {
        let target = WorktreeScanner.real(path)
        let repoDir = WorktreeScanner.real(repo)
        guard WorktreeScanner.isLinkedCheckout(target) else {
            if !DiskSize.exists(target) { return nil }
            throw Refused("\(Paths.abbreviate(target)) isn't a linked worktree")
        }
        let entries = WorktreeScanner.list(repo: repoDir, git: git)
        guard let entry = entries.dropFirst().first(where: { $0.path == target }) else {
            throw Refused("git doesn't list \(Paths.abbreviate(target)) as a worktree of \(WorktreeScanner.repoName(repoDir))")
        }
        var protects = WorktreeScanner.protections(path: target, gitDir: WorktreeScanner.gitDir(of: target), git: git,
                                                   branch: entry.branch, head: entry.head, locked: entry.locked, repo: repoDir)
        if entries.contains(where: { $0.path != target && $0.path.hasPrefix(target + "/") }) {
            protects.append("another checkout is inside it")
        }
        let sessions = SessionIndex(claudeLive: SessionIndex.readClaudeLive())
        if let live = WorktreeScanner.liveNote(target, sessions: sessions, procs: WorktreeScanner.liveProcesses()) {
            protects.append(live)
        }
        guard protects.isEmpty else { throw Refused("kept: " + protects.joined(separator: "; ")) }

        // The ignored files git would delete with it, except what rebuilds itself.
        let kept = WorktreeScanner.keptIgnored(target, git: git)
        var moved: [(from: String, to: String)] = []
        var recovery: String?
        if !kept.isEmpty {
            let label = WorktreeScanner.label(path: target, repo: repoDir, branch: entry.branch, head: entry.head)
            let dest = recoveryRoot + "/" + folderName("\(WorktreeScanner.repoName(repoDir)) · \(label) · \(stampFormatter.string(from: Date()))")
            let fm = FileManager.default
            do {
                try fm.createDirectory(atPath: dest, withIntermediateDirectories: true)
                let about = """
                Runbar removed the worktree \(target) on \(Format.stamp(Date())).
                Repository: \(repoDir)
                \(entry.branch.map { "Branch: \($0) (it stays in the repository)" } ?? "Detached at \(entry.head)")
                These ignored files were in it, so Runbar kept them here.

                """
                try about.write(toFile: dest + "/Removed worktree.txt", atomically: true, encoding: .utf8)
                for rel in kept {
                    let from = target + "/" + rel
                    let to = dest + "/" + rel
                    try fm.createDirectory(atPath: (to as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
                    if rename(from, to) != 0 { try fm.moveItem(atPath: from, toPath: to) }
                    moved.append((from, to))
                }
                recovery = dest
            } catch {
                putBack(moved)
                throw Refused("couldn't keep its ignored files, so the worktree stays: \(error.localizedDescription)")
            }
        }

        let result = WorktreeScanner.run(git, ["worktree", "remove", target], in: repoDir, timeout: 600, mergeErrors: true)
        guard result.status == 0 else {
            putBack(moved)
            if let recovery { try? FileManager.default.removeItem(atPath: recovery) }
            let line = result.output.split(whereSeparator: \.isNewline).last.map(String.init) ?? "exit code \(result.status)"
            throw Refused("git worktree remove: \(line)")
        }
        return recovery
    }

    private static func putBack(_ moved: [(from: String, to: String)]) {
        for (from, to) in moved.reversed() where rename(to, from) != 0 {
            try? FileManager.default.moveItem(atPath: to, toPath: from)
        }
    }

    private static func folderName(_ s: String) -> String {
        s.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: ".")
    }

    private static let stampFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH.mm"
        return f
    }()
}

// MARK: - This Mac

extension MacScanner {
    /// Agent worktrees: leftovers first, then those a session still uses, those in use, and those with work in them.
    static func worktrees(_ ctx: MacScanContext) -> [MacFinding] {
        guard let git = ctx.probe.tools["git"] else { return [] }
        return worktreeFindings(WorktreeScanner.scan(git: git, hints: ctx.repoHints, env: ctx.probe.env, now: ctx.now), now: ctx.now)
    }

    /// Each worktree as a finding in its group, then those with no repository and the recovery folder's.
    public static func worktreeFindings(_ found: WorktreeScanner.Found, now: Date = Date()) -> [MacFinding] {
        var out: [MacFinding] = []
        for wt in found.worktrees {
            var group = "Leftovers"
            var addable = true
            var warning: String?
            if wt.use.state == .live {
                group = "In use"
                addable = false
                warning = wt.use.note.map(capitalized)
            } else if !wt.protects.isEmpty {
                group = "Has your work"
                addable = false
                warning = capitalized(wt.protects.joined(separator: " · "))
            } else if wt.agent == .other {
                group = "Not from an agent"
            } else if wt.use.state == .recent {
                group = "Still in a session"
            }
            var f = MacFinding(id: "worktree:" + wt.path, section: .worktrees, after: .comesBack, group: group,
                               name: "\(wt.repoName) › \(wt.label)", detail: worktreeDetail(wt, now: now),
                               bytes: wt.bytes > wt.keptBytes ? wt.bytes - wt.keptBytes : 0,
                               steps: [.removeWorktree(path: wt.path, repo: wt.repo)], picked: group == "Leftovers")
            f.addable = addable
            f.warning = warning
            f.lastUsed = wt.use.last
            if !wt.kept.isEmpty {
                f.keeps = shortList(wt.kept) + (wt.keptBytes >= mb ? " · \(Format.memory(wt.keptBytes))" : "") + ", in the recovery folder"
            }
            f.comesBack = wt.branch.map { "the branch \($0) stays: git worktree add brings the checkout back" }
                ?? "its commit is on a branch, so nothing of it is lost"
            out.append(f)
        }
        for orphan in found.orphans {
            out.append(MacFinding(id: "worktree.orphan:" + orphan.path, section: .worktrees, after: .yourCall, group: "No repository",
                                  name: orphanName(orphan.path),
                                  detail: "\(orphan.agent.name) · its repository no longer lists it, so git can't remove it",
                                  bytes: orphan.bytes, steps: [.trash(orphan.path)], picked: false))
        }
        let recovery = WorktreeCleaner.recoveryRoot
        for name in DiskSize.children(recovery) where DiskSize.isDirectory(recovery + "/" + name) {
            let path = recovery + "/" + name
            let files = DiskSize.children(path).filter { $0 != "Removed worktree.txt" }
            // "demo · fix-panel · 2026-12-06 19.14" → "demo › fix-panel"; the date is in the detail.
            let parts = name.components(separatedBy: " · ")
            let title = parts.count == 3 ? "\(parts[0]) › \(parts[1])" : name
            var f = MacFinding(id: "worktree.kept:" + path, section: .worktrees, after: .yourCall, group: "Recovery folder", name: title,
                               detail: "kept \(dayLabel(modified(path), now)) from a removed worktree · \(shortList(files))",
                               bytes: DiskSize.of(path), steps: [.trash(path)], picked: false)
            f.lastUsed = modified(path)
            out.append(f)
        }
        return out
    }

    static func worktreeDetail(_ wt: Worktree, now: Date) -> String {
        var parts: [String] = []
        if wt.agent != .other { parts.append(wt.agent.name) }
        let short = String(wt.head.prefix(7))
        if let branch = wt.branch {
            parts.append(([branch] + [wt.branchNote].compactMap { $0 }).joined(separator: ", "))
        } else {
            // Detached: commits not in main are on another branch, or on none (and then it's kept).
            parts.append("detached at \(short)" + (wt.branchNote?.hasPrefix("in ") == true ? ", \(wt.branchNote!)" : ""))
        }
        if wt.use.state != .live, let note = wt.use.note { parts.append(note) }
        if let last = wt.use.last { parts.append("used \(agoLabel(last, now))") }
        return parts.joined(separator: " · ")
    }

    /// "demo › fix-panel" for `demo/.claude/worktrees/fix-panel`, "ab12 › runbar" for `~/.codex/worktrees/ab12/runbar`.
    static func orphanName(_ path: String) -> String {
        let folder = (path as NSString).lastPathComponent
        if let range = path.range(of: "/.claude/worktrees/") {
            return "\((String(path[..<range.lowerBound]) as NSString).lastPathComponent) › \(folder)"
        }
        return "\(((path as NSString).deletingLastPathComponent as NSString).lastPathComponent) › \(folder)"
    }

    private static func capitalized(_ s: String) -> String {
        s.prefix(1).uppercased() + s.dropFirst()
    }
}
