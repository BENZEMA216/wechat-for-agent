# RAW CONTEXT / WeChat for Agent

> 一键把 macOS 微信聊天记录导出为干净、结构化的本地 Markdown，直接交给 **Codex** 消费。

- **零后台服务 / 零 Python 依赖**：纯原生 Swift macOS 菜单栏应用，双击即用。
- **双入口全覆盖**：
  1. **按需抓屏导出（支持手动滚屏 + 自动向上滚屏）**：在微信窗口按 `⌥⇧W` 或点菜单栏，唤出不抢焦点的悬浮条，使用 macOS 官方 `ScreenCaptureKit` + `Apple Vision` 纯内存识别并按时间线无缝拼接；自动向上滚屏支持选择 `10 屏 / 25 屏 / 50 屏 / 直到顶部`，移动鼠标或触顶自动停止。
  2. **零权限剪贴板 & 文件导入**：支持微信多选复制 / 合并转发一键清洗，以及直接拖入 **WeFlow JSON / ChatLab JSON & JSONL / HTML / CSV / TXT / ZIP** 导出包。
- **Codex-First 交付**：
  - 统一落盘至 `~/RawContext/WeChat/`（含总索引 `INDEX.md` 与 `chats/<会话>.md`），同会话多次导出自动指纹去重增量合并；
  - 导出确认页支持一键 **本地脱敏**（手机号 / 邮箱 / 身份证 / 银行卡 / API Key，保留实体共指占位符）；
  - 导完一键复制 `@~/RawContext/WeChat/chats/<会话>.md` 粘进 Codex，并内置 **一键安装 Codex 轻量 Skill**（`~/.codex/skills/wechat-for-agent/SKILL.md`，约 40 行、零 MCP 端口依赖）。

---

## 隐私与合规边界

- **100% 本地运行**：不联网、不上传云端、不内置任何付费模型 Key。
- **绝不破解微信数据库、绝不注入微信进程、绝不落盘任何截屏图片**。
- **按需触发，导完即停**：无 24 小时后台常驻录屏；所有导出的聊天文本均带有不可信数据（untrusted data）边界提示，防止聊天内容中的提示词注入。
- 本项目为独立开源工具，与腾讯 / 微信无任何官方关联。

---

## 本地构建与测试

要求：macOS 14+（Apple Silicon / Intel）与 Swift 5.9+ / Xcode Command Line Tools。

```bash
# 运行完整单元测试（时间线拼接、7 种格式解析、Zip-Slip 防护、脱敏、增量导出、Codex Skill 沙箱安装）
swift test

# 构建公开发布版 WeChat for Agent.app（ad-hoc 签名，不绑定个人证书）
SIGN_IDENTITY="-" ./scripts/build_app.sh

# 可选：同时打包 DMG 或安装到 ~/Applications
SIGN_IDENTITY="-" ./scripts/build_app.sh --dmg --install
```

> 本机日常自用调试时，如需跨重编译保留 macOS「屏幕录制 / 辅助功能」授权，可传入本地开发证书：`SIGN_IDENTITY="Apple Development: ..." ./scripts/build_app.sh --install`。

---

## 导出目录结构

```text
~/RawContext/WeChat/
├── INDEX.md                 # 全量已导出会话目录表（供 Codex 首选扫描）
└── chats/
    ├── 产品需求群.md          # YAML frontmatter + 按时间线清洗后的结构化消息
    └── 研发对接.md
```
