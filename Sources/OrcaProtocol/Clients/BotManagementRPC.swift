import Foundation

/// Orca keeps S2 for existing Bots but no longer offers it in the picture picker.
public struct OrcaBotMascot: Identifiable, Equatable, Sendable {
  public let id: String
  public var avatar: String { "mascot:" + id }

  public static let choices = [
    "A1", "B1", "D1", "E1", "F1", "G1", "H1", "H2", "I1", "J1",
    "K2", "L2", "M1", "N1", "O1", "P3", "Q1", "R3", "T1"
  ].map(Self.init)
}

/// Only a square PNG can travel through bots.avatar.upload. An upload label is a host-issued
/// version, never a value to send in bots.create or bots.update.
public struct OrcaBotPicture: Equatable, Sendable {
  public static let side = 512
  public static let maxSourceBytes = 10 * 1024 * 1024
  public static let maxBytes = 2 * 1024 * 1024
  static let signature: [UInt8] = [137, 80, 78, 71, 13, 10, 26, 10]
  // Orca's 1 MiB sealed frame, less sealing, the request envelope and room for the Bot ID.
  static let pairedBudget = 1024 * 1024 / 4 * 3 - 128 - 4096 - 1024

  public let png: Data

  public init?(png: Data) {
    guard png.count >= 24, png.count <= Self.maxBytes,
      png.starts(with: Self.signature + [0, 0, 0, 13, 73, 72, 68, 82])
    else { return nil }
    let width = png.dropFirst(16).prefix(4)
    let height = png.dropFirst(20).prefix(4)
    guard width == height, (Self.side...2000).contains(width.reduce(0) { $0 * 256 + Int($1) }) else {
      return nil
    }
    // JSONEncoder escapes '/' in base64. Budget the actual wire length, not just the file size.
    let base64 = png.base64EncodedString()
    guard base64.utf8.count <= Self.pairedBudget,
      let encoded = try? JSONValue.string(base64).encodeToData(), encoded.count <= Self.pairedBudget
    else { return nil }
    self.png = png
  }
}

extension CompanionRPC {
  public func setMascot(_ mascot: OrcaBotMascot, for botID: String) async throws -> OrcaBot {
    let result = try await client.call(
      method: "bots.update",
      params: ["botId": .string(botID), "updates": ["avatar": .string(mascot.avatar)]],
      timeoutSeconds: 15)
    guard let bot = result["bot"].flatMap(OrcaBot.parse), bot.id == botID, bot.avatar == mascot.avatar
    else { throw OrcaRpcError.invalidResponse }
    return bot
  }

  /// An explicit Save, as in Orca's picker. No automatic write when generation finishes.
  public func uploadAvatar(_ picture: OrcaBotPicture, for botID: String) async throws -> OrcaBot {
    let result = try await client.call(
      method: "bots.avatar.upload",
      params: ["botId": .string(botID), "png": .string(picture.png.base64EncodedString())],
      timeoutSeconds: 30)
    guard let bot = result["bot"].flatMap(OrcaBot.parse), bot.id == botID,
      let avatar = bot.avatar, avatar.hasPrefix("upload:"), avatar.count > 7
    else { throw OrcaRpcError.invalidResponse }
    return bot
  }

  /// A concurrent upload may have changed the picture since bots.list. Older hosts omit the label.
  public func readAvatar(for bot: OrcaBot) async throws -> Data? {
    let result = try await client.call(
      method: "bots.avatar.read", params: ["botId": .string(bot.id)], timeoutSeconds: 4)
    if result["png"] == .null { return nil }
    guard result["avatar"] == nil || result["avatar"]?.stringValue == bot.avatar,
      let encoded = result["png"]?.stringValue,
      encoded.utf8.count <= (OrcaBotPicture.maxBytes + 2) / 3 * 4,
      let data = Data(base64Encoded: encoded), data.count <= OrcaBotPicture.maxBytes,
      data.starts(with: OrcaBotPicture.signature)
    else { throw OrcaRpcError.invalidResponse }
    return data
  }

  /// Omit deleteFolder, matching Orca's owner confirmation. The home, soul and memory stay on disk.
  public func deleteBot(_ botID: String) async throws {
    let result = try await client.call(
      method: "bots.delete", params: ["botId": .string(botID)], timeoutSeconds: 30)
    guard result["deleted"] == true else { throw OrcaRpcError.invalidResponse }
  }
}
