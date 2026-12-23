import DevMateCore
import Foundation

/// A checkout on another Mac, read over ssh. The alias is an ssh host alias
/// the app already uses for that Mac; nothing here looks a host up.
public struct RemoteCheckout: Sendable, Hashable {
    /// The ssh host alias, such as the name a hosts registry gives the Mac.
    public var alias: String
    /// The checkout's folder on that Mac.
    public var folder: String
    /// What to call the Mac in messages.
    public var displayName: String
    /// Extra `-o` options for ssh, such as how to share a connection. The
    /// default keeps one connection per Mac open for five minutes.
    public var connectionOptions: [String]

    public static let defaultConnectionOptions = [
        "-o", "ControlMaster=auto", "-o", "ControlPath=~/.ssh/devmate-changes-%C", "-o", "ControlPersist=300",
    ]

    public init(alias: String, folder: String, displayName: String? = nil,
                connectionOptions: [String] = RemoteCheckout.defaultConnectionOptions) {
        self.alias = alias
        self.folder = folder
        self.displayName = displayName ?? alias
        self.connectionOptions = connectionOptions
    }

    /// A plain ssh alias: letters, digits, `.`, `-` and `_`, not starting with
    /// `-`, with no user part. Anything else is never handed to ssh.
    public static func isValidAlias(_ alias: String) -> Bool {
        !alias.isEmpty && alias.count <= 253 && !alias.hasPrefix("-")
            && alias.unicodeScalars.allSatisfy { $0.isASCII && (CharacterSet.alphanumerics.contains($0) || "._-".unicodeScalars.contains($0)) }
    }

    /// An absolute folder with no control characters.
    public static func isValidFolder(_ folder: String) -> Bool {
        folder.hasPrefix("/") && folder.count <= 4096
            && !folder.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
    }

    /// A ref name a person or app may ask to measure from: no leading `-`, no
    /// spaces or control characters, none of git's revision punctuation.
    public static func isValidBase(_ base: String) -> Bool {
        !base.isEmpty && base.count <= 255 && !base.hasPrefix("-") && !base.contains("..")
            && base.unicodeScalars.allSatisfy {
                $0.isASCII && (CharacterSet.alphanumerics.contains($0) || "._-/".unicodeScalars.contains($0))
            }
    }
}

/// Why a remote read did not give an answer.
public enum RemoteChangesError: LocalizedError, Equatable {
    /// ssh could not reach the Mac, or it did not answer in time.
    case unreachable(host: String, detail: String)
    /// The folder is not there on that Mac.
    case noFolder(String)
    /// An alias, folder or path that is never handed to ssh.
    case refused(String)
    /// The answer was cut short or did not parse.
    case incomplete(String)

    public var errorDescription: String? {
        switch self {
        case .unreachable(let host, _): "\(host) did not answer."
        case .noFolder(let folder): "\(folder) is not on that Mac."
        case .refused(let reason): reason
        case .incomplete(let host): "\(host) gave an incomplete answer."
        }
    }
}

/// Quoting for a POSIX shell: one single-quoted word, whatever the text.
public enum RemoteShell {
    public static func quote(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}

/// Builds the one ssh command that reads a remote checkout's changes, and
/// parses its answer. Every git call in the script is a read: optional locks
/// are off, and the same `-c` settings the local reads use keep the clone's
/// config from starting a program (fsmonitor, hooks, filters, external diff,
/// textconv, signing, credential helpers, any network transport).
public enum RemoteChangesScript {
    /// New files listed beyond this are counted, not shown, as on this Mac.
    static let newFileCap = 400
    /// A new file larger than this has no line count.
    static let newFileCountLimit = 512 * 1024
    /// The most a diff answer may hold before it is cut.
    static let diffByteLimit = 4 * 1024 * 1024
    /// The most a listing answer may hold.
    static let listingByteLimit = 8 * 1024 * 1024

    static let preamble = """
    set -u; set -f
    PATH=/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin; export PATH
    LC_ALL=C; export LC_ALL
    unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_CONFIG_PARAMETERS GIT_EXTERNAL_DIFF
    GIT_OPTIONAL_LOCKS=0 GIT_TERMINAL_PROMPT=0 GIT_NO_LAZY_FETCH=1 GIT_SSH_COMMAND=/usr/bin/false GIT_PAGER=cat PAGER=cat
    export GIT_OPTIONAL_LOCKS GIT_TERMINAL_PROMPT GIT_NO_LAZY_FETCH GIT_SSH_COMMAND GIT_PAGER PAGER
    g() { git -c core.fsmonitor=false -c core.pager=cat -c core.hooksPath=/dev/null -c log.showSignature=false \
    -c gpg.program=/usr/bin/false -c gpg.openpgp.program=/usr/bin/false -c gpg.ssh.program=/usr/bin/false \
    -c gpg.x509.program=/usr/bin/false -c protocol.allow=never -c core.sshCommand=/usr/bin/false \
    -c credential.helper= -c diff.external= "$@"; }
    mark() { printf '\\n%s:%s\\n' "$m" "$1"; }
    """

    /// Turns off every filter driver the clone configures, as the local reads
    /// do. A driver name with anything but plain characters stops the read.
    static let filterGuard = """
    nl='
    '
    drivers=$(g config --includes --name-only --get-regexp '^filter\\..*\\.(clean|smudge|process|required)$' 2>/dev/null | sed 's/\\.[^.]*$//' | sort -u)
    i=0
    oldifs=$IFS; IFS=$nl
    for d in $drivers; do
      case $d in *[!A-Za-z0-9._-]*) IFS=$oldifs; mark refused; mark end; exit 0;; esac
      for s in clean smudge process required; do
        v=; [ "$s" = required ] && v=false
        eval "GIT_CONFIG_KEY_$i=\\"\\$d.\\$s\\"; GIT_CONFIG_VALUE_$i=\\"\\$v\\"; export GIT_CONFIG_KEY_$i GIT_CONFIG_VALUE_$i"
        i=$((i + 1))
      done
    done
    IFS=$oldifs
    if [ "$i" -gt 0 ]; then GIT_CONFIG_COUNT=$i; export GIT_CONFIG_COUNT; fi
    """

    /// `$1` folder, `$2` scope, `$3` base or empty, `$4` the mark, `$5` the commit limit.
    static var listingScript: String {
        """
        \(preamble)
        dir=$1 scope=$2 want=$3 m=$4 limit=$5
        mark begin
        cd -- "$dir" 2>/dev/null || { mark nofolder; mark end; exit 0; }
        top=$(g rev-parse --show-toplevel 2>&1) || { mark notrepo; printf '%s' "$top"; mark end; exit 0; }
        cd -- "$top" || { mark nofolder; mark end; exit 0; }
        \(filterGuard)
        mark top; printf '%s' "$top"
        mark dirs; g rev-parse --path-format=absolute --absolute-git-dir --git-common-dir 2>/dev/null
        mark head; g rev-parse --verify --quiet --short HEAD 2>/dev/null
        mark branch; g symbolic-ref --quiet --short HEAD 2>/dev/null
        cands=$want
        def=$(g symbolic-ref --quiet --short refs/remotes/origin/HEAD 2>/dev/null)
        case $def in origin/?*) cands="$cands$nl$def$nl${def#origin/}";; esac
        cands="$cands${nl}origin/main${nl}origin/master${nl}main${nl}master"
        base=
        IFS=$nl
        for c in $cands; do
          [ -n "$c" ] || continue
          case $c in -*) continue;; esac
          if g rev-parse --verify --quiet "$c^{commit}" >/dev/null 2>&1; then base=$c; break; fi
        done
        IFS=$oldifs
        mark base; printf '%s' "$base"
        hashead=no
        g rev-parse --verify --quiet HEAD >/dev/null 2>&1 && hashead=yes
        compare=HEAD
        if [ "$hashead" = no ]; then
          compare=4b825dc642cb6eb9a060e54bf8d69288fbee4904
        else
          mark recent; g log --no-ext-diff --no-textconv --no-show-signature -n \(GitWorkingCopy.recentCommitLimit) \\
            --format='\(GitOutputParser.logFormat)' HEAD 2>/dev/null
        fi
        if [ "$hashead" = yes ] && [ -n "$base" ]; then
          mark counts; g rev-list --left-right --count "$base...HEAD" 2>/dev/null
          if [ "$scope" = allChanges ]; then
            mark log; g log --no-ext-diff --no-textconv --no-show-signature -n "$limit" \\
              --format='\(GitOutputParser.logFormat)' "$base..HEAD" 2>/dev/null
            mb=$(g merge-base "$base" HEAD 2>/dev/null) && [ -n "$mb" ] && compare=$mb
          fi
        fi
        mark compare; printf '%s' "$compare"
        mark names; g diff --no-ext-diff --no-textconv --ignore-submodules=dirty --name-status -z -M "$compare" 2>/dev/null
        mark namesexit; printf '%s' "$?"
        mark numstat; g diff --no-ext-diff --no-textconv --ignore-submodules=dirty --numstat -z -M "$compare" 2>/dev/null
        mark untracked; g ls-files --others --exclude-standard -z 2>/dev/null
        mark counted
        g ls-files --others --exclude-standard -z 2>/dev/null | tr '\\n\\000' '\\000\\n' | head -n \(newFileCap) \\
          | tr '\\n\\000' '\\000\\n' | xargs -0 /bin/sh -c '
          for f; do
            [ -f "$f" ] && [ ! -h "$f" ] || continue
            s=$(wc -c < "$f" 2>/dev/null) || continue
            s=$((s + 0))
            if [ "$s" -eq 0 ]; then n=0
            elif [ "$s" -gt \(newFileCountLimit) ]; then continue
            else n=$(grep -c -I "" -- "$f" 2>/dev/null); [ "${n:-0}" -gt 0 ] || continue
            fi
            printf "%s\\t%s\\000" "$n" "$f"
          done' sh 2>/dev/null
        mark end
        """
    }

    /// `$1` folder, `$2` the mark, `$3` compare-to or `untracked`, then the paths.
    static var diffScript: String {
        """
        \(preamble)
        dir=$1 m=$2 compare=$3
        shift 3
        mark begin
        cd -- "$dir" 2>/dev/null || { mark nofolder; mark end; exit 0; }
        top=$(g rev-parse --show-toplevel 2>&1) || { mark notrepo; printf '%s' "$top"; mark end; exit 0; }
        cd -- "$top" || { mark nofolder; mark end; exit 0; }
        \(filterGuard)
        mark diff
        if [ "$compare" = untracked ]; then
          g diff --no-ext-diff --no-textconv --no-color --no-index -- /dev/null "$1" 2>/dev/null | head -c \(diffByteLimit)
        else
          g diff --no-ext-diff --no-textconv --ignore-submodules=dirty --no-color -M "$compare" -- "$@" 2>/dev/null | head -c \(diffByteLimit)
        fi
        mark end
        """
    }

    /// The command line the remote login shell runs: `/bin/sh -c` with the
    /// script and its arguments, each one quoted.
    static func remoteCommand(script: String, arguments: [String]) -> String {
        (["/bin/sh", "-c", script, "devmate-changes"] + arguments).map(RemoteShell.quote).joined(separator: " ")
    }

    /// ssh's arguments for `checkout`: batch mode so it never asks, a short
    /// connect timeout, keep-alives so a Mac that goes to sleep mid-answer is
    /// noticed, no forwarding and no terminal. Nil for an alias or folder that
    /// is never handed to ssh.
    public static func sshArguments(for checkout: RemoteCheckout, remoteCommand: String, connectTimeout: Int = 5) -> [String]? {
        guard RemoteCheckout.isValidAlias(checkout.alias), RemoteCheckout.isValidFolder(checkout.folder) else { return nil }
        return ["-o", "BatchMode=yes", "-o", "ConnectTimeout=\(connectTimeout)",
                "-o", "ServerAliveInterval=5", "-o", "ServerAliveCountMax=2",
                "-o", "ClearAllForwardings=yes", "-o", "RequestTTY=no", "-o", "StrictHostKeyChecking=yes"]
            + checkout.connectionOptions
            + ["-T", "--", checkout.alias, remoteCommand]
    }

    /// The listing command for `checkout`.
    public static func listingArguments(for checkout: RemoteCheckout, scope: ChangeScope, base: String?, mark: String,
                                        commitLimit: Int = 100) -> [String]? {
        if let base, !RemoteCheckout.isValidBase(base) { return nil }
        let command = remoteCommand(script: listingScript,
                                    arguments: [checkout.folder, scope.rawValue, base ?? "", mark, String(max(1, commitLimit))])
        return sshArguments(for: checkout, remoteCommand: command)
    }

    /// The diff command for one file, or nil for a path that is never handed over.
    public static func diffArguments(for checkout: RemoteCheckout, file: ChangedFile, compareTo: String?, mark: String) -> [String]? {
        let paths = [file.path] + (file.status == .untracked ? [] : (file.oldPath.map { [$0] } ?? []))
        guard paths.allSatisfy(isSafeRelativePath) else { return nil }
        let compare: String
        if file.status == .untracked {
            compare = "untracked"
        } else {
            let value = compareTo ?? "HEAD"
            guard isCompareRef(value) else { return nil }
            compare = value
        }
        return sshArguments(for: checkout, remoteCommand: remoteCommand(script: diffScript,
                                                                         arguments: [checkout.folder, mark, compare] + paths))
    }

    /// A path inside the checkout: relative, no `..`, nothing in `.git`, no control characters.
    static func isSafeRelativePath(_ path: String) -> Bool {
        guard !path.isEmpty, !path.hasPrefix("/"), !path.hasPrefix("-"), path.count <= 4096,
              !path.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else { return false }
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        return !parts.contains { $0 == ".." || $0.lowercased() == ".git" }
    }

    /// What a diff may start from: `HEAD` or a full or short object name.
    static func isCompareRef(_ value: String) -> Bool {
        if value == "HEAD" { return true }
        return (7...64).contains(value.count) && value.allSatisfy { $0.isHexDigit && ($0.isNumber || $0.isLowercase) }
    }

    /// A fresh mark, so no file name or commit subject can fake a section.
    public static func newMark() -> String { "devmate-" + UUID().uuidString.lowercased() }

    /// The sections of an answer by name, or nil without both `begin` and `end`.
    static func sections(_ output: String, mark: String) -> [String: String]? {
        let separator = "\n" + mark + ":"
        let pieces = output.components(separatedBy: separator)
        guard pieces.count >= 3 else { return nil }
        var sections: [String: String] = [:]
        for piece in pieces.dropFirst() {
            guard let newline = piece.firstIndex(of: "\n") else { return nil }
            let name = String(piece[..<newline])
            guard sections[name] == nil else { return nil }
            sections[name] = String(piece[piece.index(after: newline)...])
        }
        guard sections["begin"] != nil, sections["end"] != nil else { return nil }
        return sections
    }

    enum Answer: Equatable {
        case changes(BranchChanges)
        case noFolder
        case notRepository(String)
        case refused
    }

    /// Reads the listing script's answer into the same `BranchChanges` a
    /// local read gives. Nil when it is cut short or out of shape.
    static func parseListing(_ output: String, mark: String, scope: ChangeScope, withheld: WithheldPaths = .none) -> Answer? {
        guard let s = sections(output, mark: mark) else { return nil }
        if s["nofolder"] != nil { return .noFolder }
        if s["refused"] != nil { return .refused }
        if let message = s["notrepo"] { return .notRepository(message.trimmingCharacters(in: .whitespacesAndNewlines)) }
        func text(_ name: String) -> String? {
            s[name].map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        }
        guard let root = text("top"), root.hasPrefix("/"), let compare = text("compare"), !compare.isEmpty,
              let names = s["names"], text("namesexit") == "0" else { return nil }
        var result = BranchChanges(scope: scope, root: root)
        let dirs = (text("dirs") ?? "").split(separator: "\n").map(String.init)
        if dirs.count == 2 {
            let common = URL(fileURLWithPath: dirs[1]).standardizedFileURL
            if common.lastPathComponent == ".git" { result.repoName = common.deletingLastPathComponent().lastPathComponent }
            if URL(fileURLWithPath: dirs[0]).standardizedFileURL.path != common.path {
                result.worktreeName = (root as NSString).lastPathComponent
            }
        }
        result.headShort = text("head").flatMap { $0.isEmpty ? nil : $0 }
        result.branch = text("branch").flatMap { $0.isEmpty ? nil : $0 }
        result.base = text("base").flatMap { $0.isEmpty ? nil : $0 }
        result.compareTo = compare
        if let counts = text("counts") {
            let parts = counts.split(whereSeparator: \.isWhitespace).compactMap { Int($0) }
            if parts.count == 2 { (result.behind, result.ahead) = (parts[0], parts[1]) }
        }
        if scope == .allChanges, let log = s["log"] { result.commits = GitOutputParser.log(log) }
        if let recent = s["recent"] { result.recentCommits = GitOutputParser.log(recent) }

        let counts = ChangeParser.numstat(s["numstat"] ?? "")
        var files = ChangeParser.nameStatus(names).map { file -> ChangedFile in
            var file = file
            if let found = counts[file.path] { (file.insertions, file.deletions) = found }
            return file
        }
        let known = Set(files.map(\.path))
        let untracked = ChangeParser.newFiles(s["untracked"] ?? "", known: known)
        var lineCounts: [String: Int] = [:]
        for field in (s["counted"] ?? "").split(separator: "\0") {
            guard let tab = field.firstIndex(of: "\t"), let n = Int(field[..<tab]) else { continue }
            lineCounts[String(field[field.index(after: tab)...])] = n
        }
        for path in untracked.prefix(newFileCap) {
            let lines = lineCounts[path]
            files.append(ChangedFile(path: path, status: .untracked, insertions: lines, deletions: lines.map { _ in 0 }))
        }
        result.omittedNewFiles = max(0, untracked.count - newFileCap)
        files.removeAll { withheld.withholds($0.path) || ($0.oldPath.map(withheld.withholds) ?? false) }
        result.files = files.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
        return .changes(result)
    }

    enum DiffAnswer: Equatable {
        case text(String)
        case noFolder
        case notRepository
        case refused
    }

    /// The diff script's answer, or nil when it is cut short.
    static func parseDiff(_ output: String, mark: String) -> DiffAnswer? {
        guard let s = sections(output, mark: mark) else { return nil }
        if s["nofolder"] != nil { return .noFolder }
        if s["refused"] != nil { return .refused }
        if s["notrepo"] != nil { return .notRepository }
        return s["diff"].map { .text($0) }
    }
}

/// Runs a command with hard limits: a deadline, a cap on what it may print,
/// and reading that stops shortly after the process exits even if something
/// it started (an ssh connection master) still holds the pipe open.
public enum BoundedCommand {
    public struct Output: Sendable {
        public var status: Int32
        public var stdout: Data
        public var stderr: String
        public var timedOut: Bool
    }

    public static func run(_ executable: String, _ arguments: [String], timeout: TimeInterval, limit: Int) -> Output? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        let out = Pipe(), err = Pipe()
        process.standardOutput = out
        process.standardError = err
        defer {
            try? out.fileHandleForReading.close()
            try? err.fileHandleForReading.close()
        }
        do { try process.run() } catch { return nil }
        let timedOut = Flag()
        let deadline = DispatchWorkItem {
            guard process.isRunning else { return }
            timedOut.set()
            end(process)
        }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout, execute: deadline)
        let errorBox = Box()
        let group = DispatchGroup()
        group.enter()
        DispatchQueue.global(qos: .utility).async {
            errorBox.data = drain(err.fileHandleForReading, limit: 16 * 1024, process: process, until: Date().addingTimeInterval(timeout + 4)) {}
            group.leave()
        }
        var over = false
        let data = drain(out.fileHandleForReading, limit: limit, process: process, until: Date().addingTimeInterval(timeout + 4)) {
            over = true
            end(process)
        }
        process.waitUntilExit()
        group.wait()
        deadline.cancel()
        if over { return nil }
        return Output(status: process.terminationStatus, stdout: data,
                      stderr: String(decoding: errorBox.data, as: UTF8.self), timedOut: timedOut.value)
    }

    private final class Box: @unchecked Sendable { var data = Data() }
    private final class Flag: @unchecked Sendable {
        private let lock = NSLock()
        private var stored = false
        func set() { lock.withLock { stored = true } }
        var value: Bool { lock.withLock { stored } }
    }

    static func end(_ process: Process) {
        guard process.isRunning else { return }
        process.terminate()
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 2) {
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
        }
    }

    /// Reads to the end, at most `limit` bytes, and stops a second after the
    /// process exits or at `until`, whichever comes first.
    static func drain(_ handle: FileHandle, limit: Int, process: Process, until: Date, exceeded: () -> Void) -> Data {
        var data = Data()
        let fd = handle.fileDescriptor
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        var exitedAt: Date?
        while true {
            var poller = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let ready = poll(&poller, 1, 200)
            if ready < 0 { if errno == EINTR { continue }; break }
            if ready == 0 {
                let now = Date()
                if now >= until { break }
                if !process.isRunning {
                    if let exitedAt, now.timeIntervalSince(exitedAt) >= 1 { break }
                    if exitedAt == nil { exitedAt = now }
                }
                continue
            }
            let count = buffer.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
            if count < 0, errno == EINTR || errno == EAGAIN { continue }
            if count <= 0 { break }
            if data.count + count > limit {
                exceeded()
                break
            }
            data.append(contentsOf: buffer[0..<count])
        }
        return data
    }
}

/// Reads a checkout on another Mac: one ssh call for the whole listing, one
/// for a file's diff. Runs off the main thread with hard time limits.
public struct RemoteGitReader: Sendable {
    public var checkout: RemoteCheckout
    public var withheld: WithheldPaths
    public var ssh: String
    /// The whole answer's deadline, connection included.
    public var timeout: TimeInterval
    /// For tests: runs the command line the remote shell would get, here.
    var transport: (@Sendable (_ arguments: [String], _ timeout: TimeInterval, _ limit: Int) -> BoundedCommand.Output?)?

    public init(checkout: RemoteCheckout, withheld: WithheldPaths = .none, ssh: String = "/usr/bin/ssh", timeout: TimeInterval = 20) {
        self.checkout = checkout
        self.withheld = withheld
        self.ssh = ssh
        self.timeout = timeout
    }

    public func branchChanges(scope: ChangeScope, base: String? = nil, commitLimit: Int = 100) async throws -> BranchChanges {
        let mark = RemoteChangesScript.newMark()
        guard let arguments = RemoteChangesScript.listingArguments(for: checkout, scope: scope, base: base, mark: mark,
                                                                   commitLimit: commitLimit) else {
            throw RemoteChangesError.refused("This Mac or folder cannot be read over ssh.")
        }
        let output = try await run(arguments, limit: RemoteChangesScript.listingByteLimit)
        switch RemoteChangesScript.parseListing(output, mark: mark, scope: scope, withheld: withheld) {
        case .changes(let changes): return changes
        case .noFolder: throw RemoteChangesError.noFolder(checkout.folder)
        case .notRepository: throw RepoError.notAGitRepository(checkout.folder)
        case .refused: throw RemoteChangesError.refused("This repository sets a filter that cannot be turned off safely.")
        case nil: throw RemoteChangesError.incomplete(checkout.displayName)
        }
    }

    public func diff(of file: ChangedFile, in changes: BranchChanges) async throws -> String {
        if withheld.withholds(file.path) { throw RepoError.withheld(file.path) }
        let mark = RemoteChangesScript.newMark()
        var target = checkout
        target.folder = changes.root
        guard let arguments = RemoteChangesScript.diffArguments(for: target, file: file, compareTo: changes.compareTo, mark: mark) else {
            throw RepoError.pathOutsideRepository(file.path)
        }
        let output = try await run(arguments, limit: RemoteChangesScript.diffByteLimit + 64 * 1024)
        switch RemoteChangesScript.parseDiff(output, mark: mark) {
        case .text(let text): return text
        case .noFolder: throw RemoteChangesError.noFolder(changes.root)
        case .notRepository: throw RepoError.notAGitRepository(changes.root)
        case .refused: throw RemoteChangesError.refused("This repository sets a filter that cannot be turned off safely.")
        case nil: throw RemoteChangesError.incomplete(checkout.displayName)
        }
    }

    private func run(_ arguments: [String], limit: Int) async throws -> String {
        let ssh = ssh, timeout = timeout, transport = transport, name = checkout.displayName
        let output = await withCheckedContinuation { (continuation: CheckedContinuation<BoundedCommand.Output?, Never>) in
            DispatchQueue.global(qos: .userInitiated).async {
                if let transport {
                    continuation.resume(returning: transport(arguments, timeout, limit))
                } else {
                    continuation.resume(returning: BoundedCommand.run(ssh, arguments, timeout: timeout, limit: limit))
                }
            }
        }
        guard let output else { throw RemoteChangesError.incomplete(name) }
        if output.timedOut { throw RemoteChangesError.unreachable(host: name, detail: "It did not answer in time.") }
        // ssh reports its own failures, such as no route or a refused key, as 255.
        if output.status == 255 {
            throw RemoteChangesError.unreachable(host: name, detail: Self.firstLine(output.stderr))
        }
        return String(decoding: output.stdout, as: UTF8.self)
    }

    static func firstLine(_ text: String) -> String {
        text.split(whereSeparator: \.isNewline).first.map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) } ?? ""
    }
}
