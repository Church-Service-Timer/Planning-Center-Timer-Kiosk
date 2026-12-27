import Darwin
import Foundation
import MachO

// A signal handler may not allocate, lock or call most of the system. All it
// needs is made here before anything can fail.
nonisolated(unsafe) private var crashFile: Int32 = -1
nonisolated(unsafe) private var crashSlide: UInt = 0
nonisolated(unsafe) private var crashFrames: UnsafeMutablePointer<UnsafeMutableRawPointer?>! = nil
nonisolated(unsafe) private var crashLine: UnsafeMutablePointer<UInt8>! = nil
private let mostFrames: Int32 = 48

private func writeHex(_ value: UInt) {
  for digit in 0..<16 {
    let nibble = UInt8((value >> UInt((15 - digit) * 4)) & 15)
    crashLine[digit] = nibble < 10 ? 48 + nibble : 87 + nibble
  }
  crashLine[16] = 10
  _ = write(crashFile, crashLine, 17)
}

private func crashed(_ signal: Int32) {
  writeHex(UInt(signal))
  let count = backtrace(crashFrames, mostFrames)
  for index in 0..<Int(max(0, count)) { writeHex(UInt(bitPattern: crashFrames[index]) &- crashSlide) }
  // The system still makes its own report and ends the app.
  Darwin.signal(signal, SIG_DFL)
  raise(signal)
}

/// Keeps where the app last crashed, for a report that someone allowed: the
/// signal and the addresses in this app, with no names and no memory. See
/// docs/REPORTS.md for how to read them.
enum CrashLog {
  private static let lock = NSLock()

  /// Starts watching, and returns what the last crash left in this folder.
  static func start(in folder: URL) -> String? {
    lock.withLock {
      let url = folder.appendingPathComponent("crash.txt")
      let found = (try? String(contentsOf: url, encoding: .utf8)).map { String($0.prefix(8000)) }
      guard crashFile < 0 else { return found?.isEmpty == false ? found : nil }
      crashFile = open(url.path, O_WRONLY | O_CREAT | O_APPEND | O_CLOEXEC, 0o600)
      guard crashFile >= 0 else { return nil }
      crashSlide = UInt(bitPattern: _dyld_get_image_vmaddr_slide(0))
      crashFrames = .allocate(capacity: Int(mostFrames))
      crashFrames.initialize(repeating: nil, count: Int(mostFrames))
      crashLine = .allocate(capacity: 17)
      crashLine.initialize(repeating: 0, count: 17)
      // The first call loads the unwinder, which the handler may not do.
      _ = backtrace(crashFrames, mostFrames)
      for signal in [SIGABRT, SIGBUS, SIGFPE, SIGILL, SIGSEGV, SIGTRAP] { Darwin.signal(signal, crashed) }
      return found?.isEmpty == false ? found : nil
    }
  }

  static func clear() {
    lock.withLock { if crashFile >= 0 { ftruncate(crashFile, 0) } }
  }
}
