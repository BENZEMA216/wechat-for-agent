# RAW CONTEXT / WeChat for Agent

> **按一下快捷键，把一长段微信聊天直接存进剪贴板，切回 Codex / Agent 直接 `⌘V`。**

- **极致无打扰（零弹窗、不点来点去）**：
  1. 在微信里打开目标聊天 → 按一下 **`⌥⇧W`**。
  2. 它立刻自动向上滚屏并纯内存 OCR 按时间线无缝拼接（未开辅助功能时，手动向上划几下即可）。
  3. 滚到想要的位置时，**动一下鼠标 / 再按 `⌥⇧W` / 触顶自动停** → 顶部闪过 2 秒「已复制 XX 条」，**干净紧凑的聊天正文已经直接躺在剪贴板里**，切回 Codex 或任何 Agent 按 `⌘V` 即可（按 `Esc` 取消不覆盖剪贴板）。
- **零权限剪贴板洗净 & 文件拖入**：微信多选复制或拖入 WeFlow / ChatLab / HTML / CSV / TXT / ZIP，同样不弹窗直接洗净写入剪贴板。
- **后台静默归档 & Codex Skill**：每次复制都会顺手归档一份到 `~/RawContext/WeChat/`（维护 `INDEX.md` + `chats/<会话>.md`），菜单栏可一键切换「直接复制正文 / 复制 `@路径`」，并支持一键安装 40 行轻量 Codex Skill（`~/.codex/skills/wechat-for-agent/SKILL.md`，零 MCP 端口依赖）。

---

## 隐私与合规边界

- **100% 本地原生 Swift 应用**：零 Python 依赖、不联网、不上传云端。
- **绝不破解微信数据库、绝不注入微信进程、绝不落盘任何截屏图片**。
- **按需触发，结束即停**：无 24 小时后台常驻录屏；可选勾选「自动脱敏」（本地替换手机号、邮箱、证件号、银行卡、API Key）。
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
