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
  private(set) var session: KioskSession?
  private(set) var kiosk: KioskAddress?
  private(set) var busy = false
  /// Kept after a failure, because the first try also asks for local network access.
  private(set) var retry: PairingLink?
  var errorMessage: String?

  @ObservationIgnored private let store = SecretStore(service: "servicetimer.clip")
  @ObservationIgnored private let planningCenter = PlanningCenterSignIn()
  @ObservationIgnored private let browser = BrowserSheet()
  @ObservationIgnored private var started = false

  /// Goes back to the last kiosk while its session lasts.
  func start() {
    guard !started else { return }
    started = true
    planningCenter.open = { [browser, planningCenter] url in browser.open(url) { planningCenter.cancel() } }
    guard case .start = step, let data = try? store.read("kiosk"), let last = try? JSONDecoder().decode(KioskAddress.self, from: data),
      last.cookie != nil
    else { return }
    work { [self] in try await connect(last) }
  }

  private func work(_ body: @escaping () async throws -> Void) {
    guard !busy else { return }
    busy = true
    Task {
      defer { busy = false }
      do { try await body() } catch is CancellationError {} catch { errorMessage = error.localizedDescription }
    }
  }

  // MARK: Finding the kiosk

  /// A link without a kiosk in it only opens the App Clip.
  func opened(_ url: URL) {
    guard let link = PairingLink(url.absoluteString), link.id != kiosk?.id || session == nil else { return }
    planningCenter.cancel()
    leave()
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
    work { [self] in
      retry = nil
      var failure: Error = KioskError(status: 0, message: kioskText("The kiosk is not answering."))
      for url in link.addresses {
        // The link names the certificate, so a wrong device cannot answer.
        do { return try await connect(KioskAddress(id: link.id, name: url.host ?? kioskText("Kiosk"), url: url)) }
        catch {
          failure = error
          // Any other answer came from the right kiosk.
          if (error as? KioskError)?.status != 0 { throw error }
        }
      }
      retry = link
      throw failure
    }
  }
  private func connect(_ kiosk: KioskAddress) async throws {
    let connection = try NetworkConnection(kiosk)
    let status = try await connection.get("auth/status")
    if status["setupRequired"] as? Bool == true {
      throw KioskError(status: 409, message: kioskText("Set this kiosk up in the Service Timer app first."))
    }
    guard status["authenticated"] as? Bool == true else {
      step = .signIn(kiosk, planningCenter: status["planningCenter"] as? Bool == true)
      return
    }
    entered(kiosk, connection)
  }
  func startOver() {
    planningCenter.cancel()
    retry = nil
    step = .start
  }

  // MARK: Signing in

  func signInWithPlanningCenter(_ kiosk: KioskAddress) {
    work { [self] in
      let connection = try NetworkConnection(kiosk)
      defer { browser.close() }
      do { try await planningCenter.signIn(to: connection, kioskID: kiosk.id) }
      catch let error as KioskError where error.code == "not_connected" {
        step = .signIn(kiosk, planningCenter: false)
        throw error
      }
      entered(kiosk, connection)
    }
  }
  func signIn(_ kiosk: KioskAddress, _ username: String, _ password: String) {
    work { [self] in
      let connection = try NetworkConnection(kiosk)
      try await connection.post("auth/login", ["username": username.trimmingCharacters(in: .whitespaces), "password": password])
      entered(kiosk, connection)
    }
  }
  private func entered(_ kiosk: KioskAddress, _ connection: NetworkConnection) {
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
    work { [self] in try await connect(ended) }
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
