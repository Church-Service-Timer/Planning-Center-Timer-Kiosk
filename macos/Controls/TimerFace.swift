import SwiftUI

// Shared by the Mac apps and the App Clip of the iPhone app.

/// The current item and countdown, colored like the kiosk screen.
struct TimerFace: View {
  let timer: TimerState
  let size: Double
  var body: some View {
    VStack(spacing: size * 0.06) {
      Text(timer.name).foregroundStyle(.secondary).lineLimit(1)
      Text(timer.title).font(.system(size: max(13, size * 0.3), weight: .semibold)).multilineTextAlignment(.center).lineLimit(2)
      TimelineView(.periodic(from: .now, by: 0.1)) { _ in
        VStack(spacing: 4) {
          Text(countdown(timer.remaining))
            .font(.system(size: size, weight: .bold, design: .rounded)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.5)
            .foregroundStyle(timer.held || timer.remaining < 0 ? .red : timer.remaining <= Double(timer.warning) * 1000 ? .orange : .primary)
          Text(timer.status.isEmpty ? " " : timer.status).foregroundStyle(timer.held ? .red : .secondary)
        }
      }
      if let cue = timer.cue { Text(cue).font(.headline).foregroundStyle(.tint) }
    }
  }
}

extension View {
  func errorAlert(_ message: Binding<String?>) -> some View {
    alert("Service Timer", isPresented: Binding(get: { message.wrappedValue != nil }, set: { if !$0 { message.wrappedValue = nil } })) {
      Button(kioskText("OK")) {}
    } message: { Text(message.wrappedValue ?? "") }
  }
}
