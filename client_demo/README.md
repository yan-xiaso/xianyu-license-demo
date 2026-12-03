# License Demo（最小 iOS 测试客户端）

只验证授权链路：**输入卡密 → `POST /api/redeem` → 本地验签 → Keychain 保存 → 重启离线可用**。
不包含 MOD 面板、IL2CPP 桥或刷物品功能。

## 环境

- macOS 13+ / Xcode 15+
- iOS 16+ 真机或模拟器
- 服务端已启动（`../xianyu_b`）

## 生成工程

### 方式 A：XcodeGen（推荐）

```bash
brew install xcodegen
cd client_demo
xcodegen generate
open LicenseDemo.xcodeproj
```

在 Xcode 的 Signing & Capabilities 里选你的 Team，然后 Run。

### 方式 B：手动

1. Xcode → New Project → iOS App → Interface: SwiftUI，名字随意。
2. 删除模板自带的 `ContentView.swift` / `*App.swift`。
3. 把 `Sources/` 下 4 个文件拖进工程（勾选 Copy items if needed）。
4. 在 Target → Info 里加：
   - `NSAppTransportSecurity` → `NSAllowsArbitraryLoads` = `YES`（仅测试；生产必须 HTTPS）
5. 选 Team 后 Run。

## 出 IPA

### macOS 本机

```bash
chmod +x build_ipa.sh
./build_ipa.sh
# 产物：client_demo/LicenseDemo-unsigned.ipa
```

未签名 IPA 适用于 TrollStore 或自行用 AltStore/Sideloadly/eSign 重签；要正常分发，用 Xcode 的 Product → Archive → Distribute App。

### GitHub Actions（没有 Mac 时）

新建一个仓库，**只上传 `client_demo` 目录里的内容**（不要把两个 GB 级 IPA 推上去）；仓库根目录应能看到 `project.yml` 和 `.github/`。然后在 Actions 里手动运行 `Build LicenseDemo unsigned IPA`，下载 artifact `LicenseDemo-unsigned-ipa`。

> Windows 上无法编译 iOS App，也无法签名 IPA。这是环境限制，不是脚本问题。

## 服务端地址

- **模拟器 + 本机服务端**：`http://127.0.0.1:8787`
- **真机 + 局域网**：`http://<Mac 的局域网 IP>:8787`（如 `http://192.168.1.20:8787`），并确认 Mac 防火墙放行 8787。
- **已部署服务器**：`https://license.example.com`

App 里的服务器地址可编辑，保存在 UserDefaults。

## 生成一张测试卡

在服务端机器上：

```bash
curl -s http://127.0.0.1:8787/admin/cards \
  -H "Authorization: Bearer $ADMIN_TOKEN" \
  -H 'Content-Type: application/json' \
  -d '{"count":1,"sku":"test","features":["itemgrant"],"duration_days":0}'
```

把返回的 `codes[0]` 填进 App。

## 测试清单

1. 输卡密 → 显示“已激活”，能看模式/功能/到期/lic_id。
2. 杀掉服务端进程（或开飞行模式）→ 冷启动 App → 仍显示“本地离线校验通过”。
3. 同一台设备再兑一次 → 返回原 license（`reused`）。
4. 换一台设备/模拟器兑同一张卡 → 服务端返回 `CARD_ALREADY_USED`。
5. 30 天卡 → 到期时间约 30 天后；永久卡显示“永久”。
6. 点“清除本地 license” → 再兑同卡同设备 → 仍返回原 license（幂等）。
7. 把卡密改错一位 → `CARD_NOT_FOUND`。

## 换密钥

服务端重新 `keygen` 后，客户端公钥也要更新：

```bash
node tools/make_swift_key.js ../xianyu_b/keys/license_pub.der Sources/LicensePublicKey.swift
```

然后重新编译。私钥变了但客户端公钥没换，会出现“许可证签名无效”。

## 文件

```
project.yml                 XcodeGen 配置
Sources/LicenseDemoApp.swift
Sources/ContentView.swift
Sources/LicenseService.swift  网络 / 验签 / Keychain
Sources/LicensePublicKey.swift  生成文件（公钥）
tools/make_swift_key.js     从 license_pub.der 生成 Swift 公钥
```

## 说明

- 这是**测试用**客户端：`NSAllowsArbitraryLoads` 只用于本地 HTTP 调试，正式包必须走 HTTPS。
- 真机验证时，`device_id` 来自 Keychain；卸载重装通常保留，正好验证“同一设备重新兑换幂等”。
- 正式 XianYu 客户端接入时，用 `mod_license_kit/XYZLicenseManager`，逻辑与本 demo 一致（P-256 验签 + Keychain + `hasFeature:`）。
