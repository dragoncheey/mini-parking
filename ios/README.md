# 停哪里 iOS App

停哪里的原生 iOS App。SwiftUI + MapKit，iOS 17 起，后端是本仓库的 `server/`（`https://parking.kuaidianfanfan.com`），数据在 Supabase。

App 显示名是「停哪里」，Xcode 工程、target 和 scheme 叫 `ParkingWhere`，Bundle ID 是 `com.kuaidianfanfan.parking`（和 Apple 登录绑定，不要改）。

## 目录

```
ios/
├── ParkingWhere.xcodeproj       Xcode 工程（文件夹同步：往 ParkingWhere/ 里加文件不用改工程）
├── ParkingWhere/                App
│   ├── App/                     入口、全局状态（登录、车辆、目的地、跳转）、配置
│   ├── Services/                API、Keychain、定位（WGS-84 → GCJ-02）、地点搜索、Apple 登录、地图 App 跳转、图片压缩
│   ├── UI/                      配色、提示条、头像/标签/相机/看图、地图气泡
│   └── Features/                首页、选地点、详情（含导航选择）、分享/编辑停车场、圈范围标出入口、车辆、我的
├── ParkingCore/                 纯逻辑 Swift Package（只依赖 Foundation）
│   ├── Sources/ParkingCore/     计费、推荐排序、路线距离、出入口、范围、录入表单、车牌键盘——计费到范围对应仓库根目录的 utils/*.js
│   └── Tests/ParkingCoreTests/  与 JS 逐项比对的测试 + Fixtures/golden.json
└── scripts/generate-core-fixtures.js   用 utils/*.js 生成 golden.json
```

## 首次打开

1. **接受 Xcode 许可**（本机还没接受，`xcodebuild`、模拟器都会报错）：

   ```bash
   sudo xcodebuild -license accept
   sudo xcode-select -s /Applications/Xcode.app/Contents/Developer   # 可选：命令行也用 Xcode 的工具链
   ```

2. 打开 `ios/ParkingWhere.xcodeproj`，在 *Signing & Capabilities* 里选你的开发者 Team。
   - 正式包的 Bundle ID 是 `com.kuaidianfanfan.parking`，要和服务端 `APPLE_BUNDLE_ID` 一致；改了两边一起改。
   - 「通过 Apple 登录」能力已写在 `ParkingWhere.entitlements`（只用于正式包），需要在 Apple Developer 后台给这个 App ID 打开 *Sign in with Apple*（自动签名一般会帮你开）。
3. 选模拟器或真机运行。

命令行构建（接受许可后）：

```bash
xcodebuild -project ios/ParkingWhere.xcodeproj -scheme ParkingWhere \
  -destination 'generic/platform=iOS Simulator' build
```

## 真机测试

需要：iPhone（iOS 17 起）和数据线。只装到自己的 iPhone 上调试，用免费 Apple ID 就行：

| | 调试包（Debug，⌘R 默认） | 正式包（Release） |
| --- | --- | --- |
| 账号 | 免费 Apple ID 即可 | 付费 Apple Developer Program |
| Bundle ID | `com.kuaidianfanfan.parking.dev` | `com.kuaidianfanfan.parking` |
| 登录 | 连线上后端用「口令登录」，连本地后端用「开发登录」 | 「通过 Apple 登录」 |

「口令登录」要先在服务器的 `.env.server` 里设置 `PERSONAL_LOGIN_PASSPHRASE`，见 `docs/self-hosted-deployment.md`。

免费账号签的包 7 天后过期，用 Xcode 重新运行一次即可续上。有付费账号后要测 Apple 登录：*Edit Scheme → Run → Build Configuration* 改成 Release。

1. iPhone 连上 Mac，点「信任」。在 iPhone 的「设置 → 隐私与安全性 → 开发者模式」里打开开发者模式并重启（没有这一项时，先用 Xcode 连接一次就会出现）。
2. Xcode → *Settings → Accounts* 登录 Apple ID，再到 *Signing & Capabilities* 选 Team（免费账号显示为 *Personal Team*），确认 Debug 下没有红色报错。
3. 顶部设备选你的 iPhone，按 ⌘R。默认连的是生产后端，不用勾选 `API_BASE_URL`。首次打开提示「不受信任的开发者」时，到「设置 → 通用 → VPN 与设备管理」里信任自己的账号。
4. 逐项确认：
   - 允许定位后，蓝点和地图上的道路对得上（坐标转换正确）。
   - 选地点：搜索，以及拖动地图后显示的地址和位置一致。
   - 首页面板：点「收起列表 / 展开列表」、上下拖动把手或排序栏、在列表顶部继续下拉，都能收起或展开；收起后地图变大。
   - 停车场卡片显示「步行 X」而不是「直线 X」（说明腾讯路线服务正常）。
   - （正式包）「我的」页能用 Apple 登录；提示「登录服务暂时不可用」说明服务端没配 `APPLE_BUNDLE_ID`。
   - （需登录）拍收费牌 → 识别 → 回填 → 保存。
   - 详情页「导航」能打开已安装的地图 App，并定位到正确的入口。
   - （需登录）注销账号（用测试数据），之后能重新登录。

## 连本地后端

Debug 包可以用环境变量 `API_BASE_URL` 改接口地址。Scheme 里已预置 `API_BASE_URL=http://localhost:8787`（默认未勾选），在 *Edit Scheme → Run → Arguments* 勾上即可。真机要把 `localhost` 换成 Mac 的 `<本地主机名>.local`（*系统设置 → 通用 → 共享* 里能看到），后端用 `HOST=0.0.0.0 npm run dev:api` 启动，手机和 Mac 连同一个 Wi-Fi。Release 包固定用生产地址。

本地后端的 `NODE_ENV` 不是 `production` 时，Debug 包「我的」页有一个「开发登录」按钮，用任意 ID 走 `/api/login` 的 mock 登录，不用 Apple 账号就能测上报、投票、车辆。

## 测试

纯逻辑层不需要模拟器：

```bash
cd ios/ParkingCore && swift test
```

测试读取 `Fixtures/golden.json`，内容分两部分：

- 由 `utils/*.js` 生成：27 种收费规则 × 26 个时长 × 3 种车型的费用、推荐排序（含路线距离、直线兜底）、出入口/范围校验等。
- 冻结不再生成：录入表单校验和提交内容、识别回填、车牌键盘。原来的 JS 实现在小程序页面里，已删除；以后以 Swift 为准，改规则时手工更新用例。

改了 JS 或 Swift 任一边的规则，重新生成再跑：

```bash
node ios/scripts/generate-core-fixtures.js
cd ios/ParkingCore && swift test
```

## 坐标和距离

App 内统一用 GCJ-02：CoreLocation 给的是 WGS-84，在本地转成 GCJ-02，与数据库、腾讯路线服务、国内 Apple 地图底图一致。

步行是目的地到停车场出入口的步行路线，驾车是当前位置到能进车的口的驾车路线；路线服务不可用时退回直线距离并标「直线」。

## 上架前还要做

- **App 图标**：`Assets.xcassets/AppIcon.appiconset/AppIcon-1024.png` 是占位图（绿底白牌 P），换成正式设计。
- **服务端环境变量**：生产 `.env` 里配 `APPLE_BUNDLE_ID`、`APPLE_TEAM_ID`、`APPLE_KEY_ID`、`APPLE_PRIVATE_KEY`（见 `docs/self-hosted-deployment.md`）。不配 Team/Key 时登录可用，但注销时撤销不了 Apple 授权。
- **隐私政策网址**：App Store Connect 必填。App 内「隐私说明」页的内容可以作为底稿；`PrivacyInfo.xcprivacy` 已声明收集的数据类型。
- **中国大陆上架**：需要 App 备案（ICP），提交时填备案号。
- **用户生成内容（审核指南 1.2）**：已有「信息不对？反馈」和上报人/删除机制；审核可能还要求屏蔽用户、过滤不当内容和公开的联系方式，建议在隐私说明或 App 描述里留联系邮箱。
- **真机确认**：国内 iOS 26 上 `MKReverseGeocodingRequest`（选点页显示地址）收的坐标系，以及 Sign in with Apple 全流程。
