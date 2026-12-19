# RAW CONTEXT / WeChat for Agent

> **在微信里秒拿聊天记录发给 Codex / Claude Code；在 Codex / Claude Code 里毫秒级问微信记录。** 100% 本地、只读、不联网。

---

## 体验 1：在微信里秒拿聊天记录发给 Codex / Claude Code

默认只复制到剪贴板并弹一条顶部轻提示，**不会切走微信窗口、不抢焦点**。

- **零权限 `⌘C` 捕获篮 + 贴窗悬浮胶囊**
  - 微信在前台时，窗口右上角出现一个非激活悬浮胶囊。
  - 单条或多选后按 `⌘C`（可连续多次复制，支持图片 / 文件），胶囊立即亮起「已捕 N 条」。
  - 点「复制给 Codex」：清洗为干净 Markdown 写入剪贴板，顶部轻提示，不抢焦点。
  - 可选菜单：`复制 @路径`（复制归档文件的 `@~/RawContext/WeChat/...` 引用）、`codex://` 新建对话。
- **免多选抓当前群（`⌥⇧C` 或点胶囊「复制当前群」）**
  - 合并当前屏幕即时抓取（需授权录屏，可选）与本地统一归档。
  - 一键打包最近 30 / 100 条或今天的对话。
- **全局多源速选浮窗（`⌥⇧W`）**
  - 任意位置按 `⌥⇧W`，跨全部数据源搜索会话。
  - `↵` 仅复制正文；`⌘↵` 复制 `@路径`。

## 体验 2：在 Codex / Claude Code 里毫秒级问微信记录

菜单栏一键安装：

- 升级版 Skill：`~/.codex/skills/wechat-for-agent/SKILL.md` 与 `~/.claude/skills/wechat-for-agent/SKILL.md`
- 原生 Swift CLI：`~/.local/bin/wechat-ctx`（零 Python、零 MCP 端口）

之后直接在 Codex / Claude Code 里开口问，Agent 会调用：

```bash
wechat-ctx status
wechat-ctx chats [--query <关键词>]
wechat-ctx search "<关键词>" [--chat "<群名>"] [--since 30d] [--context 3]
wechat-ctx read "<群名>" [--last 50 | --today]
```

所有子命令支持 `--json`；`search` / `read` 支持 `--redact` 本地脱敏输出。

---

## 统一多源 & 隐私边界

统一只读挂载三类本机数据源：

1. **本机捕获归档**：`~/RawContext/WeChat/`
2. **本机已有 Raw Memory 数据库**：`~/.local/share/context-hub-v2/hub.sqlite3`
   - 严格只读打开（`?mode=ro`）。
   - **默认 fail-closed，仅读 `shareable` / `redacted` 记录**；需在设置中显式开启（或 CLI 传 `--include-local-only`）才包含 `local_only`。
3. **外部导出目录**：WeFlow / ChatLab / `chatlog` / Markdown 导出。

合规承诺：

- 100% 本地原生 Swift 应用。
- **绝不破解微信数据库、绝不重签 / 注入微信、绝不落盘截图、绝不联网。**
- 可选「自动脱敏」：本地替换手机号、邮箱、证件号、银行卡、API Key。
- 本项目为独立开源工具，与腾讯 / 微信无任何官方关联。

---

## 构建与测试

```bash
# 运行单元测试
swift test

# 构建 WeChat for Agent.app（内含 WeChatForAgent + wechat-ctx，公开发布默认 ad-hoc 签名）
SIGN_IDENTITY="-" ./scripts/build_app.sh

# 安装到 ~/Applications，并将 ~/.local/bin/wechat-ctx 链接到 app 内的 CLI
SIGN_IDENTITY="-" ./scripts/build_app.sh --install

# 验证 CLI
wechat-ctx status

# 可选：打包 DMG
SIGN_IDENTITY="-" ./scripts/build_app.sh --dmg
```

> `~/.local/bin` 不在 `PATH` 中时，安装脚本会给出提示。
