import Foundation

/// Only the owner and turn that produced a tool can supply its result.
/// A missing agentId means the root, not a wildcard.
public struct OrcaChatScope: Hashable, Sendable {
  public let agent: String?
  public let transcriptAgent: String?
  public let attempt: Int
  public let turn: String?
  public let thread: Bool
  public let unknown: Bool

  public init(_ item: JSONValue = .null) {
    let owner = item["agentId"]?.stringValue
    agent = owner
    // The background task's own lifecycle card belongs to the agent that launched it.
    if let owner, item["producerKind"] == "background", let parent = item["parentAgentId"]?.stringValue,
      item["body"]?["blocks"]?.arrayValue?.contains(where: {
        $0["type"] == "background-task" && $0["taskId"]?.stringValue == owner
      }) == true
    {
      transcriptAgent = parent
    } else {
      transcriptAgent = owner
    }
    attempt = item["attempt"]?.intValue ?? 1
    let scope = item["turnScope"]
    turn = scope?["kind"]?.stringValue == "turn" ? scope?["turnItemId"]?.stringValue : nil
    unknown = scope?["kind"] == "unknown"
    thread = scope?["kind"]?.stringValue == "thread"
  }
}

public struct OrcaChatImage: Hashable, Sendable {
  public enum Source: Hashable, Sendable {
    case path(String)
    case data(String)
    case unavailable
  }
  public let source: Source
  public let alt: String?
  public enum Origin: Hashable, Sendable {
    case reference, assistant, viewed, generated, tool
  }
  public let origin: Origin

  public init(path: String?, url: String? = nil, alt: String? = nil, origin: Origin = .reference) {
    self.alt = alt
    self.origin = origin
    if let path, url == nil, !path.isEmpty {
      source = .path(path)
    } else if path == nil, let url, url.hasPrefix("data:image/") {
      source = .data(url)
    } else {
      // External URLs, file URLs and ambiguous sources never leave the decoder.
      source = .unavailable
    }
  }
}

/// Direct journal calls and calls embedded in message.blocks share this metadata.
/// The output lives in the projected kind and never replaces the original input.
public struct OrcaToolBlock: Equatable, Sendable {
  public let callID: String?
  public let result: Bool
  public let pairedInline: Bool
  public let command: JSONValue?
  /// What a search or a web tool looked for. Its summary names the folder instead.
  public let query: String?
  public let readPath: String?
  public let outputPaths: [String]
  public private(set) var exitCode: Int?
  public private(set) var duration: Int?
  public let tasks: OrcaTaskList?
  public private(set) var detailID: String?
  public private(set) var clipped: Bool

  public func mergingResult(_ result: Self) -> Self {
    var call = self
    call.detailID = result.detailID ?? detailID
    call.clipped = result.clipped
    call.exitCode = result.exitCode ?? exitCode
    call.duration = result.duration ?? duration
    return call
  }

  init(_ raw: JSONValue, fallback: String?, result: Bool, file: String?, allowPreviews: Bool, shortened: Bool)
  {
    let payload = raw["kind"] == "diff" ? raw["patch"] : raw["output"]
    clipped = payload?["truncated"]?.boolValue == true || raw["fullOutputItemId"]?.stringValue != nil
    detailID = raw["fullOutputItemId"]?.stringValue ?? (clipped && shortened ? fallback : nil)
    let supplied = raw["callId"]?.stringValue
    callID = supplied?.isEmpty == false ? supplied : fallback
    self.result = result
    pairedInline =
      raw["kind"] == "diff"
      || (raw["kind"] == "tool-call" && (raw["output"]?["head"] != nil || raw["output"]?.stringValue != nil))
    let input = OrcaChatBlock.normalized(raw["input"])
    command = input?["command"] ?? input?["cmd"] ?? input?.stringValue.map(JSONValue.string)
    query = input?.nonemptyString("pattern") ?? input?.nonemptyString("query") ?? input?.nonemptyString("url")
    readPath = allowPreviews ? file : nil
    outputPaths = allowPreviews ? raw["outputImagePaths"]?.stringArrayValue ?? [] : []
    exitCode = raw["exitCode"]?.intValue
    duration = raw["durationMs"]?.intValue
    let partial = raw["taskInputShortened"] == true
    tasks =
      allowPreviews && !result && (!shortened || partial)
      ? OrcaTaskList(name: raw["name"]?.stringValue ?? "", input: raw["input"], shortened: partial) : nil
  }
}

public enum OrcaChatNotice: Equatable, Sendable {
  case compacted, skipped, cleared, warning, failure, stopped, progress, information
}

public enum OrcaChatAnnotation: Equatable, Sendable {
  case plain
  case tool(OrcaToolBlock)
  case image(OrcaChatImage)
  case notice(OrcaChatNotice)
  case compactCommand, needsOrca
  case turn(user: String?, state: String, outcome: String?)
}

/// Keep the journal row atomic for revision, removal and pagination. Only split
/// its ordered parts for presentation, after the wire has reconstructed deltas.
public struct OrcaChatBlock: Equatable, Sendable {
  public let kind: OrcaChatItemKind
  public let annotation: OrcaChatAnnotation
  public let card: OrcaChatCard?

  public init(_ kind: OrcaChatItemKind, _ annotation: OrcaChatAnnotation = .plain, card: OrcaChatCard? = nil)
  {
    self.kind = kind
    self.annotation = annotation
    self.card = card
  }

  private static func cardBlock(_ card: OrcaChatCard, text: String? = nil) -> Self {
    Self(
      .systemNote(text: text?.nonEmpty ?? card.detail ?? card.title ?? card.name),
      .notice(.information), card: card)
  }

  static func parse(_ body: JSONValue, id: String, shortened: Bool = false) -> [Self] {
    switch body["kind"]?.stringValue {
    case "message":
      let cards = OrcaChatCard.embedded(body)

      let role = body["role"]?.stringValue ?? "assistant"
      let streaming = body["state"]?.stringValue == "running"
      let command = role == "user" && body["command"]?["name"]?.stringValue == "compact"
      var parts: [Self] = cards.map { cardBlock($0) }
      let imageCount =
        role == "user" ? (body["blocks"]?.arrayValue ?? []).filter { $0["type"] == "image-ref" }.count : 0
      var texts: [String] = []
      func flush() {
        guard !texts.isEmpty else { return }
        let text = texts.joined(separator: "\n\n")
        texts.removeAll(keepingCapacity: true)
        switch role {
        case "user": parts.append(Self(.userMessage(text: text), command ? .compactCommand : .plain))
        case "reasoning": parts.append(Self(.reasoning(text: text, isStreaming: streaming)))
        case "system", "tool": parts.append(Self(.systemNote(text: text)))
        default: parts.append(Self(.assistantMessage(text: text, isStreaming: streaming)))
        }
      }
      let blocks = body["blocks"]?.arrayValue ?? []
      // A Codex plan notification is a complete, display-only snapshot. Mark it paired so
      // a future unnamed tool result still goes to the real call that preceded it.
      if role == "system", !shortened, blocks.count == 1, let block = blocks.first,
        block["type"] == "text", let frame = block["providerFrame"],
        frame["provider"] == "codex", frame["kind"] == "notification:turn/plan/updated",
        frame["payload"]?["truncated"] != true, let head = frame["payload"]?["head"],
        OrcaTaskList(name: "update_plan", input: head) != nil
      {
        return parts + [
          tool(
            ["kind": "tool-call", "name": "update_plan", "input": head, "state": "completed", "output": ""],
            type: "tool-call", fallback: id)
        ]
      }
      let imageOrigin = imageOrigin(blocks, role: body["role"]?.stringValue)
      for block in blocks {
        let type = block["type"]?.stringValue
        let fields = OrcaChatCard.embedded(block)
        if !fields.isEmpty {
          flush()
          parts += fields.map { cardBlock($0, text: block["text"]?.stringValue) }
          if type == "text" && block["text"]?.stringValue?.isEmpty != false { continue }
        }
        if type == "text",
          OrcaChatText.isWordlessProviderFrame(block) || block["presentation"] == "provider-turn-start"
        {
          continue
        }
        // Only discard Codex's typed preview labels alongside a real image.
        // Identical words in user input, prose, code, and errors survive.
        if type == "text", imageOrigin != nil, isPreviewLabel(block) { continue }
        if type == "text", !isNotice(block, role: role) {
          if let raw = block["text"]?.stringValue {
            let text = OrcaChatText.withoutSentImagePromptMarkers(raw, count: imageCount)
            if !text.isEmpty { texts.append(text) }
          }
          continue
        }
        flush()
        switch type {
        case "text": parts.append(notice(block, id: id))
        case "image-ref":
          let ref = OrcaChatImage(
            path: block["path"]?.stringValue, url: block["url"]?.stringValue, alt: block["alt"]?.stringValue,
            origin: imageOrigin ?? .reference)
          parts.append(Self(.systemNote(text: "[Image]"), .image(ref)))
        case "tool-call", "tool-result":
          parts.append(
            tool(
              block, type: type, fallback: nil, allowPreviews: body["role"] == "assistant",
              shortened: shortened))
        case "subagent-group":
          parts += (block["agents"]?.arrayValue ?? []).compactMap(task)
        case "subagent", "background-task":
          if let entry = task(block) { parts.append(entry) }
        default:
          if let type { parts.append(cardBlock(.init(type, block))) }
        }
      }
      flush()
      return parts
    case "tool-call", "diff", "tool-result":
      return [tool(body, type: body["kind"]?.stringValue, fallback: id, shortened: shortened)]
    case "status", "turn":
      let cards = OrcaChatCard.embedded(body)

      if let turn = body["kind"]?.stringValue == "turn" ? body : body["turnLifecycle"],
        let state = turn["state"]?.stringValue
      {
        return [
          Self(
            .systemNote(text: ""),
            .turn(user: turn["userItemId"]?.stringValue, state: state, outcome: turn["outcome"]?.stringValue))
        ] + cards.map { cardBlock($0) }
      }
      if !cards.isEmpty { return cards.map { cardBlock($0, text: body["text"]?.stringValue) } }
      if OrcaChatText.isWordlessProviderFrame(body) || body["presentation"] == "provider-turn-start" {
        return [Self(.systemNote(text: ""))]
      }
      // Preserve displayable status text. A provider frame is an opaque host
      // fallback, not authority to execute, load a path, or infer an outcome.
      return [notice(body, id: id)]
    case "approval", "question": return []
    default:
      guard let kind = body["kind"]?.stringValue else { return [] }
      return [cardBlock(.init(kind, body))]
    }
  }

  private static func imageOrigin(_ blocks: [JSONValue], role: String?) -> OrcaChatImage.Origin? {
    guard role == "assistant", blocks.contains(where: { $0["type"] == "image-ref" }) else { return nil }
    var origin = OrcaChatImage.Origin.assistant
    for block in blocks where block["type"] == "text" {
      if block["presentation"] == "generated-image" { return .generated }
      if block["presentation"] == "image-operation" { origin = .viewed }
    }
    return origin
  }

  private static func isPreviewLabel(_ block: JSONValue) -> Bool {
    guard block["failure"] == nil, block["orcaStop"] == nil, block["tone"] == nil else { return false }
    switch block["presentation"]?.stringValue {
    case "image-operation": return block["text"] == "Viewed image"
    case "generated-image": return block["text"] == "Generated image"
    default: return false
    }
  }

  private static func isNotice(_ raw: JSONValue, role: String) -> Bool {
    guard role != "user" else { return false }
    if raw["failure"]?.objectValue != nil || raw["orcaStop"]?.objectValue != nil { return true }
    if ["warning", "error"].contains(raw["tone"]?.stringValue) { return true }
    if ["compaction", "compaction-skipped", "context-cleared", "turn-notice", "image-operation"].contains(
      raw["presentation"]?.stringValue)
    {
      return true
    }
    return role == "system"
  }

  private static func notice(_ raw: JSONValue, id: String) -> Self {
    let tone = raw["tone"]?.stringValue
    let presentation = raw["presentation"]?.stringValue
    let notice: OrcaChatNotice
    let text = raw["text"]?.stringValue ?? ""
    if raw["failure"]?.objectValue != nil || tone == "error"
      || (presentation == "image-operation" && text == "Image generation failed")
    {
      notice = .failure
    } else if raw["orcaStop"]?.objectValue != nil {
      notice = .stopped
    } else if presentation == "compaction-skipped" || (tone == "warning" && legacySkip(id)) {
      notice = .skipped
    } else if tone == "warning" {
      notice = .warning
    } else if presentation == "compaction" {
      notice = .compacted
    } else if presentation == "context-cleared" || raw["contextClear"]?.objectValue != nil {
      notice = .cleared
    } else if presentation != nil || tone != nil || raw["contextClear"] != nil || raw["threadGoal"] != nil {
      notice = .information
    } else {
      notice = .progress
    }
    return Self(.systemNote(text: text), .notice(notice))
  }

  private static func legacySkip(_ id: String) -> Bool {
    let parts = id.split(separator: ":", omittingEmptySubsequences: false)
    guard parts.count == 4, parts[0] == "legacy", parts[1] == "omp",
      let record = parts[3].removingPercentEncoding, record.hasPrefix("item:p:"),
      let key = record.split(whereSeparator: { $0 == "/" || $0 == ":" }).last
    else { return false }
    return key.hasPrefix("compaction%3Acompact%3A")
  }

  private static func task(_ value: JSONValue) -> Self? {
    guard let label = value["label"]?.stringValue, let state = value["state"]?.stringValue else { return nil }
    let card = OrcaChatCard(value["type"]?.stringValue ?? "subagent", value)
    let text = [
      "\(label) · \(card.workflowLimit?.message ?? state)", value["lastMessage"]?.stringValue,
      value["summary"]?.stringValue,
      value["error"]?.stringValue
    ]
    .compactMap { $0 }.joined(separator: "\n")
    return Self(
      .systemNote(text: text),
      .notice(
        state == "failed" || value["error"]?.stringValue != nil
          ? .failure : card.workflowLimit == nil ? .information : .warning),
      card: card)
  }

  private static func tool(
    _ raw: JSONValue, type: String?, fallback: String?, allowPreviews: Bool = true, shortened: Bool = false
  )
    -> Self
  {
    let result = type == "tool-result"
    let diff = type == "diff"
    let name = diff ? "Diff" : (raw["name"]?.stringValue ?? (result ? "Tool result" : "tool"))
    var state = raw["state"]?.stringValue ?? (diff || result ? "completed" : "unknown")
    if result, raw["isError"]?.boolValue == true { state = "failed" }
    if state == "failed" && raw["endedAs"]?.stringValue == "interrupted" { state = "interrupted" }
    let input = normalized(raw["input"])
    let summary =
      diff
      ? (raw["paths"]?.stringArrayValue?.joined(separator: "\n") ?? raw["path"]?.stringValue)
      : summarize(input)
    let payload = diff ? raw["patch"] : raw["output"]
    var output = payload?["head"]?.stringValue ?? payload?.stringValue
    if payload?["truncated"]?.boolValue == true || raw["fullOutputItemId"]?.stringValue != nil {
      output = (output ?? "") + (payload?["byteLength"]?.intValue.map { "\n… (\($0) bytes)" } ?? "\n…")
    }
    let metadata = OrcaToolBlock(
      raw, fallback: result ? nil : fallback, result: result,
      file: imageRead(name, input: input, mcp: raw["mcpIdentity"]),
      allowPreviews: allowPreviews && type == "tool-call", shortened: shortened)
    return Self(
      .toolCall(name: name, state: state, inputSummary: summary, outputPreview: output), .tool(metadata))
  }

  fileprivate static func normalized(_ input: JSONValue?) -> JSONValue? {
    if let value = input?.stringValue, value.utf8.count < 65_536, value.first == "{",
      let dict = try? JSONValue.decode(from: value), dict.objectValue != nil
    {
      return dict
    }
    return input
  }

  private static func summarize(_ input: JSONValue?) -> String? {
    if let text = input?.stringValue, !text.isEmpty { return String(text.prefix(512)) }
    for key in ["command", "cmd", "file_path", "filePath", "path", "pattern", "query", "url", "description"] {
      if let value = input?[key]?.stringValue, !value.isEmpty { return String(value.prefix(512)) }
      if let args = input?[key]?.stringArrayValue { return String(args.joined(separator: " ").prefix(512)) }
    }
    return nil
  }

  private static func imageRead(_ name: String, input: JSONValue?, mcp: JSONValue?) -> String? {
    guard
      ["read", "readfile", "read_file", "view_image", "viewimage", "open_image"].contains(name.lowercased()),
      mcp == nil, input?["command"] == nil, input?["cmd"] == nil,
      let path = ["file_path", "filePath", "path", "notebook_path"].compactMap({ input?[$0]?.stringValue })
        .first,
      path.hasPrefix("/") || path.hasPrefix("\\\\") || (path.count > 2 && path.dropFirst().hasPrefix(":\\")),
      let ext = path.split(separator: ".").last?.lowercased(),
      ["jpg", "jpeg", "gif", "webp", "avif", "heic", "heif", "png", "bmp", "tiff", "tif"].contains(ext)
    else { return nil }
    return path
  }
}
