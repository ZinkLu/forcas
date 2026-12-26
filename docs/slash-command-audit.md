# Issue #7 命令来源和执行路径

对照 Orca `ba3f86f2147`。Forcas 的菜单和提交现在共用 [ChatCommandMenu](../Sources/ForcasCore/Chat/Composer/ChatCommandMenu.swift)。完整的交互规则见[中间栏规范 3.10](middle-pane-design-and-impl-spec.md#310-slash-command-与-skill)。

## 主机下发

| 来源 | Orca 提供的内容 | Forcas 的处理 |
| --- | --- | --- |
| `agentSession.commands` 和会话订阅 | Claude 的内置、项目和插件命令，Codex 的 `skills/list`，Pi 的 `get_commands`，ACP 的 `available_commands_update` 等。运行中的目录和静态扫描结果随工作区和版本变化 | 保留所有匹配的命令、参数提示和禁用原因。普通命令通过 `agentSession.send` 原样发送，选中且有路径的 Skill 附带 `body.skills` |
| `skills.discover` | 主机按 Agent 过滤的磁盘 Skill | 补充未报告的 Skill 或说明。Codex 使用 `$name`，Pi、Auggie、OMP 使用 `/skill:name`。兼容 OMP 把带前缀的 Skill 标为普通命令 |
| `agentSession.options` | `conversationCommands` 当前有 `clear`、`compact`，另有 `compactInstructions` | 即使模型列表加载失败也能使用。通过 `agentSession.conversationCommand` 执行并校验回执。可接收将来遵循相同契约的无参数操作。仅在支持时传压缩说明或排队 |
| `agentSession.agents` | 单个 Agent 的 `capabilities.compact` | 仅在没有会话级命令列表时补足压缩能力。Hermes 和 Qwen 的 `/compress` 转换由 Orca 主机负责 |

移除了 50 条命令上限。Skill 在搜索后最多显示 500 条。订阅中的 `commands` 替换列表，`null` 清空，`commandsChanged` 触发重读。等待发现时每 10 秒刷新，短暂错误最多重试两次。新推送优先于较早发出的读取请求。切换 Agent 或重连会清除旧目录。

## 客户端和各 Agent

| Orca 客户端场景 | 本地命令或补充建议 | Forcas 取舍 |
| --- | --- | --- |
| 结构化会话 | `/model`、`/effort`、`/plan`、`/resume`（搜索别名 `sessions`）、`/fork`，另有 `/mcp`、`/usage`、`/side`、`/btw` 等专用入口 | 按能力接通模型、推理强度、模式和分支，保留历史面板。无历史面板时可执行 Agent 报告的 `/resume` 和 `/sessions`。专用入口按主机目录显示 |
| Codex 结构化会话 | `/default` 返回 Build，`/new` 是清空别名，`/goal` 按支持情况使用目标操作或文本 | 添加 `/default`。保留明确的 `/clear` 和已有目标操作，不新增清空别名 |
| Claude、OpenClaude 终端 | `/clear`、`/compact`、`/init`、`/review`、`/help`，OpenClaude 另有 `/context` | 复用主机的清空和压缩。其他命令由 Agent 报告 |
| Codex、OMP 终端 | 共有 `/model`、`/plan`、`/compact`、`/clear`、`/new`、`/resume`、`/fork`、`/usage` 等，各有权限、工具、任务等终端操作 | 复用已有聊天控件，避免为终端操作生成无效的聊天入口 |
| OpenCode 1/2 和其他终端 | OpenCode 有 `/models`、`/agents`、`/sessions`、`/skills`、`/mcps` 等。Grok 没有验证过的终端列表，其他默认 `/clear` 和 `/help` | 保留 `/sessions` 历史别名。未由本地控件接管的主机命令完整透传 |

**Gemini。** Orca 在 `7f2a281c736` 移除独立 Gemini CLI，Bot 的后继 Agent 是 Antigravity，其启动配置支持压缩，不支持附加说明。旧 Gemini CLI 的[终端命令](https://geminicli.com/docs/reference/commands/#compress)不保证能通过 [ACP 命令处理器](https://github.com/google-gemini/gemini-cli/blob/v0.68.0/packages/cli/src/acp/acpCommandHandler.ts)执行。Forcas 优先走压缩 RPC，其次保留明确报告的 `/compact`。仅报告 `/compress` 时提供无参数 `/compact` 别名。能力未知且未报告命令时只尝试 RPC，主机明确不支持时禁用并说明原因。拒绝请求后保留草稿。

Orca 依据包括 `structured-agent-session-command-reads.ts`、`agent-session-subscriber-frame-fields.ts`、`structured-agent-session-slash-menu.ts`、`structured-agent-session-composer.ts`、`use-native-chat-composer-catalog.ts`、`native-chat-agent-profiles.ts` 和 `native-chat-slash-commands.ts`。

## 验证

```sh
source Scripts/resolve-developer-dir.sh && swift build -Xswiftc -warnings-as-errors
source Scripts/resolve-developer-dir.sh && swift test -Xswiftc -warnings-as-errors --filter 'SlashCommandTests|ComposerCatalogTests|ComposerFeedTests/test(AFailedRead|AnOpenMenu|APush|SkillsCome|StreamFrames|TheAgentNever|AnOlderHost)|AgentSwitchTests/testTheSlashMenu|ForcasStoreTests/testAuditClearAndFork|MarkdownComposerTests/testASlashLists|ChatWireAuditTests/testReorderFields'
```

增量构建通过。定向测试共 44 个，协议 22 个、核心 21 个、界面 1 个，均通过。会话测试使用模拟 RPC，未连接真实 Gemini 服务或启动桌面应用。未修改 Web 资源。
