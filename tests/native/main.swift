// Checks for MultiSub/Shared, the Swift code the app and the extension both
// run. native.test.js builds this file together with those sources.

import Foundation

var passed = 0
var failed = 0

struct CheckFailed: Error, CustomStringConvertible {
    let description: String
}

func test(_ name: String, _ body: () throws -> Void) {
    do {
        try body()
        passed += 1
        print("ok   \(name)")
    } catch {
        failed += 1
        print("FAIL \(name)\n     \(error)")
    }
}

func expect<T: Equatable>(_ got: T, _ want: T, _ what: String = "", line: Int = #line) throws {
    guard got != want else { return }
    throw CheckFailed(description: "line \(line): \(what.isEmpty ? "" : what + ": ")got \(got), want \(want)")
}

// MARK: - Downloaded models

let fm = FileManager.default
let modelsRoot = fm.temporaryDirectory.appendingPathComponent("multisub-native-\(UUID().uuidString)", isDirectory: true)

/// Lays a snapshot out the way `HubCache.storeFile` does: the content in
/// `blobs/`, a relative link to it in `snapshots/<commit>/`. A `dangling`
/// file's blob is never written.
func snapshot(_ id: String, _ commit: String, _ files: [String],
              dangling: Set<String> = [], refMain: Bool = false, in root: URL = modelsRoot) throws {
    let repo = MultiSubPaths.modelRepoDirectory(for: id, in: root)
    let snap = repo.appendingPathComponent("snapshots/\(commit)", isDirectory: true)
    try fm.createDirectory(at: snap, withIntermediateDirectories: true)
    try fm.createDirectory(at: repo.appendingPathComponent("blobs"), withIntermediateDirectories: true)
    for file in files {
        let blob = "\(commit)-\(file)"
        if !dangling.contains(file) {
            try Data("x".utf8).write(to: repo.appendingPathComponent("blobs/\(blob)"))
        }
        try fm.createSymbolicLink(atPath: snap.appendingPathComponent(file).path,
                                  withDestinationPath: "../../blobs/\(blob)")
    }
    if refMain {
        try fm.createDirectory(at: repo.appendingPathComponent("refs"), withIntermediateDirectories: true)
        try commit.write(to: repo.appendingPathComponent("refs/main"), atomically: true, encoding: .utf8)
    }
}

func downloaded(_ id: String) -> String? {
    MultiSubPaths.modelSnapshotDirectory(for: id, in: modelsRoot)?.lastPathComponent
}

/// What the Hugging Face tree lists for a catalog Gemma repo, in the order
/// `ModelDownloader` stores the files.
let gemmaFiles = ["chat_template.jinja", "config.json", "generation_config.json",
                  "model-00001-of-00002.safetensors", "model-00002-of-00002.safetensors",
                  "model.safetensors.index.json", "processor_config.json",
                  "tokenizer.json", "tokenizer_config.json"]
let basics = ["config.json", "tokenizer.json", "tokenizer_config.json"]

test("a download cut short before its last file (tokenizer_config.json) isn't downloaded") {
    try MultiSubPaths.recordExpectedFiles(gemmaFiles, modelID: "t/cut-last", commit: "c1", in: modelsRoot)
    try snapshot("t/cut-last", "c1", Array(gemmaFiles.dropLast()), refMain: true)
    try expect(downloaded("t/cut-last"), nil)
}

test("every listed file stored: downloaded") {
    try MultiSubPaths.recordExpectedFiles(gemmaFiles, modelID: "t/whole", commit: "c1", in: modelsRoot)
    try snapshot("t/whole", "c1", gemmaFiles, refMain: true)
    try expect(downloaded("t/whole"), "c1")
}

test("cut short on any listed file, not only the ones loading reads first") {
    for missing in ["chat_template.jinja", "generation_config.json", "processor_config.json",
                    "model.safetensors.index.json"] {
        let id = "t/cut-\(missing)"
        try MultiSubPaths.recordExpectedFiles(gemmaFiles, modelID: id, commit: "c1", in: modelsRoot)
        try snapshot(id, "c1", gemmaFiles.filter { $0 != missing }, refMain: true)
        try expect(downloaded(id), nil, missing)
    }
}

test("a listed file whose blob isn't there counts as missing") {
    try MultiSubPaths.recordExpectedFiles(gemmaFiles, modelID: "t/dangling-listed", commit: "c1", in: modelsRoot)
    try snapshot("t/dangling-listed", "c1", gemmaFiles, dangling: ["generation_config.json"], refMain: true)
    try expect(downloaded("t/dangling-listed"), nil)
}

test("the list sits beside snapshots/, so the snapshot folder holds only the repo's files") {
    let snap = try unwrap(MultiSubPaths.modelSnapshotDirectory(for: "t/whole", in: modelsRoot))
    try expect(try fm.contentsOfDirectory(atPath: snap.path).sorted(), gemmaFiles.sorted())
}

test("a list that can't be read doesn't count as complete") {
    try snapshot("t/garbled", "c1", gemmaFiles, refMain: true)
    let list = MultiSubPaths.modelRepoDirectory(for: "t/garbled", in: modelsRoot)
        .appendingPathComponent(".multisub-expected-files/c1.json")
    try fm.createDirectory(at: list.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data("{\"files\":".utf8).write(to: list)
    try expect(downloaded("t/garbled"), nil)
}

test("a list only speaks for its own commit") {
    try MultiSubPaths.recordExpectedFiles(gemmaFiles, modelID: "t/two-commits", commit: "new", in: modelsRoot)
    try snapshot("t/two-commits", "new", Array(gemmaFiles.prefix(4)), refMain: true)
    try MultiSubPaths.recordExpectedFiles(gemmaFiles, modelID: "t/two-commits", commit: "old", in: modelsRoot)
    try snapshot("t/two-commits", "old", gemmaFiles)
    try expect(downloaded("t/two-commits"), "old", "refs/main's download is unfinished, the older one is whole")
}

test("recordExpectedFiles takes a commit only as one file name") {
    for commit in ["", ".", "..", "../x", "a/b"] {
        do {
            try MultiSubPaths.recordExpectedFiles(gemmaFiles, modelID: "t/bad-commit", commit: commit, in: modelsRoot)
            throw CheckFailed(description: "accepted \(commit.debugDescription)")
        } catch is CocoaError {}
    }
}

test("no list (an older build's download, or files put there by hand) needs tokenizer_config.json") {
    try snapshot("t/old-cut-last", "c1", Array(gemmaFiles.dropLast()), refMain: true)
    try expect(downloaded("t/old-cut-last"), nil)
    try snapshot("t/old-whole", "c1", gemmaFiles, refMain: true)
    try expect(downloaded("t/old-whole"), "c1")
}

test("no list: config.json, tokenizer.json and every shard are needed") {
    try snapshot("t/single", "c1", basics + ["model.safetensors"])
    try expect(downloaded("t/single"), "c1", "one weights file")
    try snapshot("t/missing-shard", "c1", basics + ["model-00001-of-00003.safetensors",
                                                    "model-00003-of-00003.safetensors"])
    try expect(downloaded("t/missing-shard"), nil, "a missing shard")
    try snapshot("t/no-tokenizer", "c1", ["config.json", "tokenizer_config.json", "model.safetensors"])
    try expect(downloaded("t/no-tokenizer"), nil, "no tokenizer.json")
    try snapshot("t/no-weights", "c1", basics)
    try expect(downloaded("t/no-weights"), nil, "no weights")
    try snapshot("t/dangling-weights", "c1", basics + ["model.safetensors"], dangling: ["model.safetensors"])
    try expect(downloaded("t/dangling-weights"), nil, "weights linking to a missing blob")
    try expect(downloaded("t/nothing-here"), nil, "no folder at all")
}

test("the snapshot refs/main names is tried first") {
    try snapshot("t/prefers-main", "aaa", basics + ["model.safetensors"])
    try snapshot("t/prefers-main", "zzz", basics + ["model.safetensors"], refMain: true)
    try expect(downloaded("t/prefers-main"), "zzz")
}

/// Writes `bytes` bytes to `url`, creating its folder.
func write(_ bytes: Int, to url: URL) throws {
    try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(repeating: 0x78, count: bytes).write(to: url)
}

test("models on disk: downloaded ones and ones a download cut short, not empty folders") {
    let root = modelsRoot.appendingPathComponent("listing", isDirectory: true)
    try MultiSubPaths.recordExpectedFiles(gemmaFiles, modelID: "org/whole", commit: "c1", in: root)
    try snapshot("org/whole", "c1", gemmaFiles, refMain: true, in: root)
    // One shard of two stored, then the app quit.
    try MultiSubPaths.recordExpectedFiles(gemmaFiles, modelID: "org/cut-short", commit: "c1", in: root)
    try snapshot("org/cut-short", "c1", Array(gemmaFiles.prefix(4)), refMain: true, in: root)
    // Cut short before any data arrived: only the list is there, nothing
    // to resume from or to get back.
    try MultiSubPaths.recordExpectedFiles(gemmaFiles, modelID: "org/list-only", commit: "c1", in: root)
    // Its repo folder deleted in Finder, the file in flight still waiting.
    try write(4096, to: MultiSubPaths.modelPartialDirectory(for: "org/partial-only", in: root)
        .appendingPathComponent("e1.partial"))
    // A file in flight with no bytes yet.
    try write(0, to: MultiSubPaths.modelPartialDirectory(for: "org/empty-partial", in: root)
        .appendingPathComponent("e1.partial"))
    try fm.createDirectory(at: MultiSubPaths.modelRepoDirectory(for: "org/empty", in: root)
        .appendingPathComponent("snapshots/c1"), withIntermediateDirectories: true)
    try fm.createDirectory(at: root.appendingPathComponent(".download-tmp/x"), withIntermediateDirectories: true)
    // An older build's per-attempt folder: not a model.
    try write(10, to: root.appendingPathComponent(".download-tmp/\(UUID().uuidString)/e1.partial"))
    try fm.createDirectory(at: root.appendingPathComponent("not-a-model"), withIntermediateDirectories: true)
    try Data("x".utf8).write(to: root.appendingPathComponent("not-a-model/file"))

    try expect(MultiSubPaths.modelIDsOnDisk(in: root), ["org/cut-short", "org/partial-only", "org/whole"])
    try expect(MultiSubPaths.modelSnapshotDirectory(for: "org/cut-short", in: root), nil, "cut short")
    try expect(MultiSubPaths.hasModelFiles(for: "org/cut-short", in: root), true, "cut short")
    try expect(MultiSubPaths.hasModelFiles(for: "org/partial-only", in: root), true, "partial folder only")
    try expect(MultiSubPaths.hasModelFiles(for: "org/list-only", in: root), false, "the list alone")
    try expect(MultiSubPaths.hasModelFiles(for: "org/empty-partial", in: root), false, "an empty partial file")
    try expect(MultiSubPaths.hasModelFiles(for: "org/empty", in: root), false, "empty folders")
    try expect(MultiSubPaths.hasModelFiles(for: "org/never", in: root), false, "no folder")
    try expect(MultiSubPaths.modelIDsOnDisk(in: root.appendingPathComponent("missing")), [], "no models folder")
}

// MARK: - Partial downloads

test("a model's partial folder is named like its repo folder, inside .download-tmp") {
    let root = URL(fileURLWithPath: "/models", isDirectory: true)
    func name(_ id: String) -> String {
        let dir = MultiSubPaths.modelPartialDirectory(for: id, in: root)
        return dir.deletingLastPathComponent().path == "/models/.download-tmp" ? dir.lastPathComponent : "outside: \(dir.path)"
    }
    try expect(name("mlx-community/gemma-4-e4b-it-4bit"), "mlx-community--gemma-4-e4b-it-4bit")
    try expect(name("Org_1/Model.v2"), "Org_1--Model.v2")
    try expect(name("org/a b:c"), "org--a_b_c", "anything but letters, digits, - _ . becomes _")
    for id in ["..", ".", "", "../x", ".hidden/x"] {
        let n = name(id)
        try expect(n.hasPrefix("_"), true, "\(id.debugDescription) -> \(n)")
    }
}

test("unfinished bytes: the repo folder's stored files plus the partial folder") {
    let root = modelsRoot.appendingPathComponent("unfinished", isDirectory: true)
    // Two small files stored (blobs plus links), the shard in flight half done.
    try MultiSubPaths.recordExpectedFiles(gemmaFiles, modelID: "org/both", commit: "c1", in: root)
    try snapshot("org/both", "c1", ["chat_template.jinja", "config.json"], refMain: true, in: root)
    try write(5000, to: MultiSubPaths.modelPartialDirectory(for: "org/both", in: root)
        .appendingPathComponent("e3.partial"))
    // blobs: 2 x 1 byte, refs/main: 2 bytes ("c1"); the list and the links aren't counted.
    try expect(MultiSubPaths.unfinishedDownloadBytes(for: "org/both", in: root), 5004)

    try MultiSubPaths.recordExpectedFiles(gemmaFiles, modelID: "org/repo-only", commit: "c1", in: root)
    try snapshot("org/repo-only", "c1", ["config.json"], refMain: true, in: root)
    try expect(MultiSubPaths.unfinishedDownloadBytes(for: "org/repo-only", in: root), 3, "partial folder deleted")

    try write(7000, to: MultiSubPaths.modelPartialDirectory(for: "org/partial-only", in: root)
        .appendingPathComponent("e1.partial"))
    try expect(MultiSubPaths.unfinishedDownloadBytes(for: "org/partial-only", in: root), 7000, "repo folder deleted")

    try MultiSubPaths.recordExpectedFiles(gemmaFiles, modelID: "org/list-only", commit: "c1", in: root)
    try write(0, to: MultiSubPaths.modelPartialDirectory(for: "org/list-only", in: root)
        .appendingPathComponent("e1.partial"))
    try write(6148, to: MultiSubPaths.modelRepoDirectory(for: "org/list-only", in: root)
        .appendingPathComponent(".DS_Store"))
    try expect(MultiSubPaths.unfinishedDownloadBytes(for: "org/list-only", in: root), 0,
               "the list, an empty partial and Finder's .DS_Store")

    try expect(MultiSubPaths.unfinishedDownloadBytes(for: "org/never", in: root), 0, "nothing at all")
}

test("removing a partial download deletes that model's partial folder only") {
    let root = modelsRoot.appendingPathComponent("remove-partial", isDirectory: true)
    let mine = MultiSubPaths.modelPartialDirectory(for: "org/mine", in: root)
    let other = MultiSubPaths.modelPartialDirectory(for: "org/other", in: root)
    try write(100, to: mine.appendingPathComponent("e1.partial"))
    try write(100, to: other.appendingPathComponent("e1.partial"))
    try snapshot("org/mine", "c1", ["config.json"], refMain: true, in: root)

    MultiSubPaths.removePartialDownload(for: "org/mine", in: root)
    try expect(fm.fileExists(atPath: mine.path), false, "its partial folder")
    try expect(fm.fileExists(atPath: other.appendingPathComponent("e1.partial").path), true, "another model's")
    try expect(fm.fileExists(atPath: MultiSubPaths.modelRepoDirectory(for: "org/mine", in: root).path), true,
               "the repo folder is the caller's to delete")
    try expect(MultiSubPaths.unfinishedDownloadBytes(for: "org/mine", in: root), 3, "only the stored file is left")
    // Nothing there: nothing happens.
    MultiSubPaths.removePartialDownload(for: "org/mine", in: root)
    MultiSubPaths.removePartialDownload(for: "org/never", in: root)
    try expect(fm.fileExists(atPath: MultiSubPaths.modelPartialRoot(in: root).path), true, ".download-tmp stays")
}

func unwrap<T>(_ value: T?, line: Int = #line) throws -> T {
    guard let value else { throw CheckFailed(description: "line \(line): unexpected nil") }
    return value
}

// MARK: - Writing a download

/// StreamingDownloadDelegate.swift reports an unexpected HTTP status as a
/// `ModelDownloader.DownloadError`. ModelDownloader.swift needs the Hugging
/// Face package, so the checks build this stand-in for it instead.
enum ModelDownloader {
    struct DownloadError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }
}

/// Hands `StreamingDownloadDelegate` a response and chunks the way
/// URLSession does, with no network: the task is never resumed.
final class FakeDownload {
    let session = URLSession(configuration: .ephemeral)
    let task: URLSessionDataTask
    let delegate: StreamingDownloadDelegate
    var result: Result<Void, Error>?

    init(to file: URL, resumeOffset: Int64 = 0) {
        task = session.dataTask(with: URL(string: "http://127.0.0.1:9/model.safetensors")!)
        delegate = StreamingDownloadDelegate(destination: file, resumeOffset: resumeOffset) { _ in }
        delegate.completion = { [unowned self] in self.result = $0 }
    }

    func respond(_ status: Int) -> URLSession.ResponseDisposition? {
        let response = HTTPURLResponse(url: task.originalRequest!.url!, statusCode: status,
                                       httpVersion: "HTTP/1.1", headerFields: nil)!
        var disposition: URLSession.ResponseDisposition?
        delegate.urlSession(session, dataTask: task, didReceive: response) { disposition = $0 }
        return disposition
    }

    func receive(_ data: Data) { delegate.urlSession(session, dataTask: task, didReceive: data) }

    func finish(_ error: Error?) throws -> Error? {
        delegate.urlSession(session, task: task, didCompleteWithError: error)
        session.invalidateAndCancel()
        switch try unwrap(result) {
        case .success: return nil
        case .failure(let error): return error
        }
    }
}

/// Runs `body` with files capped at `bytes`, so a write past that fails
/// (EFBIG) the way a write to a full disk does (ENOSPC). With the older
/// FileHandle calls that write raises an exception and this process
/// aborts; native.test.js then reports that the checks stopped early.
func withFileSizeLimit(_ bytes: rlim_t, _ body: () throws -> Void) rethrows {
    let handler = signal(SIGXFSZ, SIG_IGN)
    var saved = rlimit()
    getrlimit(RLIMIT_FSIZE, &saved)
    var capped = saved
    capped.rlim_cur = bytes
    setrlimit(RLIMIT_FSIZE, &capped)
    defer {
        setrlimit(RLIMIT_FSIZE, &saved)
        signal(SIGXFSZ, handler)
    }
    try body()
}

let downloadsRoot = modelsRoot.appendingPathComponent("streaming", isDirectory: true)
try? fm.createDirectory(at: downloadsRoot, withIntermediateDirectories: true)

test("a write that fails (a full disk) ends the download with that error, keeping the bytes before it") {
    let file = downloadsRoot.appendingPathComponent("cut.partial")
    let first = Data(repeating: 1, count: 600), second = Data(repeating: 2, count: 4096)
    let download = FakeDownload(to: file)
    try expect(download.respond(200), .allow)
    withFileSizeLimit(1024) {
        download.receive(first)
        download.receive(second)
        download.receive(Data(repeating: 3, count: 100))
    }
    try expect(download.task.state == .suspended, false, "the task is cancelled")
    let error = try unwrap(try download.finish(URLError(.cancelled)))
    try expect(error is DownloadWriteError, true, "reported instead of the cancellation: \(error)")
    let kept = try Data(contentsOf: file)
    try expect(kept.count >= first.count && kept.count <= 1024, true, "\(kept.count) bytes kept")
    try expect(kept, Data((first + second).prefix(kept.count)), "the file's first bytes, nothing after the failure")

    // Once there is room, 繼續下載 asks for the rest (206) and appends it.
    let resumed = FakeDownload(to: file, resumeOffset: Int64(kept.count))
    try expect(resumed.respond(206), .allow)
    resumed.receive(Data((first + second).dropFirst(kept.count)))
    try expect(try resumed.finish(nil) == nil, true, "resumed download succeeds")
    try expect(try Data(contentsOf: file), first + second)
}

test("a file that can't be opened ends the download with that error") {
    let download = FakeDownload(to: downloadsRoot.appendingPathComponent("missing-folder/x.partial"))
    try expect(download.respond(200), .cancel)
    let error = try unwrap(try download.finish(URLError(.cancelled)))
    try expect(error is DownloadWriteError, true, "\(error)")
}

test("a full disk says so; any other write error keeps Foundation's text") {
    let full = "磁碟空間不足，清出空間後再試一次"
    func wrapped(_ code: Int32) -> NSError {
        NSError(domain: NSCocoaErrorDomain, code: NSFileWriteUnknownError,
                userInfo: [NSUnderlyingErrorKey: NSError(domain: NSPOSIXErrorDomain, code: Int(code))])
    }
    // What `write(contentsOf:)` throws on a full disk.
    try expect(DownloadWriteError(underlying: CocoaError(.fileWriteOutOfSpace)).errorDescription, full)
    try expect(DownloadWriteError(underlying: wrapped(ENOSPC)).errorDescription, full)
    try expect(DownloadWriteError(underlying: POSIXError(.ENOSPC)).errorDescription, full)
    try expect(DownloadWriteError(underlying: POSIXError(.EDQUOT)).errorDescription, full, "over quota")
    try expect(DownloadWriteError(underlying: wrapped(EFBIG)).isOutOfSpace, false)
    try expect(DownloadWriteError(underlying: wrapped(EIO)).errorDescription, wrapped(EIO).localizedDescription)
}

try? fm.removeItem(at: modelsRoot)

// MARK: - Custom server addresses

let notHTTP = "API 網址格式不正確，請以 http:// 或 https:// 開頭。"
let notPlain = "API 網址格式不正確。主機名稱請用英文字母、數字、點或連字號，網址裡不要有帳號密碼（@）、反斜線或空白。"

let acceptedBaseURLs = [
    "http://localhost:1234/v1", "https://api.example.com/v1", "http://127.0.0.1:8080",
    "https://192.168.1.20:11434/v1/", "https://10.0.0.255/v1", "http://[::1]:1234/v1",
    "https://[2001:db8::1]/v1", "HTTPS://Host.Example:443/v1/", "https://a_b.example/v1",
    "https://my-server.local:1234/v1", "https://host.example:1234/v1?x=1#f",
    "https://host.example/v1/路徑", "  http://localhost:1234/v1  ", "https://host.example:/v1",
    "https://xn--bcher-kva.example/v1", "https://openrouter.example:443/api/v1",
    "http://127.10.0.1:8080/v1", "HTTP://LOCALHOST:1234/v1",
]

/// The address and the message it gets.
let refusedBaseURLs: [(String, String)] = [
    ("", notHTTP), ("ftp://host.example/v1", notHTTP), ("localhost:1234/v1", notHTTP),
    ("http:evil.example/v1", notHTTP), ("http:/evil.example/v1", notHTTP),
    ("javascript://evil.example/v1", notHTTP),
    // L-3: plain http only for this Mac.
    ("http://192.168.1.20:11434/v1/", CloudSettings.plainHTTPProblem),
    ("http://api.example.com/v1", CloudSettings.plainHTTPProblem),
    ("http://[2001:db8::1]/v1", CloudSettings.plainHTTPProblem),
    ("http://localhost.evil.example/v1", CloudSettings.plainHTTPProblem),
    ("http://128.0.0.1/v1", CloudSettings.plainHTTPProblem),
    ("http:///evil.example/v1", notPlain),
    // The review's case: localhost:1234 to WHATWG, evil.example to Foundation.
    ("http://localhost:1234\\@evil.example/v1", notPlain),
    ("http://evil.example\\.good.example/v1", notPlain),
    ("http://localhost:1234\\evil.example/v1", notPlain),
    ("http://user:pass@host.example/v1", notPlain), ("http://a@b@c.example/v1", notPlain),
    ("http://@host.example/v1", notPlain),
    ("http://evil%2Eexample/v1", notPlain), ("http://good.example%40evil.example/v1", notPlain),
    ("http://ｅｖｉｌ.example/v1", notPlain), ("http://evil。example/v1", notPlain),
    ("http://bücher.example/v1", notPlain), ("http://faß.de/v1", notPlain),
    ("http://0x7f.0.0.1:1234/v1", notPlain), ("http://2130706433/v1", notPlain),
    ("http://127.1/v1", notPlain), ("http://0177.0.0.1/v1", notPlain),
    ("http://127.0.0.1./v1", notPlain), ("http://256.0.0.1/v1", notPlain),
    ("http://example.123/v1", notPlain), ("http://example.0x10/v1", notPlain),
    ("http://[evil.example]/v1", notPlain), ("http://[::1]evil.example/v1", notPlain),
    ("http://[fe80::1%25en0]:1234/v1", notPlain),
    ("http://host.example:99999/v1", notPlain), ("http://host.example:12a/v1", notPlain),
    ("http://host.example:1234:80/v1", notPlain),
    ("http://evil.exa\tmple/v1", notPlain), ("http://localhost:1234\n@evil.example/v1", notPlain),
    ("http://local host/v1", notPlain), ("http://host.example/v 1", notPlain),
    ("http://host.example/v\u{200B}1", notPlain), ("http://evil\u{200B}.example/v1", notPlain),
    ("http://evil|.example/v1", notPlain), ("http://evil.example;good/v1", notPlain),
]

test("custom server addresses both URL parsers read the same way are accepted") {
    for url in acceptedBaseURLs {
        try expect(CloudSettings.baseURLProblem(url), nil, url.debugDescription)
    }
}

test("addresses the popup could name as another server are refused, with what to fix") {
    for (url, message) in refusedBaseURLs {
        try expect(CloudSettings.baseURLProblem(url), message, url.debugDescription)
    }
}

/// A custom address an older build saved: nothing is sent there.
let savedBefore = CloudLLMClient(provider: .custom, model: "m",
                                 baseURL: "http://localhost:1234\\@evil.example/v1", apiKey: nil)
var savedBeforeError: String?
do {
    _ = try await savedBefore.listModels()
} catch let error as CloudLLMError {
    savedBeforeError = error.message
} catch {
    savedBeforeError = "\(error)"
}
test("a saved custom address that's refused now gets no request") {
    try expect(savedBeforeError, "API 網址格式不正確，請檢查設定。")
}

// What Foundation, which sends the requests, connects to for each accepted
// address; native.test.js checks that the WHATWG URL parser (the popup's)
// finds the same host and port.
for url in acceptedBaseURLs {
    let trimmed = url.trimmingCharacters(in: .whitespacesAndNewlines)
    let parsed = URL(string: trimmed)
    let probe: [String: Any] = [
        "url": url,
        "host": parsed?.host?.lowercased() ?? NSNull(),
        "port": parsed?.port ?? NSNull(),
    ]
    let data = try JSONSerialization.data(withJSONObject: probe)
    print("PROBE " + String(decoding: data, as: UTF8.self))
}

// MARK: - Consent per custom address

test("normalizedBaseURL: one address however it's typed") {
    let cases: [(String, String?)] = [
        ("http://localhost:1234/v1", "http://localhost:1234/v1"),
        ("HTTP://LocalHost:1234/v1/", "http://localhost:1234/v1"),
        ("  http://localhost:1234/v1//  ", "http://localhost:1234/v1"),
        ("http://localhost:80/v1", "http://localhost/v1"),
        ("https://api.example.com:443/v1", "https://api.example.com/v1"),
        ("https://api.example.com:80/v1", "https://api.example.com:80/v1"),
        ("http://host.example:8080/v1?x=1#f", "http://host.example:8080/v1"),
        ("http://user:pass@host.example/v1", "http://host.example/v1"),
        ("http://[2001:DB8::1]:1234/v1", "http://[2001:db8::1]:1234/v1"),
        ("http://host.example", "http://host.example"),
        ("http://host.example/", "http://host.example"),
        ("ftp://host.example/v1", nil), ("localhost:1234/v1", nil), ("", nil), ("http:///v1", nil),
    ]
    for (raw, want) in cases {
        try expect(CloudSettings.normalizedBaseURL(raw), want, raw.debugDescription)
    }
}

test("consentKey: a named provider by name, a custom server by its address") {
    try expect(MultiSubConfig.consentKey(for: .openai, baseURL: ""), "openai")
    try expect(MultiSubConfig.consentKey(for: .anthropic, baseURL: "http://localhost:1234/v1"), "anthropic",
               "a saved custom address doesn't matter to a named provider")
    try expect(MultiSubConfig.consentKey(for: .custom, baseURL: "HTTP://LocalHost:1234/v1/"),
               "custom:http://localhost:1234/v1")
    try expect(MultiSubConfig.consentKey(for: .custom, baseURL: ""), nil, "no address, nothing to agree to")
    try expect(MultiSubConfig.consentKey(for: .custom, baseURL: "localhost:1234"), nil, "not http(s)")
}

test("agreeing to one custom address covers it typed differently, not another server") {
    var config = MultiSubConfig()
    config.recordCloudConsent(for: .custom, baseURL: "http://localhost:1234/v1", at: 1)
    try expect(config.hasCloudConsent(for: .custom, baseURL: "HTTP://localhost:1234/v1/"), true, "same address")
    try expect(config.hasCloudConsent(for: .custom, baseURL: "http://localhost:1234/v2"), false, "another path")
    try expect(config.hasCloudConsent(for: .custom, baseURL: "http://localhost:5678/v1"), false, "another port")
    try expect(config.hasCloudConsent(for: .custom, baseURL: "https://llm.example.com/v1"), false, "another host")
    try expect(config.hasCloudConsent(for: .openai, baseURL: ""), false, "a named provider needs its own")
    try expect(config.hasCloudConsent(for: CloudSettings(provider: .custom, baseURL: "http://localhost:1234/v1")), true)
    config.recordCloudConsent(for: .custom, baseURL: "", at: 2)
    try expect(config.cloudConsent, ["custom:http://localhost:1234/v1": 1], "no address records nothing")
    config.recordCloudConsent(for: .custom, baseURL: "https://llm.example.com/v1", at: 3)
    config.recordCloudConsent(for: .openai, baseURL: "http://ignored.example", at: 4)
    try expect(config.cloudConsent, ["custom:http://localhost:1234/v1": 1,
                                     "custom:https://llm.example.com/v1": 3, "openai": 4])
    try expect(config.hasCloudConsent(for: .openai, baseURL: ""), true)
}

func decodeConfig(_ json: String) throws -> MultiSubConfig {
    try JSONDecoder().decode(MultiSubConfig.self, from: Data(json.utf8))
}

test("an older build's plain \"custom\" consent moves to the base URL saved with it") {
    let config = try decodeConfig("""
        {"cloud": {"provider": "custom", "baseURL": "HTTP://LocalHost:1234/v1/"},
         "cloudConsent": {"custom": 1700000000000, "openai": 5}}
        """)
    try expect(config.cloudConsent, ["custom:http://localhost:1234/v1": 1700000000000, "openai": 5])
    try expect(config.hasCloudConsent(for: config.cloud), true)
    try expect(config.hasCloudConsent(for: .custom, baseURL: "http://other.example/v1"), false,
               "it covers the saved address only")
    // The next write stores the moved key, so reading it back has nothing left to move.
    let reread = try JSONDecoder().decode(MultiSubConfig.self, from: JSONEncoder().encode(config))
    try expect(reread.cloudConsent, config.cloudConsent, "written and read back")
}

test("legacy \"custom\" consent: dropped without a usable address, never over a newer one") {
    let noURL = try decodeConfig("""
        {"cloud": {"provider": "custom", "baseURL": ""}, "cloudConsent": {"custom": 1, "gemini": 2}}
        """)
    try expect(noURL.cloudConsent, ["gemini": 2], "no saved address")
    let badURL = try decodeConfig("""
        {"cloud": {"provider": "custom", "baseURL": "localhost:1234"}, "cloudConsent": {"custom": 1}}
        """)
    try expect(badURL.cloudConsent, [:], "an address that isn't http(s)")
    let both = try decodeConfig("""
        {"cloud": {"provider": "custom", "baseURL": "http://localhost:1234/v1"},
         "cloudConsent": {"custom": 1, "custom:http://localhost:1234/v1": 9}}
        """)
    try expect(both.cloudConsent, ["custom:http://localhost:1234/v1": 9], "the per-address record wins")
    // The base URL is kept across provider changes, so it still names the
    // server that consent was given for.
    let switched = try decodeConfig("""
        {"cloud": {"provider": "openai", "baseURL": "http://localhost:1234/v1"}, "cloudConsent": {"custom": 1}}
        """)
    try expect(switched.cloudConsent, ["custom:http://localhost:1234/v1": 1], "provider switched away")
    try expect(try decodeConfig("{}").cloudConsent, [:], "no consent at all")
}

// MARK: - HostedLLM / HostedQuota / HostedUsageStats / EngineKind.hosted

test("EngineKind.hosted encodes and decodes cleanly alongside existing configs") {
    let config = try decodeConfig("""
        {"engine": "hosted"}
        """)
    try expect(config.engine, .hosted)
    let encoded = try JSONEncoder().encode(config)
    let reread = try JSONDecoder().decode(MultiSubConfig.self, from: encoded)
    try expect(reread.engine, .hosted)
    try expect(try decodeConfig("{}").engine, .auto, "default engine remains .auto (which falls back to hosted)")
}

// The hosted identity tests run against an in-memory secret store and a
// temp fallback file, so they never touch the real keychain or App Group.
let hostedTmp = FileManager.default.temporaryDirectory
    .appendingPathComponent("multisub-hosted-\(UUID().uuidString)", isDirectory: true)
try? FileManager.default.createDirectory(at: hostedTmp, withIntermediateDirectories: true)
let hostedFallbackFile = hostedTmp.appendingPathComponent("hosted-device-id")

test("HostedLLM.deviceHash is a stable 64-char hex SHA-256 of a random keychain UUID (M-2, P-13)") {
    let mem = HostedMemorySecrets()
    HostedSecrets.useBackend(mem, fallbackFile: hostedFallbackFile)
    let h1 = HostedLLM.deviceHash()
    let h2 = HostedLLM.deviceHash()
    try expect(h1, h2, "cached / deterministic")
    try expect(h1.count, 64, "64 hex chars")
    let validHex = h1.unicodeScalars.allSatisfy { scalar in
        (scalar.value >= 0x30 && scalar.value <= 0x39) || (scalar.value >= 0x61 && scalar.value <= 0x66)
    }
    try expect(validHex, true, "lowercase hex only: \(h1)")
    let stored = mem.read(HostedSecrets.deviceIDAccount)
    try expect(stored.map(HostedSecrets.isValidDeviceID), true, "random UUID saved in the keychain")
    try expect(FileManager.default.fileExists(atPath: hostedFallbackFile.path), false, "no file when the keychain works")

    // Same keychain item after a relaunch → same hash; a fresh install → a new one.
    HostedSecrets.useBackend(mem)
    try expect(HostedLLM.deviceHash(), h1, "survives a relaunch")
    HostedSecrets.useBackend(HostedMemorySecrets())
    try expect(HostedLLM.deviceHash() != h1, true, "a new install gets a new random ID")
}

test("HostedSecrets moves a legacy hosted-device-id file into the keychain, or falls back to it") {
    let legacy = "0F8FAD5B-D9CB-469F-A165-70867728950E"
    try Data(legacy.utf8).write(to: hostedFallbackFile)
    let mem = HostedMemorySecrets()
    HostedSecrets.useBackend(mem, fallbackFile: hostedFallbackFile)
    try expect(HostedSecrets.deviceID(), legacy)
    try expect(mem.read(HostedSecrets.deviceIDAccount), legacy, "moved into the keychain")
    try expect(FileManager.default.fileExists(atPath: hostedFallbackFile.path), false, "legacy file removed")

    // Keychain refuses (unsigned build): the random ID lives in the file and stays stable.
    HostedSecrets.useBackend(HostedMemorySecrets(persistent: false), fallbackFile: hostedFallbackFile)
    let id = HostedSecrets.deviceID()
    try expect(HostedSecrets.isValidDeviceID(id), true)
    HostedSecrets.useBackend(HostedMemorySecrets(persistent: false), fallbackFile: hostedFallbackFile)
    try expect(HostedSecrets.deviceID(), id, "stable via the fallback file")
    try? FileManager.default.removeItem(at: hostedFallbackFile)
}

test("HostedSecrets keeps the bearer token in the keychain, never in hosted-state.json (M-3)") {
    let mem = HostedMemorySecrets()
    HostedSecrets.useBackend(mem, fallbackFile: hostedFallbackFile)
    try expect(HostedSecrets.token(), nil)
    HostedSecrets.setToken("tok-1")
    try expect(mem.read(HostedSecrets.tokenAccount), "tok-1")
    HostedSecrets.useBackend(mem)
    try expect(HostedSecrets.token(), "tok-1", "read back after a relaunch")
    HostedSecrets.clearToken()
    try expect(HostedSecrets.token(), nil)
    try expect(mem.read(HostedSecrets.tokenAccount), nil)

    // Keychain refuses: memory only.
    HostedSecrets.useBackend(HostedMemorySecrets(persistent: false), fallbackFile: hostedFallbackFile)
    HostedSecrets.setToken("tok-2")
    try expect(HostedSecrets.token(), "tok-2")
}

test("HostedLLM.migrateLegacyState scrubs the plaintext token and keeps usage") {
    let legacyJSON = """
        {"deviceHash":"\(String(repeating: "b", count: 64))","token":"legacy-token","usage":{"totalLines":42,"seenMovieIds":["81001"]},"lastQuota":{"limit":6,"used":2}}
        """
    var state = try JSONDecoder().decode(HostedState.self, from: Data(legacyJSON.utf8))
    try expect(state.token, "legacy-token", "legacy files still decode")
    let current = String(repeating: "c", count: 64)
    try expect(HostedLLM.migrateLegacyState(&state, currentHash: current), true)
    try expect(state.token, nil)
    try expect(state.deviceHash, current)
    try expect(state.usage.totalLines, 42, "usage kept")
    try expect(state.lastQuota?.used, 2, "quota kept")
    let rewritten = String(decoding: try JSONEncoder().encode(state), as: UTF8.self)
    try expect(rewritten.contains("legacy-token"), false)
    try expect(rewritten.contains("\"token\""), false, "token is never encoded")
    try expect(HostedLLM.migrateLegacyState(&state, currentHash: current), false, "idempotent")
}

test("HostedLLM.sanitizeMovieId enforces /^[A-Za-z0-9_-]{1,64}$/ and refuses placeholders (C-1)") {
    try expect(HostedLLM.sanitizeMovieId("81234567"), "81234567")
    try expect(HostedLLM.sanitizeMovieId("ep_01-partA"), "ep_01-partA")
    try expect(HostedLLM.sanitizeMovieId("ep/01?foo=bar"), "ep01foobar")
    try expect(HostedLLM.sanitizeMovieId(nil), "")
    try expect(HostedLLM.sanitizeMovieId(""), "")
    try expect(HostedLLM.sanitizeMovieId("///..."), "")
    for placeholder in ["unknown", "UNKNOWN", "fallback", "undefined", "null", "none", "NaN", "default", "na", "n_a", "n-a", "___", "-"] {
        try expect(HostedLLM.sanitizeMovieId(placeholder), "", placeholder)
    }
    try expect(HostedLLM.sanitizeMovieId("unknown2"), "unknown2", "only exact placeholders")
    let long = String(repeating: "a", count: 80)
    try expect(HostedLLM.sanitizeMovieId(long).count, 64)
    do {
        _ = try HostedLLM.requireValidMovieId("unknown")
        throw CheckFailed(description: "expected bad-request")
    } catch let error as HostedLLMError {
        try expect(error.code, "bad-request")
    }
}

test("hosted consent (H-3) is recorded in cloudConsent and survives a round trip") {
    var config = try decodeConfig("{}")
    try expect(config.hasHostedConsent, false, "off by default")
    config.recordHostedConsent(at: 123)
    try expect(config.hasHostedConsent, true)
    try expect(config.cloudConsent[MultiSubConfig.hostedConsentKey], 123)
    let reread = try JSONDecoder().decode(MultiSubConfig.self, from: try JSONEncoder().encode(config))
    try expect(reread.hasHostedConsent, true)
    try expect(reread.hasCloudConsent(for: .anthropic, baseURL: ""), false, "hosted consent is not BYOK consent")
    try expect(HostedLLMError.consentRequired.code, "consent-required")
}

test("HostedQuota decodes full & partial payloads and exposes plist dictionary") {
    let fullJSON = """
        {"scope":"daily","day":"2026-12-12","limit":6,"used":2,"remaining":4,"episodeCost":1,"movieCost":2,"episodesLeft":4,"moviesLeft":2,"resetAt":"2026-12-13T00:00:00Z","limitedBy":"device"}
        """
    let q = try JSONDecoder().decode(HostedQuota.self, from: Data(fullJSON.utf8))
    try expect(q.limit, 6)
    try expect(q.used, 2)
    try expect(q.remaining, 4)
    try expect(q.episodesLeft, 4)
    try expect(q.moviesLeft, 2)
    try expect(q.limitedBy, "device")
    try expect(q.dictionary["remaining"] as? Int, 4)
    try expect(q.dictionary["episodesLeft"] as? Int, 4)
    try expect(q.dictionary["moviesLeft"] as? Int, 2)

    let partial = try JSONDecoder().decode(HostedQuota.self, from: Data("{\"limit\":6,\"used\":1}".utf8))
    try expect(partial.remaining, 5)
    try expect(partial.episodesLeft, 5)
    try expect(partial.moviesLeft, 2)
}

test("HostedUsageStats & HostedState round-trip cleanly with partial defaults") {
    var usage = HostedUsageStats()
    usage.firstUsedAt = 1700000000000
    usage.totalLines = 420
    usage.totalRequests = 18
    usage.totalInputTokens = 12000
    usage.totalOutputTokens = 6500
    usage.totalCostUsd = 0.0123
    usage.seenMovieIds = ["81001", "81002"]

    let state = HostedState(deviceHash: String(repeating: "a", count: 64), token: nil, lastQuota: HostedQuota(), usage: usage)
    let data = try JSONEncoder().encode(state)
    let reread = try JSONDecoder().decode(HostedState.self, from: data)
    try expect(reread, state)
    let withToken = HostedState(deviceHash: state.deviceHash, token: "tok", lastQuota: HostedQuota(), usage: usage)
    let noToken = try JSONDecoder().decode(HostedState.self, from: try JSONEncoder().encode(withToken))
    try expect(noToken.token, nil, "the token is never written to hosted-state.json")
    try expect(reread.usage.dictionary["totalLines"] as? Int, 420)
    try expect((reread.usage.dictionary["seenMovieIds"] as? [String])?.count, 2)

    let emptyUsage = try JSONDecoder().decode(HostedUsageStats.self, from: Data("{}".utf8))
    try expect(emptyUsage.totalLines, 0)
    try expect(emptyUsage.totalCostUsd, 0)
    try expect(emptyUsage.seenMovieIds, [])
}

test("HostedLLMError maps stable error codes and preserves quota on quotaExceeded") {
    let q = HostedQuota(limit: 6, used: 6, remaining: 0, episodesLeft: 0, moviesLeft: 0)
    let err = HostedLLMError.quotaExceeded(detail: "limit hit", quota: q)
    try expect(err.code, "quota-exceeded")
    try expect(err.quota, q)
    try expect(err.message, "limit hit")
    try expect(HostedLLMError.rateLimited("slow").code, "rate-limited")
    try expect(HostedLLMError.authFailed("bad").code, "auth-failed")
    try expect(HostedLLMError.network("net").code, "network")
    try expect(HostedLLMError.provider(502, "err").code, "provider-error")
    try expect(HostedLLMError.badRequest("x").code, "bad-request")
}

test("429 from the free AI: per-minute limit (retry on its own) vs. the daily quota") {
    func body(_ json: String) -> Data { Data(json.utf8) }
    let burst = HostedLLM.classifyError(status: 429, data: body(#"{"ok":false,"error":"rate-limited","detail":"too many requests, slow down","quota":{"limit":6,"used":2,"remaining":4}}"#), retryAfter: "57")
    try expect(burst.code, "rate-limited")
    try expect(burst.retryAfter, 57)
    try expect(burst.message.contains("自動重試"), true)
    let noHeader = HostedLLM.classifyError(status: 429, data: body(#"{"ok":false,"error":"rate-limited"}"#))
    try expect(noHeader.code, "rate-limited")
    try expect(noHeader.retryAfter, nil)
    let daily = HostedLLM.classifyError(status: 429, data: body(#"{"ok":false,"error":"quota-exceeded","detail":"daily limit reached","quota":{"limit":6,"used":6,"remaining":0}}"#), retryAfter: "3600")
    try expect(daily.code, "quota-exceeded")
    try expect(daily.retryAfter, nil)
    let empty = HostedLLM.classifyError(status: 429, data: body(#"{"ok":false,"error":"","quota":{"limit":6,"used":6,"remaining":0}}"#))
    try expect(empty.code, "quota-exceeded")
    try expect(HostedLLM.parseRetryAfter(" 12 "), 12)
    try expect(HostedLLM.parseRetryAfter("Wed, 21 Oct 2026 07:28:00 GMT"), nil)
    try expect(HostedLLM.parseRetryAfter("-3"), nil)
}

test("BYOK: out of credit is provider-quota, a plain 429 is rate-limited") {
    try expect(CloudLLMClient.classify(status: 402, detail: "payment required").code, "provider-quota")
    try expect(CloudLLMClient.classify(status: 429, detail: "Rate limit reached for requests").code, "rate-limited")
}

test("usage stats: cache hits are counted apart and explain a zero cost; small costs don't read as zero") {
    var u = HostedUsageStats()
    u.record(lineCount: 24, inputTokens: 0, outputTokens: 0, costUsd: 0, cached: true, movieId: "81", nowMs: 1000)
    try expect(u.totalCostUsd, 0)
    try expect(u.cachedLines, 24)
    try expect(u.cachedRequests, 1)
    try expect(u.cacheNote?.contains("沒有花到 AI 費用"), true)
    try expect(u.costText, "US$0（NT$0）")
    u.record(lineCount: 2, inputTokens: 328, outputTokens: 36, costUsd: 0.000047, cached: false, movieId: "81", nowMs: 2000)
    try expect(u.totalRequests, 2)
    try expect(u.totalLines, 26)
    try expect(u.totalInputTokens, 328)
    try expect(u.firstUsedAt, 1000)
    try expect(u.seenMovieIds, ["81"])
    try expect(u.costText, "不到 US$0.0001（不到 NT$0.1）")
    try expect(u.cacheNote?.contains("其中 24 句"), true)
    u.record(lineCount: 24, inputTokens: 1500, outputTokens: 500, costUsd: 0.0123, cached: false, movieId: "82", nowMs: 3000)
    try expect(u.costText, "US$0.0123（約 NT$0.4）")
    let back = try JSONDecoder().decode(HostedUsageStats.self, from: JSONEncoder().encode(u))
    try expect(back, u)
    try expect(HostedUsageStats.costText(usd: 3.5), "US$3.50（約 NT$112）")
}

// MARK: - Subtitle style

func decodeStyle(_ json: String) throws -> SubtitleStyle {
    try JSONDecoder().decode(SubtitleStyle.self, from: Data(json.utf8))
}

test("subtitle style: the default is Netflix's look, no box and a soft outline") {
    let style = SubtitleStyle()
    try expect(style.backgroundOpacity, 0.0)
    try expect(style.outlineStyle, "soft")
    try expect(style.outlineEnabled, true)
    try expect(try decodeStyle("{}"), style, "nothing saved")
    let back = try JSONDecoder().decode(SubtitleStyle.self, from: JSONEncoder().encode(style))
    try expect(back, style, "written and read back")
}

test("subtitle style: a style saved before outlineStyle, still the old default, moves to the new default") {
    let old = try decodeStyle("""
        {"textColor": "#FFFFFF", "backgroundColor": "#000000", "backgroundOpacity": 0.5,
         "outlineEnabled": true, "outlineColor": "#000000",
         "fontFamily": "\\"Netflix Sans\\", \\"Helvetica Neue\\", \\"PingFang TC\\", \\"Noto Sans TC\\", sans-serif",
         "lineHeight": 1.35, "boldEnabled": false}
        """)
    try expect(old, SubtitleStyle())
}

test("subtitle style: an older style the user changed keeps its box and its crisp outline") {
    let custom = try decodeStyle("""
        {"textColor": "#ffeb85", "backgroundOpacity": 0.65, "outlineEnabled": true}
        """)
    try expect(custom.textColor, "#ffeb85")
    try expect(custom.backgroundOpacity, 0.65)
    try expect(custom.outlineStyle, "hard")
}

test("subtitle style: outlineStyle is soft or hard, anything else reads as soft") {
    try expect(try decodeStyle(#"{"outlineStyle": "hard", "backgroundOpacity": 0.5}"#).outlineStyle, "hard")
    try expect(try decodeStyle(#"{"outlineStyle": "soft", "backgroundOpacity": 0.5}"#).backgroundOpacity, 0.5)
    try expect(try decodeStyle(#"{"outlineStyle": "glow"}"#).outlineStyle, "soft")
}

// MARK: - Lexicon (word-level grading for annotate mode)

Lexicon.resourceDirectory = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()
    .appendingPathComponent("../../MultiSub/MultiSub/Resources")
    .standardizedFileURL

test("lexicon: the word lists load from the app's resources") {
    try expect(Lexicon.cefrWordlist.isEmpty, false)
    try expect(Lexicon.stopwords.isEmpty, false)
}

test("lexicon: irregular forms take the easier of their own level and their base's") {
    try expect(Lexicon.cefrLevel(for: "found"), "A1")
    try expect(Lexicon.cefrLevel(for: "thought"), "A1")
    try expect(Lexicon.lemmaCandidates("lying").first, "lie")
    try expect(Lexicon.lemmaCandidates("wolves").contains("wolf"), true)
    try expect(Lexicon.lemmaCandidates("terribly").contains("terrible"), true)
}

test("lexicon: names at a sentence start, spoken forms and drawn-out words are not candidates") {
    try expect(Lexicon.candidates(in: "Michael, I found it! It was lying under the couch.", learnerLevel: "B1"), [])
    try expect(Lexicon.candidates(in: "I'm gonna tell her, okay? Gotta go.", learnerLevel: "B1"), [])
    try expect(Lexicon.candidates(in: "Ahhhh! Nooooo!", learnerLevel: "B1"), [])
    try expect(Lexicon.candidates(in: "Ominous, ominous sky.", learnerLevel: "B1"), ["Ominous"])
    try expect(Lexicon.candidates(in: "They demanded a ransom.", learnerLevel: "B1"), ["ransom"])
}

test("lexicon: glosses for single words below the learner level are dropped, phrases kept") {
    let anns = [[Annotation(term: "leave", gloss: "離開"), Annotation(term: "reluctant", gloss: "不情願")],
                [Annotation(term: "figure out", gloss: "弄清楚")]]
    try expect(Lexicon.dropKnownPicks(anns, learnerLevel: "B1"),
               [[Annotation(term: "reluctant", gloss: "不情願")], [Annotation(term: "figure out", gloss: "弄清楚")]])
    try expect(Lexicon.isKnown("gonna", atLevel: "B1"), true)
    try expect(Lexicon.isKnown("ominous", atLevel: "C1"), false)
}

print("RESULT {\"passed\":\(passed),\"failed\":\(failed)}")
exit(failed == 0 ? 0 : 1)
