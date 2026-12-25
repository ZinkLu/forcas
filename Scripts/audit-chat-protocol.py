#!/usr/bin/env python3
"""Check Forcas chat contracts, using a read-only Orca checkout when available."""
import argparse
import os
import re
import subprocess
import sys
from pathlib import Path

parser = argparse.ArgumentParser(
    description="Check Forcas chat contracts, using a read-only Orca checkout when available."
)
parser.add_argument(
    "orca_repo",
    nargs="?",
    default=None,
    help="Path to a read-only Orca checkout (defaults to ORCA_REPO or ~/code/opensources/orca-repo).",
)
parser.add_argument(
    "--require-upstream",
    action="store_true",
    help="Fail instead of exiting 0 in local-only mode when the Orca checkout is unavailable.",
)
args = parser.parse_args()

sources = Path(__file__).resolve().parent.parent / "Sources"
root = sources / "ForcasChatUI"
checkout = Path(
    args.orca_repo
    if args.orca_repo is not None
    else os.getenv("ORCA_REPO", str(Path.home() / "code/opensources/orca-repo"))
)
shared = checkout / "src" / "shared"
registry = (root / "Transcript" / "ChatRegistry.swift").read_text()
manifest = (root / "ORCA_PROTOCOL_MANIFEST.md").read_text()


def content(name):
    path = shared / name
    if not path.is_file():
        sys.exit(f"Chat audit: missing upstream declaration {path}. Check ORCA_REPO.")
    return path.read_text()


def field(name):
    match = re.search(r"static let " + name + r"\b[^=]*=\s*\[(.*?)\]", registry, re.S)
    if not match:
        raise ValueError("Missing registry field " + name)
    return match.group(1)


def swift_set(name):
    return set(re.findall(r'"([\w-]+)"', field(name)))


def union_members(source, name):
    table = re.search(r"export type " + name + r" =\s*\n((?:\s*\| [\w]+\n)+)", source)
    if not table:
        raise ValueError("Cannot read union " + name)
    return re.findall(r"\| (\w+)", table.group(1))


def check(label, upstream, local):
    missing = upstream - local
    retired = local - upstream
    undocumented = {key for key in upstream if chr(96) + key + chr(96) not in manifest}
    if missing or retired or undocumented or not upstream:
        print(f"{label} missing {sorted(missing)}, retired {sorted(retired)}, undocumented {sorted(undocumented)}")
        return False
    print(f"{label} verified {len(upstream)} kinds")
    return True


worker_methods = {
    "orchestration." + name for name in (
        "workerDockRead", "workerDockSubscribe", "workerDockStop", "workerDockAcknowledge",
        "workerDockResult", "workerApprovalsSubscribe", "workerApprovalsUnsubscribe",
        "approvalAnswer", "sessionWorkers", "partyLocation", "partyOpen", "workerRead",
        "workerAutoClose", "workerKeepOpen", "workerList",
    )
}
worker_capabilities = {
    "agent-session.background-task-stop.v1",
    "agent-session.background-task-row-stop.v1",
    "agent-session.background-task-child-views.v1",
    "orchestration.person-approvals.v1",
}
owner_capabilities = {
    "orchestration.paired-worker-approvals.v1",
    "orchestration.paired-worker-dock-owner.v1",
}
# Forcas was written against the Orca of this day. An older checkout can lack the newest methods.
catalog_day = "2026-12-22"
state_fields = {
    "workerDock", "tasks", "settledTasks", "supportsTaskStop", "supportsStopAll",
    "children", "incomplete", "commandDetailsAvailable",
}
page_fields = {"backgroundTasks", "subagentRoster"}
snapshot_fields = {"backgroundTasks", "queuedMessages", "activity", "working", "currentRequests"}


def require(label, expected, actual):
    missing = expected - actual
    if missing:
        sys.exit(f"Chat audit: {label} missing {sorted(missing)}")


def region(text, start, end):
    match = re.search(start + r"(.*?)(?=" + end + r"|\Z)", text, re.S | re.M)
    if not match:
        sys.exit(f"Chat audit: cannot find {start}")
    return match.group(1)


def swift_fields(text):
    return set(re.findall(r'"(\w+)"', re.sub(r"//[^\n]*", "", text)))


def swift(folder):
    """Every line of code under a folder, without its comments."""
    return "\n".join(re.sub(r"^\s*//[^\n]*", "", path.read_text(), flags=re.M) for path in folder.rglob("*.swift"))


def called(text):
    return set(re.findall(r'\b(?:method:|let method =)\s*"([\w.]+)"', text))


def local_contract():
    """Check each consumer separately. A model field alone does not prove stream propagation."""
    core = sources / "ForcasCore"
    wire = sources / "OrcaProtocol" / "Wire"
    models = (wire / "OrcaModels.swift").read_text()
    store = (core / "Store" / "ForcasStore.swift").read_text()
    timeline = (core / "Chat" / "Session" / "ChatTimeline.swift").read_text()
    state = (wire / "BackgroundTaskState.swift").read_text()
    client = (wire / "OrcaClientCapabilities.swift").read_text()
    interactive = region(client, r"static let interactive:\s*\[String\]\s*=\s*\[", r"^\s*\]")
    require("interactive worker capabilities", worker_capabilities,
            set(re.findall(r'"([\w.-]+)"', re.sub(r"//[^\n]*", "", interactive))))
    factory = (core / "Connection" / "TransportFactory.swift").read_text()
    if not re.search(r"\bcapabilities:\s*OrcaClientCapabilities\.interactive\b", re.sub(r"//[^\n]*", "", factory)):
        sys.exit("Chat audit: interactive capabilities missing from the WebSocket handshake")
    host = (wire / "ChatModels.swift").read_text()
    require("paired worker gates", owner_capabilities,
            set(re.findall(r'flags\.contains\("([\w.-]+)"\)', re.sub(r"//[^\n]*", "", host))))
    require("history decoder", page_fields, swift_fields(region(models, r"struct OrcaHistoryPage\b", r"^}")))
    require("status decoder", {"backgroundTasks", "children"},
            swift_fields(region(models, r"struct OrcaSessionStatus\b", r"^}")))
    require("BackgroundTaskState", state_fields, swift_fields(region(state, r"struct BackgroundTaskState\b", r"^}")))
    snapshot = region(store, r'case "snapshot", "reset":', r'case "batch":')
    require("snapshot/reset forwarding", snapshot_fields, swift_fields(region(snapshot, r"for key in \[", r"\]")))
    fingerprint = region(timeline, r"struct ChatPageFingerprint\b", r"^}")
    require("history fingerprint", page_fields, swift_fields(fingerprint))
    for method in ("stageBatch", "installChatPage"):
        body = region(timeline, r"func " + method + r"\(", r"^  \}")
        require(method, page_fields, swift_fields(region(body, r"chat\.observeWorkers\(", r"newRow:")))
    methods = called(swift(core / "Chat")) | called(swift(wire.parent / "Clients"))
    require("RPC consumers", worker_methods | {"agentSession.rewind", "agentSession.backgroundCommand",
                                               "agentSession.cancel"}, methods)
    require("worker manifest", worker_methods | page_fields | state_fields | worker_capabilities | owner_capabilities,
            set(re.findall(r"\x60([\w.-]+)\x60", manifest)))
    require("sent-session-request registry", {"sentSessionRequest"}, swift_fields(field("statusFields")))
    print(f"Local chat fields, {len(worker_methods)} orchestration RPC consumers, "
          f"{len(worker_capabilities)} client capabilities and {len(owner_capabilities)} owner gates verified")


def upstream_contract():
    wire = content("agent-session/agent-session-wire.ts")
    state = content("agent-session/background-tasks/agent-session-background-task-wire.ts")
    capabilities = "\n".join(content(name) for name in (
        "agent-session/capabilities/agent-session-runtime-capabilities.ts",
        "agent-session/background-tasks/agent-session-background-task-child-views-capability.ts",
        "orchestration/orchestration-runtime-capabilities.ts",
    ))
    require("upstream worker capabilities", worker_capabilities | owner_capabilities,
            set(re.findall(r"'([\w.-]+)'", re.sub(r"//[^\n]*", "", capabilities))))
    fields = lambda text: set(re.findall(r"^\s*(\w+)\??:", text, re.M))
    declaration = lambda text, name: region(text, r"export type " + name + r"\s*=", r"^export ")
    require("upstream history", page_fields, fields(declaration(wire, "AgentSessionHistoryPage")))
    require("upstream status", {"backgroundTasks", "children"}, fields(declaration(wire, "AgentSessionStatusSummary")))
    require("upstream background state", state_fields, fields(declaration(state, "AgentSessionBackgroundTaskState")))
    stream = declaration(wire, "AgentSessionSubscribeEvent")
    for event in ("snapshot", "batch", "reset"):
        branch = region(stream, r"type:\s*'" + event + "'", r"^\s*\}")
        if not re.search(r"^\s*backgroundTasks\?:\s*AgentSessionBackgroundTaskState\s*\|\s*null\b", branch, re.M):
            sys.exit(f"Chat audit: upstream {event}.backgroundTasks missing or changed")
    methods = checkout / "src/main/runtime/rpc/methods/orchestration"
    definitions = "\n".join(path.read_text() for path in methods.rglob("*.ts") if ".test." not in path.name)
    registered = set(re.findall(r"\bname:\s*'(orchestration\.\w+)'", definitions))
    if re.search(r"\bname:\s*ORCHESTRATION_SESSION_WORKERS_METHOD\b", definitions):
        registered.update(re.findall(r"ORCHESTRATION_SESSION_WORKERS_METHOD\s*=\s*'([^']+)'",
                                     content("orchestration-session-workers.ts")))
    require("upstream RPC registration", worker_methods, registered)
    family = {name for name in registered if name.startswith(("orchestration.workerDock", "orchestration.workerApprovals"))}
    require("worker RPC audit coverage", family, worker_methods)
    print("Upstream history, snapshot, batch, reset, status, background task and worker RPC declarations verified")
    registered_calls()


def registered_calls():
    """Forcas may not call a method that Orca does not have."""
    catalog = shared / "rpc-contract" / "rpc-params-catalog.generated.ts"
    if not catalog.is_file():
        print("Orca's method catalog is missing from this checkout. The names Forcas calls were not compared.")
        return
    known = set(re.findall(r"^  '([\w.]+)'(?::|,|$)", catalog.read_text(), re.M))
    clients = swift(sources / "OrcaProtocol" / "Clients")
    spaces = {name.split(".")[0] for name in known}
    # A client also hands a name to a helper of its own.
    named = {name for name in re.findall(r'"([a-z]\w*(?:\.\w+)+)"', clients) if name.split(".")[0] in spaces}
    used = named | called(clients) | called(swift(sources / "ForcasCore"))
    day = subprocess.run(["git", "-C", str(checkout), "log", "-1", "--format=%cs"], capture_output=True, text=True).stdout.strip()
    if used - known and day and day < catalog_day:
        # Forcas works without these on such a host.
        print(f"This Orca checkout is from {day}, too old to have {sorted(used - known)}")
        return
    require("Orca's method catalog", used, known)
    print(f"{len(used)} RPC methods are registered in Orca")


local_contract()
if not checkout.exists():
    if args.require_upstream:
        sys.exit(
            f"Chat audit [FAILED]: --require-upstream set, but Orca checkout was not found at {checkout}."
        )
    print(
        f"Chat audit [LOCAL-ONLY]: no Orca checkout at {checkout}; upstream declarations were NOT verified. "
        "Set ORCA_REPO (and pass --require-upstream to enforce) to compare upstream declarations."
    )
    sys.exit(0)

upstream_contract()
journal = content("agent-session/journal/agent-session-journal-types.ts")
direct = content("agent-journal-orca-card-items.ts")
supporting = [
    journal,
    direct,
    content("agent-session/journal/agent-journal-creation-facts.ts"),
    content("bots/bot-item-note.ts"),
]
native = content("native-chat/native-chat-types.ts")
bots = content("native-chat/bot-cards/native-chat-bot-card-kind.ts")


def kinds(names, sources, tag):
    result = set()
    for name in names:
        values = set()
        for source in sources:
            item = re.search(r"export type " + name + r"\s*=\s*([^=]*?)\b" + tag + r":\s*'([\w-]+)'", source, re.S)
            if item:
                values.add(item.group(2))
        if not values and name == "AgentJournalStatusItem":
            values = {"status"}
        if len(values) != 1:
            raise ValueError("Check discriminator for " + name)
        result.update(values)
    return result


members = union_members(journal, "AgentJournalItemBody")
members.remove("AgentJournalOrcaCardItem")
members += union_members(direct, "AgentJournalOrcaCardItem")
journal_kinds = kinds(members, supporting, "kind")
native_kinds = kinds(union_members(native, "NativeChatBlock"), [native], "type")
bot_kinds = set(re.findall(r"\{\s*kind: '([\w-]+)', value\b", bots))
# Orca 1.4.315 publishes this carrier. Keep requiring it when auditing an older checkout.
if bot_kinds and "sentSessionRequest" not in bot_kinds:
    print("NativeChatBotCardKind: checkout predates sentSessionRequest, checking it locally")
    bot_kinds.add("sentSessionRequest")
swift_bots = set(re.findall(r':\s*"([\w-]+)"', field("statusFields")))
extra = re.search(r"Set\(statusFields\.values\)\.union\(\[(.*?)\]\)", registry, re.S)
swift_bots.update(re.findall(r'"([\w-]+)"', extra.group(1)))
success = [
    check("AgentJournalItemBody", journal_kinds, swift_set("journalKinds")),
    check("NativeChatBlock", native_kinds, swift_set("nativeBlocks")),
    check("NativeChatBotCardKind", bot_kinds, swift_bots),
]
if all(success):
    print(f"Chat audit [VERIFIED]: local and upstream Orca declarations match ({checkout}).")
    sys.exit(0)
sys.exit(1)
