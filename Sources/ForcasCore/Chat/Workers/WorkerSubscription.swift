import Foundation
import OrcaProtocol

/// Ordered frames, bounded buffering and connection-scoped cleanup shared by both worker streams.
@MainActor
enum WorkerSubscription {
  static func refused(_ code: String?) -> Bool {
    switch code {
    case "method_not_found", "unsupported_method", "method_not_supported", "forbidden",
      "permission_denied", "unauthorized", "owner_required":
      true
    default: false
    }
  }

  static func start(
    client: any OrcaStreamingRpcTransport, method: String, params: [String: JSONValue],
    retry: Duration, receive: @escaping (JSONValue) -> Bool, lost: @escaping (Bool) -> Void
  ) -> Task<Void, Never> {
    Task {
      while !Task.isCancelled {
        let (frames, sink) = AsyncStream.makeStream(
          of: OrcaRpcStreamFrame.self, bufferingPolicy: .bufferingOldest(256))
        var refusal = false
        do {
          let id = try await client.subscribe(method: method, params: params) { frame in
            if case .dropped = sink.yield(frame) { sink.finish() }
            if !frame.ok || frame.result?["type"] == "end" || frame.result?["type"] == "error" {
              sink.finish()
            }
          }
          for await frame in frames {
            if Task.isCancelled { break }
            guard frame.ok, let raw = frame.result, raw["type"] != "error", raw["type"] != "end" else {
              refusal = refused(
                frame.refusal?.code ?? frame.errorCode ?? frame.result?["error"]?["code"]?.stringValue)
              break
            }
            guard receive(raw) else { break }
          }
          sink.finish()
          // Orca registers both streams under their request ID. The same unsubscribe releases either.
          // Use a fresh task so cancellation of the observing task cannot suppress remote cleanup.
          Task {
            await client.cancelLocalStream(requestId: id)
            _ = try? await client.call(
              method: "orchestration.workerApprovalsUnsubscribe",
              params: ["subscriptionId": .string(id)], timeoutSeconds: 3)
          }
        } catch {
          sink.finish()
          refusal = refused((error as? OrcaRpcError)?.situation)
        }
        guard !Task.isCancelled else { return }
        lost(refusal)
        guard !refusal else { return }
        do { try await Task.sleep(for: retry) } catch { return }
      }
    }
  }
}
