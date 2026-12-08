import Darwin
import Foundation

/// A tiny HTTP/1.1 server on 127.0.0.1 for the downloader tests. One request per connection.
/// Serves bodies with Range support (206), redirects and plain status codes; logs every request.
final class TestHTTPServer: @unchecked Sendable {
  enum Route {
    case body(Data)
    case redirect(String)
    case status(Int)
  }

  struct Request: Equatable {
    var path: String
    var range: String?
  }

  private var listener: Int32 = -1
  private(set) var port: UInt16 = 0
  private let lock = NSLock()
  private var routes: [String: Route] = [:]
  private var log: [Request] = []
  private var stopped = false

  init() throws {
    listener = socket(AF_INET, SOCK_STREAM, 0)
    guard listener >= 0 else { throw POSIXError(.EIO) }
    var yes: Int32 = 1
    setsockopt(listener, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
    var addr = sockaddr_in()
    addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    addr.sin_family = sa_family_t(AF_INET)
    addr.sin_port = 0
    addr.sin_addr.s_addr = inet_addr("127.0.0.1")
    let bound = withUnsafePointer(to: &addr) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(listener, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
    }
    guard bound == 0, listen(listener, 16) == 0 else { throw POSIXError(.EADDRINUSE) }
    var len = socklen_t(MemoryLayout<sockaddr_in>.size)
    withUnsafeMutablePointer(to: &addr) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { _ = getsockname(listener, $0, &len) }
    }
    port = UInt16(bigEndian: addr.sin_port)
    let fd = listener
    Thread.detachNewThread { [self] in acceptLoop(fd) }
  }

  var base: String { "http://127.0.0.1:\(port)" }

  func set(_ path: String, _ route: Route) {
    lock.lock(); routes[path] = route; lock.unlock()
  }

  var requests: [Request] {
    lock.lock(); defer { lock.unlock() }
    return log
  }

  func stop() {
    lock.lock(); stopped = true; lock.unlock()
  }

  private var isStopped: Bool {
    lock.lock(); defer { lock.unlock() }
    return stopped
  }

  private func acceptLoop(_ fd: Int32) {
    while !isStopped {
      var p = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
      if poll(&p, 1, 100) <= 0 { continue }
      let client = accept(fd, nil, nil)
      if client < 0 { continue }
      DispatchQueue.global().async { [self] in handle(client) }
    }
    close(fd)
  }

  private func handle(_ client: Int32) {
    defer { close(client) }
    var buffer = [UInt8](repeating: 0, count: 8192)
    var received = Data()
    while received.range(of: Data([13, 10, 13, 10])) == nil {
      let n = read(client, &buffer, buffer.count)
      if n <= 0 { return }
      received.append(buffer, count: n)
      if received.count > 65536 { return }
    }
    let text = String(decoding: received, as: UTF8.self)
    let lines = text.components(separatedBy: "\r\n")
    let parts = (lines.first ?? "").split(separator: " ")
    guard parts.count >= 2 else { return }
    let path = String(parts[1])
    let range = lines.first { $0.lowercased().hasPrefix("range:") }
      .map { $0.dropFirst(6).trimmingCharacters(in: .whitespaces) }
    lock.lock()
    log.append(Request(path: path, range: range))
    let route = routes[path]
    lock.unlock()

    var head = ""
    var body = Data()
    switch route {
    case .body(let data)?:
      if let range, range.hasPrefix("bytes="), let start = Int(range.dropFirst(6).split(separator: "-").first ?? "") {
        if start >= data.count {
          head = "HTTP/1.1 416 Range Not Satisfiable\r\nContent-Range: bytes */\(data.count)\r\n"
        } else {
          body = data.suffix(from: start)
          head = "HTTP/1.1 206 Partial Content\r\nContent-Range: bytes \(start)-\(data.count - 1)/\(data.count)\r\n"
        }
      } else {
        body = data
        head = "HTTP/1.1 200 OK\r\n"
      }
    case .redirect(let to)?:
      head = "HTTP/1.1 302 Found\r\nLocation: \(to)\r\n"
    case .status(let code)?:
      head = "HTTP/1.1 \(code) Status\r\n"
    case nil:
      head = "HTTP/1.1 404 Not Found\r\n"
    }
    head += "Content-Length: \(body.count)\r\nConnection: close\r\n\r\n"
    var out = Data(head.utf8)
    out.append(body)
    out.withUnsafeBytes { raw in
      var sent = 0
      while sent < raw.count {
        let n = write(client, raw.baseAddress! + sent, raw.count - sent)
        if n <= 0 { return }
        sent += n
      }
    }
  }
}
