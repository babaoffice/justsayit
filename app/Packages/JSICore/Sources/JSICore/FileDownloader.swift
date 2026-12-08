import Foundation

/// Downloads one URL into a `.part` file with URLSession. HTTPS only, and every redirect must be HTTPS too.
/// Resumes with an HTTP Range request when the `.part` file already has bytes.
/// One instance per download: it owns a session that is invalidated when the download ends.
final class FileDownloader: NSObject, URLSessionDataDelegate, @unchecked Sendable {
  /// Called with (bytes on disk so far, total size if known). Throttled to about 10 times a second.
  typealias Progress = @Sendable (Int64, Int64?) -> Void

  private let allowInsecureLoopback: Bool
  private let progress: Progress
  private let expectedBytes: Int64?
  private let part: URL

  // Touched only on the session's serial delegate queue once the task has started.
  private var handle: FileHandle?
  private var received: Int64 = 0
  private var total: Int64?
  private var failure: Error?
  private var continuation: CheckedContinuation<Void, Error>?
  private var lastReport = Date.distantPast
  private var session: URLSession?
  private var task: URLSessionDataTask?
  private(set) var resumed = false

  init(part: URL, expectedBytes: Int64?, allowInsecureLoopback: Bool, progress: @escaping Progress) {
    self.part = part
    self.expectedBytes = expectedBytes
    self.allowInsecureLoopback = allowInsecureLoopback
    self.progress = progress
  }

  /// HTTPS, or (only when allowed for tests) plain HTTP to this machine.
  func isAllowed(_ url: URL) -> Bool {
    switch url.scheme?.lowercased() {
    case "https": return true
    case "http":
      guard allowInsecureLoopback, let host = url.host?.lowercased() else { return false }
      return host == "127.0.0.1" || host == "localhost" || host == "::1"
    default: return false
    }
  }

  /// Downloads `url` into the `.part` file given at init, appending if it already has content.
  func download(from url: URL) async throws {
    guard isAllowed(url) else { throw ModelError.insecureURL(url.lastPathComponent) }
    let fm = FileManager.default
    var offset: Int64 = 0
    if let size = (try? fm.attributesOfItem(atPath: part.path))?[.size] as? Int64 { offset = size }
    if let expected = expectedBytes {
      if offset > expected { try? fm.removeItem(at: part); offset = 0 }
      if offset == expected { progress(offset, expected); return }  // already complete, the caller verifies it
    }
    var request = URLRequest(url: url)
    request.cachePolicy = .reloadIgnoringLocalCacheData
    request.timeoutInterval = 60
    if offset > 0 { request.setValue("bytes=\(offset)-", forHTTPHeaderField: "Range") }
    received = offset
    resumed = offset > 0

    let config = URLSessionConfiguration.ephemeral
    config.timeoutIntervalForRequest = 60
    config.httpCookieStorage = nil
    config.urlCache = nil
    let queue = OperationQueue()
    queue.maxConcurrentOperationCount = 1
    let session = URLSession(configuration: config, delegate: self, delegateQueue: queue)
    let task = session.dataTask(with: request)
    self.session = session
    self.task = task
    defer { session.invalidateAndCancel(); self.session = nil; self.task = nil }

    try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
        if Task.isCancelled { c.resume(throwing: CancellationError()); return }
        queue.addOperation {
          self.continuation = c
          task.resume()
        }
      }
    } onCancel: {
      task.cancel()
    }
  }

  // MARK: delegate

  func urlSession(_ session: URLSession, task: URLSessionTask,
                  willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                  completionHandler: @escaping (URLRequest?) -> Void) {
    guard let url = request.url, isAllowed(url) else {
      failure = ModelError.insecureRedirect
      completionHandler(nil)
      task.cancel()
      return
    }
    completionHandler(request)
  }

  func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                  completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
    guard let http = response as? HTTPURLResponse else {
      failure = ModelError.httpStatus(0)
      completionHandler(.cancel)
      return
    }
    do {
      switch http.statusCode {
      case 200:
        // The server ignored our Range (or we sent none): start the file again.
        received = 0
        resumed = false
        total = http.expectedContentLength > 0 ? http.expectedContentLength : nil
        FileManager.default.createFile(atPath: part.path, contents: nil)
        handle = try FileHandle(forWritingTo: part)
      case 206:
        let (start, size) = Self.parseContentRange(http.value(forHTTPHeaderField: "Content-Range"))
        guard start == received else { throw ModelError.sizeMismatch(id: part.lastPathComponent) }
        total = size
        handle = try FileHandle(forWritingTo: part)
        try handle?.seekToEnd()
      default:
        throw ModelError.httpStatus(http.statusCode)
      }
      if let expected = expectedBytes, let total, total != expected {
        throw ModelError.sizeMismatch(id: part.lastPathComponent)
      }
      completionHandler(.allow)
    } catch {
      failure = error
      completionHandler(.cancel)
    }
  }

  func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
    guard failure == nil, let handle else { return }
    do {
      try handle.write(contentsOf: data)
    } catch {
      failure = error
      dataTask.cancel()
      return
    }
    received += Int64(data.count)
    if let limit = expectedBytes ?? total, received > limit {
      failure = ModelError.tooLarge(id: part.lastPathComponent)
      dataTask.cancel()
      return
    }
    let now = Date()
    if now.timeIntervalSince(lastReport) >= 0.1 {
      lastReport = now
      progress(received, expectedBytes ?? total)
    }
  }

  func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
    try? handle?.close()
    handle = nil
    let c = continuation
    continuation = nil
    if let failure {
      c?.resume(throwing: failure)
    } else if let error {
      c?.resume(throwing: error)
    } else {
      progress(received, expectedBytes ?? total ?? received)
      c?.resume()
    }
  }

  /// "bytes 100-199/200" -> (100, 200). Unknown parts are nil.
  static func parseContentRange(_ header: String?) -> (start: Int64?, total: Int64?) {
    guard let header, header.lowercased().hasPrefix("bytes ") else { return (nil, nil) }
    let spec = header.dropFirst(6)
    let halves = spec.split(separator: "/", maxSplits: 1)
    let start = halves.first?.split(separator: "-").first.flatMap { Int64($0) }
    let total = halves.count > 1 ? Int64(halves[1]) : nil
    return (start, total)
  }
}
