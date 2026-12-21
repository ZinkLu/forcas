import Darwin
import Foundation
import OrcaProtocol

/// SSH aliases have no Orca RPC endpoint. Pass one fixed program and a JSON request on stdin.
/// Every path component is resolved relative to an open directory without following symlinks.
public struct SSHFileTransport: WorkspaceFileTransport {
  private let alias: String
  private let root: String
  public init?(alias: String, root: String = "~") {
    guard SSHHost.isSafeAlias(alias), root == "~" || (root.hasPrefix("/") && !root.contains("\0")) else {
      return nil
    }
    self.alias = alias
    self.root = root
  }

  public func list(_ path: [String]) async throws -> [OrcaFileEntry] {
    let response = try await request("list_dir", path)
    guard let entries = try JSONValue.decode(from: response).arrayValue else {
      throw OrcaFileProblem.unavailable
    }
    return entries.compactMap(OrcaFileEntry.init)
  }
  public func stat(_ path: [String]) async throws -> OrcaFileInfo {
    let data = try await request("stat", path)
    return try OrcaFileInfo(JSONValue.decode(from: data))
  }
  public func data(_ path: [String], size: Int) async throws -> Data {
    guard size >= 0, size <= 268_435_456 else { throw OrcaFileProblem.large }
    let data = try await request("read", path, fields: ["size": .int(Int64(size))], limit: size)
    guard data.count == size else { throw OrcaFileProblem.changed }
    return data
  }
  public func status() async throws -> [String: String] {
    let data = try await request("git_status", [])
    let changes = try JSONValue.decode(from: data).objectValue ?? [:]
    return changes.compactMapValues { $0.stringValue }
  }
  public func search(_ query: String) async throws -> [String] {
    let data = try await request("search", [], fields: ["query": .string(String(query.prefix(256)))])
    return try JSONValue.decode(from: data).stringArrayValue ?? []
  }
  public func original(_ path: [String]) async throws -> String? {
    let data = try await request("original", path)
    return String(data: data, encoding: .utf8)
  }
  public func save(_ path: [String], baseline: String, content: String) async throws {
    guard baseline.utf8.count <= 8_388_608, content.utf8.count <= 8_388_608 else {
      throw OrcaFileProblem.large
    }
    _ = try await request("save", path, fields: ["baseline": .string(baseline), "text": .string(content)])
  }

  private func request(
    _ operation: String, _ path: [String], fields: [String: JSONValue] = [:], limit: Int = 8_388_608
  ) async throws -> Data {
    guard path.allSatisfy(OrcaFileClient.valid), path.count <= 128,
      !path.isEmpty || ["list_dir", "git_status", "search"].contains(operation)
    else { throw OrcaFileProblem.invalidPath }
    var params = fields
    params["operation"] = .string(operation)
    params["path"] = .array(path.map(JSONValue.string))
    params["root"] = .string(root)
    let input = try JSONEncoder().encode(params)
    let command = "python3 -c '" + Self.program.replacingOccurrences(of: "'", with: "'\\''") + "'"
    return try await Self.exchange(
      executable: "/usr/bin/ssh",
      arguments: Self.sshArguments(alias: alias, command: command),
      input: input, limit: limit)
  }

  /// OpenSSH `%C` expands to a 40-char hash plus a 17-char temporary suffix during master creation.
  /// Keep the private `0700` control directory short enough to stay under macOS's 104-byte `sun_path` cap.
  nonisolated static func controlSocketPath(
    directory: String = "/tmp/forcas-ssh-\(Darwin.getuid())"
  ) -> String? {
    guard directory.utf8.count + 58 < 104 else { return nil }
    var info = Darwin.stat()
    if Darwin.lstat(directory, &info) != 0 {
      guard Darwin.mkdir(directory, 0o700) == 0 || errno == EEXIST else { return nil }
      guard Darwin.lstat(directory, &info) == 0 else { return nil }
    }
    guard (info.st_mode & S_IFMT) == S_IFDIR, info.st_uid == Darwin.getuid() else { return nil }
    if (info.st_mode & 0o777) != 0o700 {
      guard Darwin.chmod(directory, 0o700) == 0 else { return nil }
    }
    return directory + "/%C"
  }

  nonisolated static func sshArguments(
    alias: String, command: String, controlPath: String? = controlSocketPath()
  ) -> [String] {
    var args = [
      "-T", "-o", "BatchMode=yes", "-o", "ConnectTimeout=8", "-o", "ClearAllForwardings=yes",
      "-o", "PermitLocalCommand=no"
    ]
    if let controlPath {
      args += [
        "-o", "ControlMaster=auto",
        "-o", "ControlPersist=60",
        "-o", "ControlPath=\(controlPath)"
      ]
    }
    args += ["--", alias, command]
    return args
  }

  /// Unlinked temporary descriptors avoid both pipe deadlocks and retained copies of file contents.
  nonisolated static func exchange(executable: String, arguments: [String], input: Data, limit: Int)
    async throws -> Data
  {
    func scratch() throws -> FileHandle {
      let path = FileManager.default.temporaryDirectory.appendingPathComponent("forcas-\(UUID().uuidString)")
      let fd = Darwin.open(path.path, O_RDWR | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
      guard fd >= 0 else { throw OrcaFileProblem.unavailable }
      Darwin.unlink(path.path)
      return FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    }
    try Task.checkCancellation()
    let request = try scratch()
    let response = try scratch()
    try request.write(contentsOf: input)
    try request.seek(toOffset: 0)
    let process = Process()
    process.executableURL = URL(fileURLWithPath: executable)
    process.arguments = arguments
    process.standardInput = request
    process.standardOutput = response
    process.standardError = FileHandle.nullDevice
    try process.run()
    let deadline = ContinuousClock.now.advanced(by: .seconds(75))
    do {
      while process.isRunning {
        try Task.checkCancellation()
        var info = Darwin.stat()
        guard fstat(response.fileDescriptor, &info) == 0, info.st_size <= limit else {
          throw OrcaFileProblem.large
        }
        guard ContinuousClock.now < deadline else { throw OrcaRpcError.timeout }
        try await Task.sleep(for: .milliseconds(35))
      }
    } catch {
      if process.isRunning { process.terminate() }
      throw error
    }
    guard process.terminationStatus == 0 else {
      if process.terminationStatus == 73 { throw OrcaFileProblem.changed }
      throw OrcaFileProblem.unavailable
    }
    try response.seek(toOffset: 0)
    let data = try response.read(upToCount: limit + 1) ?? Data()
    guard data.count <= limit else { throw OrcaFileProblem.large }
    return data
  }

  static let program = #"""
    import sys, os, json, stat, subprocess, secrets
    req = json.load(sys.stdin)
    op = req["operation"]
    parts = req["path"]
    if not all(isinstance(p, str) and p not in ("", ".", "..") and "/" not in p and "\0" not in p for p in parts):
        sys.exit(2)
    root = os.path.expanduser(req["root"])
    os.chdir(root)
    folder = os.open(".", os.O_RDONLY | os.O_DIRECTORY)
    for part in (parts if op == "list_dir" else parts[:-1]):
        fd = os.open(part, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=folder)
        os.close(folder)
        folder = fd
    def emit(data):
        print(json.dumps(data, ensure_ascii=True))
    def git(*args):
        return subprocess.check_output(["git", "--no-optional-locks", *args], stderr=subprocess.DEVNULL)
    if op == "list_dir":
        entries = []
        for name in os.listdir(folder):
            try:
                info = os.stat(name, dir_fd=folder, follow_symlinks=False)
                name.encode("utf-8")
            except (OSError, UnicodeError):
                continue
            if stat.S_ISDIR(info.st_mode) or stat.S_ISREG(info.st_mode):
                entries.append(dict(name=name, isDirectory=stat.S_ISDIR(info.st_mode), isSymlink=False))
        emit(entries)
    elif op == "search":
        matches = []
        budget = 25000
        query = req["query"].casefold()
        for directory, dirs, files, fd in os.fwalk(".", follow_symlinks=False):
            dirs[:] = [d for d in dirs if d not in (".git", ".build", "node_modules")]
            budget -= len(dirs) + len(files)
            for name in files:
                rel = os.path.relpath(os.path.join(directory, name))
                label = iter(rel.casefold())
                if not all(c in label for c in query):
                    continue
                try:
                    rel.encode("utf-8")
                    if stat.S_ISREG(os.stat(name, dir_fd=fd, follow_symlinks=False).st_mode):
                        matches.append(rel)
                except (OSError, UnicodeError):
                    continue
                if len(matches) >= 32:
                    break
            if len(matches) >= 32 or budget <= 0:
                break
        emit(matches)
    elif op == "git_status":
        changes = {}
        try:
            raw = git("status", "--porcelain=v1", "-z", "--no-renames", "--untracked-files=all")
            prefix = git("rev-parse", "--show-prefix").decode().rstrip("\n")
            for entry in raw.split(b"\0"):
                if len(entry) < 4:
                    continue
                path = os.fsdecode(entry[3:])
                if path.startswith(prefix):
                    changes[path[len(prefix):]] = "A" if entry[:2] == b"??" or b"A" in entry[:2] else "M"
        except (OSError, subprocess.CalledProcessError):
            pass
        emit(changes)
    elif op == "original":
        sys.stdout.buffer.write(git("show", "HEAD:./" + "/".join(parts)))
    else:
        name = parts[-1]
        fd = os.open(name, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=folder)
        info = os.fstat(fd)
        if not stat.S_ISREG(info.st_mode):
            sys.exit(2)
        if op == "stat":
            emit(dict(size=info.st_size, mtime=info.st_mtime, ctime=info.st_ctime,
                      sha=str(info.st_ino)+"-"+str(info.st_mtime_ns), isDirectory=False))
        elif op == "read":
            if info.st_size != req["size"]:
                sys.exit(73)
            with os.fdopen(fd, "rb") as f:
                while True:
                    chunk = f.read(524288)
                    if not chunk:
                        break
                    sys.stdout.buffer.write(chunk)
        elif op == "save":
            import fcntl
            fcntl.flock(fd, fcntl.LOCK_EX)
            with os.fdopen(fd, "rb", closefd=False) as f:
                if f.read(8388609) != req["baseline"].encode():
                    sys.exit(73)
            tmp = ".forcas-" + secrets.token_hex(12)
            out = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600, dir_fd=folder)
            try:
                with os.fdopen(out, "wb") as f:
                    f.write(req["text"].encode())
                    os.fchmod(f.fileno(), stat.S_IMODE(info.st_mode) & 0o777)
                    f.flush()
                    os.fsync(f.fileno())
                current = os.stat(name, dir_fd=folder, follow_symlinks=False)
                if (current.st_ino, current.st_mtime_ns, current.st_ctime_ns) != (info.st_ino, info.st_mtime_ns, info.st_ctime_ns):
                    sys.exit(73)
                os.replace(tmp, name, src_dir_fd=folder, dst_dir_fd=folder)
            finally:
                try:
                    os.unlink(tmp, dir_fd=folder)
                except FileNotFoundError:
                    pass
        else:
            sys.exit(2)
    """#
}
