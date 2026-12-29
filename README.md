# RAW CONTEXT / WeChat for Agent

> **用微信原生转发或贴窗胶囊，把微信聊天记录一键交给 Codex / Claude Code，之后在 Agent 里毫秒级查询这些记录。** 100% 本地原生 macOS 应用，只读，不破解微信，不联网，**无需依赖 Raw Memory 即可独立使用**。

v0.6.3：修复屏幕录制权限实测与诊断、同分钟改价误合并、有界范围直链全历史与 `⌥⇧C` 暂存抢占，并同步对齐 Raw Memory Hub 桥接 Schema：
- **屏幕录制权限实时探测 + 一键清理旧授权诊断**：显式触发复制当前会话时绕过进程内过期的 `CGPreflightScreenCaptureAccess()` 缓存做 live `SCShareableContent` 探测，真实抓帧成功后立即清除橙色告警三角；区分 DMG/AppTranslocation 运行、多副本 `.app` 与覆盖升级旧签名失效，并在权限引导主面板直接提供「一键清理旧授权（`tccutil reset`）」。
- **同分钟数字/金额语义防误合并**：去重归一化与模糊匹配保留小数点、分数、比值、百分号、负号与币种（如 `1.5万` vs `15万`、`12000元` vs `15000元`、`$1500` vs `¥1500`、`两万` vs `三万`），避免同分钟改价被折叠吞并。
- **有界范围严格落盘快照 + `⌥⇧C` 不再被暂存篮抢占**：`最近 30/50/100 条`、`今日`、`近 7 天` 的 `@文件地址` 一律指向对应范围的裁剪快照 `exports/*.md`（仅「全部」直链全历史 `chats/*.md`）；全局快捷键与主面板 `⌥⇧C` 始终抓取当前微信会话，不被历史 `⌘C` 发送篮劫持。
- **Raw Memory Bridge Schema 对齐 + 正式 Developer ID 签名发布包**：对齐 Hub `origin/main` 与微信连接器表结构；官方 Release DMG 采用固定 Team ID 的 Developer ID 证书签发（后续版本升级不再因签名变化重置 TCC 权限）。

---

## 快速安装（30 秒上手 · macOS 14+ Apple Silicon）

1. **下载安装包**：打开 [**Latest Release (v0.6.3)**](https://github.com/BENZEMA216/wechat-for-agent/releases/latest)，下载 `WeChat-for-Agent-v0.6.3.dmg`。
2. **拖入应用程序**：双击 DMG，把 `WeChat for Agent.app` 拖进 `/Applications`（建议只保留这一份，避免系统共享菜单与权限记录出现重复项）。
3. **首次打开（若系统提示无法验证开发者 / 未附加 Apple 公证票据）**：在终端执行一行解除下载隔离标记，然后双击打开即可（之后版本覆盖升级将保留已授权限）：
   ```bash
   xattr -cr "/Applications/WeChat for Agent.app" && open "/Applications/WeChat for Agent.app"
   ```
4. **启用两项可选体验**（打开菜单栏图标 → **设置**）：
   - **微信原生转发入口**：点一下 **「重新注册入口」**，即可在微信 `多选 → 合并转发 → 转发到其他应用` 里看到唯一的 **`复制给 Agent`**（如旧微信进程未刷新菜单，重启一次微信即可）。
   - **Codex / Claude Code 自动查询**：点一下 **「一键安装 / 更新全部」**，自动安装 `wechat-ctx` CLI 和 Codex / Claude Code `SKILL.md`。
   - **贴窗胶囊自动上滚抓齐**：如想用贴窗按钮自动抓最近 50 条 / 今日 / 7 天记录，点击微信右上角胶囊左侧的橙色告警三角，按提示授予「屏幕录制」与「辅助功能」权限即可（若只用微信原生转发或 `⌘C` 捕获篮，**零系统权限**也能用）。

---

## 体验 1：3 步原生转发（微信 4.1.13+，零破解拿完整原文与原图）

1. 在微信里**多选**消息，点**合并转发**。
2. 选**转发到其他应用**。
3. 点唯一清爽入口 **`复制给 Agent`**：
   - 自动安全解包微信官方 ZIP（`聊天记录.txt` 原文 + 原图 / 视频 / 文件提取到 `~/RawContext/WeChat/attachments/`，目录 `0700`、文件 `0600`）；
   - 自动增量合并存档至 `~/RawContext/WeChat/chats/<会话>.md`；
   - 自动将 **`[微信聊天 · 会话名 · N 条]` + `文件地址: @~/RawContext/WeChat/chats/<会话>.md` + 干净正文 + `[附件] @路径`** 写入剪贴板并弹顶部轻提示，**绝不切走微信窗口**，切去 Codex / Claude Code 直接 `⌘V`。

## 体验 2：微信贴窗胶囊一键复制当前会话 & 零权限 `⌘C` 快发

默认动作只写剪贴板并弹一条顶部轻提示，**不切走微信窗口，不抢焦点**。

- **一键复制当前会话（`⌥⇧C` 或点胶囊「复制当前会话 | 30 条 ▾」）**
  - 右侧下拉可直接切换 **`最近 30 条 / 最近 50 条 / 最近 100 条 / 今日 / 近 7 天 / 全部`**；
  - 若当前屏 + 本地归档已经满足目标条数/时间，**0 滚屏 0.1 秒直出**；
  - 若**不够目标条数/时间**且已授权「辅助功能」，胶囊原地显示进度并**自动向上滚屏补抓**，凑齐条数 / 跨过今日或 7 天前日期线 / 到达顶部自动停（动鼠标、按键或点胶囊「停」随时中断并保留已抓内容），随后自动落盘归档并复制正文 + `@文件地址`；
  - 权限缺失时，点击胶囊左侧橙色告警三角即可直达系统设置授权。
- **零权限 `⌘C` 捕获篮**
  - 微信前台单选或多选按 `⌘C`（可连续多段复制文本与图片），胶囊立即显示「已捕 N 条」，一键复制给 Codex。
- **全局多源速选浮窗（`⌥⇧W`）**
  - 在任何地方按 `⌥⇧W`，都能跨全部数据源搜索会话，`↵` 复制正文，`⌘↵` 复制 `@路径`。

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

# 构建 WeChat for Agent.app（内含 WeChatForAgent、wechat-ctx 和原生 Share Extension；公开发布默认 ad-hoc 签名）
SIGN_IDENTITY="-" ./scripts/build_app.sh

# 安装到 ~/Applications，注册并启用微信转发入口（pluginkit），并把 ~/.local/bin/wechat-ctx 链接到 app 内的 CLI
SIGN_IDENTITY="-" ./scripts/build_app.sh --install

# 验证 CLI
wechat-ctx status

# 可选：打包 DMG
SIGN_IDENTITY="-" ./scripts/build_app.sh --dmg
```

> 如果 `~/.local/bin` 不在 `PATH` 中，安装脚本会给出提示。如果微信的「转发到其他应用」里看不到入口，先启动一次 app，再到 设置 → 微信转发菜单入口 点「重新注册入口」，或者在 系统设置 → 通用 → 登录项与扩展 → 共享 中勾选。
