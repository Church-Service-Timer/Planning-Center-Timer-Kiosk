import AuthenticationServices
import Observation
import UIKit

/// Runs one kiosk without installing the app. Apple gives App Clips no Bonjour
/// and no custom links, so a kiosk is found only by its code or an App Clip link.
@MainActor @Observable final class ClipModel {
  enum Step {
    case start
    /// From a link that opened the App Clip, so the person has not chosen the kiosk yet.
    case confirm(PairingLink)
    /// `planningCenter` is false when only a kiosk account can be used.
    case signIn(KioskAddress, planningCenter: Bool)
  }

  private(set) var step: Step = .start
  /// Stays open behind `step` until someone has signed in to another kiosk.
  private(set) var session: KioskSession?
  private(set) var kiosk: KioskAddress?
  private(set) var busy = false
  /// The addresses that did not answer. The first try also asks for local network access.
  private(set) var retry: [KioskAddress] = []
  var errorMessage: String?

  @ObservationIgnored private let store = SecretStore(service: "servicetimer.clip")
  @ObservationIgnored private let planningCenter = PlanningCenterSignIn()
  @ObservationIgnored private let browser = BrowserSheet()
  @ObservationIgnored private var started = false
  @ObservationIgnored private var task: Task<Void, Never>?

  private var saved: KioskAddress? {
    (try? store.read("kiosk")).flatMap { try? JSONDecoder().decode(KioskAddress.self, from: $0) }
  }

  /// Goes back to the last kiosk while its session lasts.
  func start() {
    guard !started else { return }
    started = true
    planningCenter.open = { [browser, planningCenter] url in browser.open(url) { planningCenter.cancel() } }
    guard case .start = step, let saved, saved.cookie != nil else { return }
    connect([saved])
  }

  /// One thing at a time. Cancelled work must check before it changes anything.
  private func work(_ body: @escaping () async throws -> Void) {
    guard !busy else { return }
    busy = true
    task = Task {
      var failure: Error?
      do { try await body() } catch { failure = error }
      // Whoever cancelled this has already moved on.
      guard !Task.isCancelled else { return }
      busy = false
      if let failure, !(failure is CancellationError) { errorMessage = failure.localizedDescription }
    }
  }
  private func stopWork() {
    task?.cancel()
    task = nil
    busy = false
    planningCenter.cancel()
    browser.close()
  }

  // MARK: Finding the kiosk

  /// A link without a kiosk in it only opens the App Clip.
  func opened(_ url: URL) {
    guard let link = PairingLink(url.absoluteString) else { return }
    if let session, link.id == kiosk?.id, case .start = step {
      // The kiosk already shown, perhaps at a new address.
      if !session.reachable { stopWork(); connect(link) }
      return
    }
    stopWork()
    step = .confirm(link)
  }
  func scanned(_ text: String) {
    guard let link = PairingLink(text) else {
      errorMessage = text.hasPrefix("servicetimer:")
        ? kioskText("Set this kiosk up in the Service Timer app first.") : kioskText("That is not a Service Timer pairing link.")
      return
    }
    connect(link)
  }
  func connect(_ link: PairingLink) {
    let cookie = saved.flatMap { $0.id == link.id ? $0.cookie : nil }
    connect(link.addresses.map { KioskAddress(id: link.id, name: $0.host ?? kioskText("Kiosk"), url: $0, cookie: cookie) })
  }
  func tryAgain() { connect(retry) }

  /// Every address belongs to one kiosk. The certificate is known, so a wrong
  /// device cannot answer for it.
  private func connect(_ addresses: [KioskAddress]) {
    work { [self] in
      retry = []
      for address in addresses {
        do { return try await connect(address) }
        catch let error as KioskError where error.status != 0 { throw error }
        catch { try Task.checkCancellation() }
      }
      retry = addresses
      throw KioskError(status: 0, message: kioskText("The kiosk is not answering. Check that both devices are on the same network."))
    }
  }
  private func connect(_ kiosk: KioskAddress) async throws {
    let connection = try NetworkConnection(kiosk)
    let status = try await connection.get("auth/status")
    try Task.checkCancellation()
    if status["setupRequired"] as? Bool == true {
      throw KioskError(status: 409, message: kioskText("Set this kiosk up in the Service Timer app first."))
    }
    guard status["authenticated"] as? Bool == true else {
      // An ended session must not come back after Cancel.
      if saved?.id == kiosk.id { leave() }
      step = .signIn(kiosk, planningCenter: status["planningCenter"] as? Bool == true)
      return
    }
    entered(kiosk, connection)
  }
  func cancel() {
    stopWork()
    step = .start
    // A link may have interrupted the return to the last kiosk.
    if session == nil, let saved, saved.cookie != nil { connect([saved]) }
  }

  // MARK: Signing in

  func signInWithPlanningCenter(_ kiosk: KioskAddress) {
    work { [self] in
      let connection = try NetworkConnection(kiosk)
      do { try await planningCenter.signIn(to: connection, kioskID: kiosk.id) }
      catch {
        try Task.checkCancellation()
        browser.close()
        if (error as? KioskError)?.code == "not_connected" { step = .signIn(kiosk, planningCenter: false) }
        throw error
      }
      try Task.checkCancellation()
      browser.close()
      entered(kiosk, connection)
    }
  }
  func signIn(_ kiosk: KioskAddress, _ username: String, _ password: String) {
    work { [self] in
      let connection = try NetworkConnection(kiosk)
      try await connection.post("auth/login", ["username": username.trimmingCharacters(in: .whitespaces), "password": password])
      try Task.checkCancellation()
      entered(kiosk, connection)
    }
  }
  private func entered(_ kiosk: KioskAddress, _ connection: NetworkConnection) {
    if let session, self.kiosk?.id != kiosk.id { Task { _ = try? await session.connection.post("auth/logout") } }
    var kiosk = kiosk
    kiosk.cookie = connection.cookie
    self.kiosk = kiosk
    step = .start
    // Without the keychain the person only has to sign in again next time.
    if let data = try? JSONEncoder().encode(kiosk) { try? store.save("kiosk", data) }
    session = KioskSession(connection: connection, isLocal: false)
  }
  private func leave() {
    session = nil
    kiosk = nil
    try? store.remove("kiosk")
  }
  func sessionEnded() {
    guard var ended = kiosk else { return }
    leave()
    ended.cookie = nil
    connect([ended])
  }
  func signOut() {
    let connection = session?.connection
    leave()
    Task { _ = try? await connection?.post("auth/logout") }
  }
}

/// Planning Center's own sign-in page. It returns to the listener in
/// PlanningCenterSignIn, so the callback scheme is never used.
@MainActor private final class BrowserSheet: NSObject, ASWebAuthenticationPresentationContextProviding {
  private var session: ASWebAuthenticationSession?

  func open(_ url: URL, closed: @escaping @MainActor () -> Void) -> Bool {
    let session = ASWebAuthenticationSession(url: url, callbackURLScheme: "com.paperboypaddy.servicetimer.oauth") { _, _ in
      Task { @MainActor in closed() }
    }
    session.presentationContextProvider = self
    self.session = session
    return session.start()
  }
  func close() { session?.cancel(); session = nil }

  func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
    let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
    return scenes.flatMap(\.windows).first(where: \.isKeyWindow) ?? ASPresentationAnchor()
  }
}
