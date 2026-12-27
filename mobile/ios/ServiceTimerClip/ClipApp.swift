import StoreKit
import SwiftUI

@main struct ClipApp: App {
  @State private var model = ClipModel()

  var body: some Scene {
    WindowGroup {
      ClipView(model: model)
        .tint(KioskColors.accent)
        .preferredColorScheme(.dark)
        .onContinueUserActivity(NSUserActivityTypeBrowsingWeb) { activity in
          if let url = activity.webpageURL { model.opened(url) }
        }
        .task { model.start() }
    }
  }
}

struct ClipView: View {
  @Bindable var model: ClipModel

  var body: some View {
    NavigationStack {
      if case .start = model.step, let session = model.session {
        TimerScreen(model: model, session: session)
      } else {
        Group {
          switch model.step {
          case .start: StartScreen(model: model)
          case .confirm(let link): ConfirmScreen(model: model, link: link)
          case .signIn(let kiosk, let planningCenter): SignInScreen(model: model, kiosk: kiosk, planningCenter: planningCenter)
          }
        }
        .disabled(model.busy)
        .overlay { if model.busy { ProgressView().controlSize(.large) } }
      }
    }
    .errorAlert($model.errorMessage)
  }
}

private extension View {
  /// Dark text, because the accent color is light.
  func mainButton() -> some View { buttonStyle(.borderedProminent).foregroundStyle(KioskColors.onAccent).controlSize(.large) }
}

private struct StartScreen: View {
  let model: ClipModel
  @State private var scanning = false

  var body: some View {
    ContentUnavailableView {
      Label("Service Timer", systemImage: "timer")
    } description: {
      Text(kioskText("Scan the code on the kiosk's screen to run its timer. Your phone must use the same network."))
    } actions: {
      Button(kioskText("Scan kiosk code"), systemImage: "qrcode.viewfinder") { scanning = true }.mainButton()
      if !model.retry.isEmpty { Button(kioskText("Try Again")) { model.tryAgain() } }
    }
    .foregroundStyle(KioskColors.text, KioskColors.muted)
    .sheet(isPresented: $scanning) { CodeScanner { model.scanned($0) } }
  }
}

private struct ConfirmScreen: View {
  let model: ClipModel
  let link: PairingLink

  var body: some View {
    ContentUnavailableView {
      Label(kioskText("Connect to this kiosk?"), systemImage: "tv")
    } description: {
      Text(link.addresses.compactMap(\.host).joined(separator: "\n")).monospaced()
      Text(kioskText("Continue only if the code came from your church."))
    } actions: {
      Button(kioskText("Connect")) { model.connect(link) }.mainButton()
      Button(kioskText("Cancel"), role: .cancel) { model.cancel() }
    }
  }
}

private struct SignInScreen: View {
  let model: ClipModel
  let kiosk: KioskAddress
  let planningCenter: Bool
  @State private var username = ""
  @State private var password = ""

  var body: some View {
    Form {
      if planningCenter {
        Section {
          Button(kioskText("Sign in with Planning Center")) { model.signInWithPlanningCenter(kiosk) }
        } footer: { Text(kioskText("Use your Planning Center account. It must belong to this kiosk's church.")) }
      }
      Section {
        TextField(kioskText("Username"), text: $username).textContentType(.username).textInputAutocapitalization(.never).autocorrectionDisabled()
        SecureField(kioskText("Password"), text: $password).textContentType(.password).onSubmit(signIn)
        Button(kioskText("Sign In"), action: signIn).disabled(username.isEmpty || password.isEmpty)
      } footer: { Text(kioskText("Use a kiosk account, not your Planning Center account.")) }
    }
    .navigationTitle(kioskText("Sign in to %@", kiosk.name))
    .navigationBarTitleDisplayMode(.inline)
    .toolbar { Button(kioskText("Cancel"), role: .cancel) { model.cancel() } }
  }
  private func signIn() {
    guard !username.isEmpty, !password.isEmpty else { return }
    model.signIn(kiosk, username, password)
  }
}

private struct TimerScreen: View {
  let model: ClipModel
  @Bindable var session: KioskSession
  @State private var releasing: TimerState?
  @State private var replacing: ServiceSelection?
  @State private var offeringApp = false

  var body: some View {
    List {
      if !session.reachable {
        Label(kioskText("Reconnecting to the kiosk…"), systemImage: "wifi.exclamationmark").foregroundStyle(KioskColors.warning)
      }
      if let timer = session.timer {
        if let control = timer.control, control.enabled { controller(control, role: timer.role) }
        if timer.loaded {
          Section { controls(timer) }
          Section { ForEach(timer.items) { row($0, timer) } }
        } else {
          Text(kioskText("No service loaded")).foregroundStyle(.secondary)
        }
        if session.canOperate, !session.services.isEmpty { services(timer) }
      } else {
        ProgressView().frame(maxWidth: .infinity)
      }
    }
    .navigationTitle(model.kiosk?.name ?? "Service Timer")
    .navigationBarTitleDisplayMode(.inline)
    .toolbar {
      Menu(kioskText("More"), systemImage: "ellipsis.circle") {
        Button(kioskText("Get the full app"), systemImage: "arrow.down.app") { offeringApp = true }
        Button(kioskText("Sign Out"), systemImage: "rectangle.portrait.and.arrow.right", role: .destructive) { model.signOut() }
      }
    }
    .appStoreOverlay(isPresented: $offeringApp) { SKOverlay.AppClipConfiguration(position: .bottom) }
    .errorAlert($session.errorMessage)
    .confirmationDialog(kioskText("Release the emergency hold?"), isPresented: shown($releasing), titleVisibility: .visible, presenting: releasing) { held in
      Button(kioskText("Release Hold")) { session.command("releaseHold", confirmed: held) }
    } message: { _ in Text(kioskText("The timer stays paused.")) }
    .confirmationDialog(kioskText("Replace the current timer?"), isPresented: shown($replacing), titleVisibility: .visible, presenting: replacing) { selection in
      Button(kioskText("Load %@", selection.service.name)) { load(selection) }
    } message: { _ in Text(kioskText("The service loads fresh from Planning Center.")) }
    .task(id: ObjectIdentifier(session)) {
      await session.run()
      if session.signedOut, model.session === session { model.sessionEnded() }
    }
  }

  private func shown<Value>(_ value: Binding<Value?>) -> Binding<Bool> {
    Binding(get: { value.wrappedValue != nil }, set: { if !$0 { value.wrappedValue = nil } })
  }
  private func load(_ selection: ServiceSelection) { session.attempt { try await session.load(selection) } }

  private func controller(_ control: TimerControl, role: String) -> some View {
    HStack {
      Text(control.status).foregroundStyle(.secondary)
      Spacer()
      // Only an administrator's app can take control away from another device.
      if let action = control.handoff(role: role), action == "take" || control.mine {
        Button(action == "take" ? kioskText("Take control") : kioskText("Release control")) {
          session.changeControl(action, revision: control.revision)
        }
      }
    }
  }

  private func controls(_ timer: TimerState) -> some View {
    let locked = !session.canControl || timer.held
    return VStack(spacing: 20) {
      TimerFace(timer: timer, size: 72)
      HStack(spacing: 12) {
        Button(kioskText("Back"), systemImage: "backward.fill") { session.step(-1) }.disabled(locked || timer.index <= 0)
        Button(timer.running ? kioskText("Pause") : kioskText("Start"), systemImage: timer.running ? "pause.fill" : "play.fill") { session.toggle() }
          .mainButton().disabled(locked)
        Button(kioskText("Next"), systemImage: "forward.fill") { session.step(1) }.disabled(locked || timer.index >= timer.items.count - 1)
      }.labelStyle(.iconOnly).font(.title2).controlSize(.large)
      HStack(spacing: 12) {
        Button(timer.held ? kioskText("Release Hold…") : kioskText("Emergency Hold"), systemImage: "hand.raised.fill") {
          if timer.held { releasing = timer } else { session.command("hold") }
        }.tint(KioskColors.danger).disabled(!session.canOperate || (timer.held && !session.canControl))
        Button(kioskText("Undo"), systemImage: "arrow.uturn.backward") { session.command("undo") }.disabled(!timer.canUndo || !session.canControl)
      }
    }
    .buttonStyle(.bordered)
    .frame(maxWidth: .infinity).padding(.vertical, 12)
  }

  private func row(_ item: TimerState.Item, _ timer: TimerState) -> some View {
    Button { session.command("jump", ["index": item.id]) } label: {
      HStack {
        Text(item.title).fontWeight(item.id == timer.index ? .semibold : .regular)
        Spacer()
        Text(item.seconds > 0 ? countdown(Double(item.seconds) * 1000) : "–").monospacedDigit().foregroundStyle(.secondary)
      }
    }
    .foregroundStyle(item.id == timer.index ? KioskColors.accent : KioskColors.text)
    .disabled(!session.canControl || timer.held)
    .accessibilityAddTraits(item.id == timer.index ? .isSelected : [])
  }

  private func services(_ timer: TimerState) -> some View {
    Section(kioskText("Services")) {
      ForEach(session.services) { service in
        Button(service.name) {
          let selection = ServiceSelection(service: service, revision: timer.revision)
          if timer.loaded { replacing = selection } else { load(selection) }
        }.disabled(!session.canControl || timer.held)
      }
    }
  }
}
