# RAW CONTEXT / WeChat for Agent

> **用微信原生转发把聊天记录交给 Codex / Claude Code，之后在 Codex / Claude Code 里毫秒级查询这些记录。** 全部在本地处理，只读，不联网。

v0.4 新增：微信原生「转发到其他应用」入口，每次转发的内容会自动解包（原文、原图、文件），超过 100 条可以分批转发后合并去重，转发过的记录都会存进本地 Context。

---

## 体验 1：3 步原生转发（微信 4.1.13+，推荐）

1. 在微信里**多选**消息，点**合并转发**。
2. 选**转发到其他应用**。
3. 从下面 4 个入口里选一个：

| 入口 | 行为 |
| --- | --- |
| **复制到 Codex** | 洗成干净文本写入剪贴板，弹出顶部轻提示，同时存进 `~/RawContext/WeChat/`。**不切窗口，不抢微信焦点**，切到 Codex 后直接 `⌘V`。 |
| **分批收集超100条** | 微信一次合并转发最多 100 条。每转一批，屏幕底部的非激活浮条会累加一批，并显示每批的**首条 / 尾条锚点**，方便接着从上一批末尾多选下一批。点「合并并复制给 Codex」后自动按时间合并，**相邻批次重叠的消息会自动去重**，轻提示里会写明去掉了几条。浮条上可以改会话标题、选场景，也可以复制 `@路径` 或在 Codex 中打开。 |
| **带场景发给 Codex** | 先存档，再把正文写进剪贴板兜底，然后弹出键盘场景面板：`1`–`9` 选场景，`↑↓` 移动，`↵` 带场景和 `@路径` 用 `codex://` 在 Codex 中打开，`⌘↵` 只带场景复制到剪贴板（不切窗口），`Esc` 收起（内容已存档、已在剪贴板）。 |
| **仅存进 Context** | 静默存进 `~/RawContext/WeChat/`，**不改剪贴板**。之后在 Codex 里用 Skill 查询。 |

- **自动解包**：读取微信合并转发里的聊天原文，并把原图和文件提取到 `~/RawContext/WeChat/attachments/`（目录 0700，文件 0600），文本里以 `@路径` 引用。
- **场景 Prompt 模板**：内置「纯聊天记录 / 总结与待办 / 拆解产品需求 / 排查 Bug / 生成会议纪要」，可以在 设置 → 场景 Prompt 模板 里新增、编辑或恢复默认。
- **入口开关**：设置 → 微信转发菜单入口（Share Extension）列出 4 个入口的实时状态（已启用 / 未启用 / 未注册），可以逐个开关，也可以一键「重新注册入口」。底层调用 `pluginkit`，在后台线程运行。

## 体验 2：轻场景 2 步快发

默认动作只写剪贴板并弹一条顶部轻提示，**不切走微信窗口，不抢焦点**。

- **零权限 `⌘C` 捕获篮 + 贴窗悬浮胶囊**
  - 微信在前台时，窗口右上角会出现一个非激活悬浮胶囊。
  - 单选或多选后按 `⌘C`（可以连续复制多次，支持图片和文件），胶囊立即显示「已捕 N 条」。
  - 点「复制给 Codex」，内容被洗成干净 Markdown 写入剪贴板。
  - 可选菜单：`复制 @路径`（复制归档文件的 `@~/RawContext/WeChat/...` 引用）、用 `codex://` 新建对话。
- **不多选，直接抓当前群（`⌥⇧C` 或点胶囊上的「复制当前群」）**
  - 把屏幕上即时抓到的内容（需要录屏权限，可选）和本地统一归档合并。
  - 一键打包最近 30 条、最近 100 条或今天的对话。
- **全局多源速选浮窗（`⌥⇧W`）**
  - 在任何地方按 `⌥⇧W`，都能跨全部数据源搜索会话。
  - `↵` 只复制正文，`⌘↵` 复制 `@路径`。

## 体验 3：在 Codex / Claude Code 里毫秒级查询微信记录

在菜单栏里一键安装：

- Skill v2：`~/.codex/skills/wechat-for-agent/SKILL.md` 和 `~/.claude/skills/wechat-for-agent/SKILL.md`
- 原生 Swift CLI：`~/.local/bin/wechat-ctx`（不依赖 Python，不开 MCP 端口）

装好后直接在 Codex / Claude Code 里提问，Agent 会调用：

```bash
wechat-ctx status
wechat-ctx chats [--query <关键词>]
wechat-ctx search "<关键词>" [--chat "<群名>"] [--since 30d] [--context 3]
wechat-ctx read "<群名>" [--last 50 | --today]
```

所有子命令都支持 `--json`，`search` / `read` 还支持 `--redact` 本地脱敏输出。

---

## 统一多源与隐私边界

以只读方式统一挂载三类本机数据源：

1. **本机捕获归档**：`~/RawContext/WeChat/`（原生转发、`⌘C` 捕获篮和导入的内容都存在这里）
2. **本机已有的 Raw Memory 数据库**：`~/.local/share/context-hub-v2/hub.sqlite3`
   - 严格以只读方式打开（`?mode=ro`）。
   - **默认 fail-closed，只读取 `shareable` / `redacted` 记录**。要包含 `local_only`，需要在设置里显式开启（或给 CLI 传 `--include-local-only`）。
3. **外部导出目录**：WeFlow / ChatLab / `chatlog` / Markdown 导出。

合规承诺：

- 100% 本地原生 Swift 应用，开源。
- **不破解微信数据库，不重签或注入微信，不把截图落盘，不联网。**
- Share Extension 运行在 App Sandbox 里，没有网络权限，只能写 `~/Library/Application Support/WeChatForAgent/ShareInbox/`。主程序把收件箱里的内容一律当作不可信输入：只接受 `items/<文件名>` 下的普通文件（拒绝路径穿越、软链接和硬链接）。ZIP 在写盘前会先校验（拒绝路径穿越、软链接和超大文件）。
- 转发原件处理完后会移到 `ShareInbox/Processed/`（目录 0700），**24 小时后自动删除**。聊天正文和附件只保留在 `~/RawContext/WeChat/` 归档里。
- 可选「自动脱敏」：在本地替换手机号、邮箱、证件号、银行卡号和 API Key。存档和复制都遵循这个设置。
- 本项目是独立的开源工具，与腾讯 / 微信没有任何官方关联。

---

## 构建与测试

```bash
# 运行单元测试
swift test

# 构建 WeChat for Agent.app（内含 WeChatForAgent、wechat-ctx 和 4 个 Share Extension；公开发布默认 ad-hoc 签名）
SIGN_IDENTITY="-" ./scripts/build_app.sh

# 安装到 ~/Applications，注册并启用微信转发入口（pluginkit），并把 ~/.local/bin/wechat-ctx 链接到 app 内的 CLI
SIGN_IDENTITY="-" ./scripts/build_app.sh --install

# 验证 CLI
wechat-ctx status

# 可选：打包 DMG
SIGN_IDENTITY="-" ./scripts/build_app.sh --dmg
```

> 如果 `~/.local/bin` 不在 `PATH` 中，安装脚本会给出提示。如果微信的「转发到其他应用」里看不到入口，先启动一次 app，再到 设置 → 微信转发菜单入口 点「重新注册入口」，或者在 系统设置 → 通用 → 登录项与扩展 → 共享 中勾选。
