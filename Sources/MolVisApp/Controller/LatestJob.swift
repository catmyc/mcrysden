import Foundation

/// Background work of which only the newest request counts.
///
/// Starting it again, or cancelling it, drops the previous request: its result is never delivered.
/// The work gets a function that tells whether it should stop early. Use it on the main thread.
final class LatestJob {
    private var token: MainWindowController.CoordinationCancellationToken?
    private let quality: DispatchQoS.QoSClass

    init(quality: DispatchQoS.QoSClass = .userInitiated) { self.quality = quality }

    deinit { token?.cancel() }

    var isRunning: Bool { token != nil }

    func cancel() {
        token?.cancel()
        token = nil
    }

    /// - Parameters:
    ///   - delay: Waits this long first, so that a series of quick changes starts the work once.
    ///   - deliver: Receives the result on the main thread, unless a newer request replaced this one.
    func start<Value>(after delay: TimeInterval = 0,
                      work: @escaping (_ isCancelled: @escaping () -> Bool) -> Value,
                      deliver: @escaping (Value) -> Void) {
        cancel()
        let token = MainWindowController.CoordinationCancellationToken()
        self.token = token
        DispatchQueue.global(qos: quality).asyncAfter(deadline: .now() + delay) { [weak self] in
            guard !token.isCancelled() else { return }
            let value = work(token.isCancelled)
            guard !token.isCancelled() else { return }
            DispatchQueue.main.async {
                // Checked again here: only the main thread cancels, so this answer is final.
                guard let self, self.token === token else { return }
                self.token = nil
                deliver(value)
            }
        }
    }
}
