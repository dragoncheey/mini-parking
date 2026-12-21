# 省心停车 iOS App

微信小程序停用后的原生 iOS 版本。SwiftUI + MapKit，iOS 17 起，复用同一个后端（`https://parking.kuaidianfanfan.com`）和同一份 Supabase 数据。

## 目录

```
ios/
├── ShengXinParking.xcodeproj    Xcode 工程（文件夹同步：往 ShengXinParking/ 里加文件不用改工程）
├── ShengXinParking/             App
│   ├── App/                     入口、全局状态（登录、车辆、目的地、跳转）、配置
│   ├── Services/                API、Keychain、定位（WGS-84 → GCJ-02）、地点搜索、Apple 登录、地图 App 跳转、图片压缩
│   ├── UI/                      配色、提示条、头像/标签/相机/看图、地图气泡
│   └── Features/                首页、选地点、详情（含导航选择）、分享/编辑停车场、圈范围标出入口、车辆、我的
├── ParkingCore/                 纯逻辑 Swift Package（只依赖 Foundation）
│   ├── Sources/ParkingCore/     计费、推荐排序、路线距离、出入口、范围、录入表单、车牌键盘——逐个对应小程序 utils/*.js
│   └── Tests/ParkingCoreTests/  与 JS 逐项比对的测试 + Fixtures/golden.json
└── scripts/generate-core-fixtures.js   用小程序原 JS 代码生成 golden.json
```

## 首次打开

1. **接受 Xcode 许可**（本机还没接受，`xcodebuild`、模拟器都会报错）：

   ```bash
   sudo xcodebuild -license accept
   sudo xcode-select -s /Applications/Xcode.app/Contents/Developer   # 可选：命令行也用 Xcode 的工具链
   ```

2. 打开 `ios/ShengXinParking.xcodeproj`，在 *Signing & Capabilities* 里选你的开发者 Team。
   - Bundle ID 是 `com.kuaidianfanfan.parking`，要和服务端 `APPLE_BUNDLE_ID` 一致；改了两边一起改。
   - 「通过 Apple 登录」能力已写在 `ShengXinParking.entitlements`，需要在 Apple Developer 后台给这个 App ID 打开 *Sign in with Apple*（自动签名一般会帮你开）。
3. 选模拟器或真机运行。

命令行构建（接受许可后）：

```bash
xcodebuild -project ios/ShengXinParking.xcodeproj -scheme ShengXinParking \
  -destination 'generic/platform=iOS Simulator' build
```

## 连本地后端

Debug 包可以用环境变量 `API_BASE_URL` 改接口地址。Scheme 里已预置 `API_BASE_URL=http://localhost:8787`（默认未勾选），在 *Edit Scheme → Run → Arguments* 勾上即可。Release 包固定用生产地址。

本地后端没配微信密钥、`NODE_ENV` 不是 `production` 时，Debug 包「我的」页有一个「开发登录」按钮，用任意 ID 走 `/api/login` 的 mock 登录，不用 Apple 账号就能测上报、投票、车辆。

## 测试

纯逻辑层不需要模拟器：

```bash
cd ios/ParkingCore && swift test
```

测试读取 `Fixtures/golden.json`。它是用小程序原来的 `utils/*.js` 跑出来的：27 种收费规则 × 26 个时长 × 3 种车型的费用、推荐排序（含路线距离、直线兜底）、出入口/范围校验、录入表单校验和提交内容、识别回填、车牌键盘输入序列等。改了 JS 或 Swift 任一边的规则，重新生成再跑：

```bash
node ios/scripts/generate-core-fixtures.js
cd ios/ParkingCore && swift test
```

## 和小程序的差异

| 小程序 | iOS |
| --- | --- |
| `wx.login` 微信登录 | 「通过 Apple 登录」（`POST /api/auth/apple`），账号 openid 为 `apple:<sub>` |
| 无注销 | 「我的 → 注销账号」：先再确认一次 Apple 登录，服务端撤销 Apple 授权，删除车辆、评价、反馈、头像昵称；分享过的停车场保留但匿名（App Store 5.1.1(v) 要求） |
| `wx.chooseLocation` | 自带选点页：搜索（MKLocalSearch）或拖地图对准中心 |
| `wx.openLocation` 微信位置页 | 选入口后跳 Apple 地图 / 高德 / 百度 / 腾讯地图（装了哪个显示哪个），仍可复制坐标 |
| 小程序分享卡片 | 系统分享面板，分享名称、地址、坐标文本 |
| `wx.getLocation({type:"gcj02"})` | CoreLocation 拿到 WGS-84 后在本地转成 GCJ-02，与数据库、腾讯路线服务、国内 Apple 地图底图一致 |

距离规则不变：步行是目的地到停车场出入口的步行路线，驾车是当前位置到能进车的口的驾车路线；路线服务不可用时退回直线距离并标「直线」。

## 上架前还要做

- **App 图标**：`Assets.xcassets/AppIcon.appiconset/AppIcon-1024.png` 是占位图（绿底白牌 P），换成正式设计。
- **服务端环境变量**：生产 `.env` 里配 `APPLE_BUNDLE_ID`、`APPLE_TEAM_ID`、`APPLE_KEY_ID`、`APPLE_PRIVATE_KEY`（见 `docs/self-hosted-deployment.md`）。不配 Team/Key 时登录可用，但注销时撤销不了 Apple 授权。
- **隐私政策网址**：App Store Connect 必填。App 内「隐私说明」页的内容可以作为底稿；`PrivacyInfo.xcprivacy` 已声明收集的数据类型。
- **中国大陆上架**：需要 App 备案（ICP），提交时填备案号。
- **用户生成内容（审核指南 1.2）**：已有「信息不对？反馈」和上报人/删除机制；审核可能还要求屏蔽用户、过滤不当内容和公开的联系方式，建议在隐私说明或 App 描述里留联系邮箱。
- **真机确认**：国内 iOS 26 上 `MKReverseGeocodingRequest`（选点页显示地址）收的坐标系，以及 Sign in with Apple 全流程。
