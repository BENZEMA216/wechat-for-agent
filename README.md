# RAW CONTEXT / WeChat for Agent

> **平时无感攒微信记录，在 Codex 里用时 0 秒直取（不切微信、不等滚屏、不弹大窗）。**

- **平时静默无感收录（仅本机 `~/RawContext/WeChat/`）**：
  - **浏览微信自动攒**：仅在微信处于前台时每 2.5 秒对比像素哈希（静止画面不跑 OCR，离开微信立刻停，0 后台空转），使用 `ScreenCaptureKit` + `Apple Vision` 纯内存识别并按时间线去重归档；
  - **通知横幅自动攒**：通过 macOS 辅助功能 0% CPU 事件驱动监听微信系统通知，连微信窗口都不用点开，来信即入库；
  - 支持随时一键暂停、屏蔽私密会话或切为白名单模式。
- **用时 0.1 秒丝滑直出（在 Codex 里直接用）**：
  1. **Raycast 风格速选浮窗（`⌥⇧W`）**：在 Codex / 终端里直接按 `⌥⇧W` → 搜群名 / 选条数（`30 条` / `100 条` / `今天` / `全部`）→ 按 **`↵ Enter`** 瞬间把干净正文复制进剪贴板并**自动切回 Codex 焦点**，直接 `⌘V`！按 **`⌘↵`** 直接复制 `@~/RawContext/WeChat/chats/<会话>.md`。
  2. **Codex 轻量 Skill 直读**：菜单栏底部一键安装 40 行轻量 Skill（`~/.codex/skills/wechat-for-agent/SKILL.md`，零 MCP 端口依赖），之后在 Codex 里直接开口问就能按 `INDEX.md` 自动读你刚攒下的微信聊天记录。
  3. **零权限补导入历史**：支持拖入 WeFlow JSON / ChatLab / HTML / CSV / TXT / ZIP 或一键洗净剪贴板微信记录。

---

## 隐私与合规边界

- **100% 本地原生 Swift 应用**：零 Python 依赖、不联网、不上传云端。
- **绝不破解微信数据库、绝不注入微信进程、绝不落盘任何截屏图片**。
- 可选勾选「自动脱敏」（本地替换手机号、邮箱、证件号、银行卡、API Key，保留实体共指）。
- 本项目为独立开源工具，与腾讯 / 微信无任何官方关联。

---

## 本地构建与测试

```bash
# 运行完整单元测试
swift test

# 构建 WeChat for Agent.app（公开发布默认 ad-hoc 签名）
SIGN_IDENTITY="-" ./scripts/build_app.sh

# 可选：同时安装到 ~/Applications 或打包 DMG
SIGN_IDENTITY="-" ./scripts/build_app.sh --install --dmg
```
