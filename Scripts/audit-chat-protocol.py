#!/usr/bin/env python3
"""Check Forcas chat contracts, using a read-only Orca checkout when available."""
import os
import re
import sys
from pathlib import Path

sources = Path(__file__).resolve().parent.parent / "Sources"
root = sources / "ForcasChatUI"
checkout = Path(sys.argv[1] if len(sys.argv) > 1 else os.getenv("ORCA_REPO", Path.home() / "code/opensources/orca-repo"))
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


if not checkout.exists():
    print("Chat audit: no Orca checkout. Set ORCA_REPO to compare upstream declarations.")
    sys.exit(0)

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
sys.exit(0 if all(success) else 1)
