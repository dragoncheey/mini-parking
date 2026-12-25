# 停哪里（Parking Where）

iOS 停车推荐 App 和它的后端。用户选择目的地，系统在目的地 3 公里内（结果太少时自动扩大到 10 公里），根据预计停车时长、费用规则、步行距离和数据可信度，推荐更合适的停车场。

- `ios/`：iOS App（SwiftUI + MapKit），打开、真机测试和上架说明见 [`ios/README.md`](ios/README.md)。
- `server/`：Node 后端，部署见 [`docs/self-hosted-deployment.md`](docs/self-hosted-deployment.md)。
- `utils/`：计费、推荐、路线、出入口、范围等纯逻辑。后端直接使用其中一部分，也是 iOS `ParkingCore` 的参考实现，两边用 `golden.json` 逐项比对。

原微信小程序已停用，代码已从仓库删除（需要时可从 git 历史 `0d25bf7` 找回）。

## 已实现

- 按预计停车时长计算费用，支持免费时长、计费单位、单日封顶、阶梯计费和按次/24 小时包段收费。
- 「通过 Apple 登录」，可在 App 内注销账号。
- 搜索地名、在地图上选点或用当前位置设置目的地。
- 首页地图展示目的地和候选停车场；选中停车场后画出范围、标出出入口。
- 录入时可在地图上圈出整个停车场的范围（比如整个小区），并标出入口/出口。
- 综合推荐不只按价格排序，会叠加步行距离、数据新鲜度和可信度。
- 距离按路线算，不按地图直线：步行距离是目的地到停车场出入口的步行路线，驾车距离是当前位置到能进车的入口的驾车路线（见下方「路线距离」）。
- 登录用户才允许上报停车场；停车场会展示上报用户头像/昵称作为数据来源。
- 支持车辆管理，可录入新能源小型车和燃油小型车车牌，并选择当前车辆；费用按当前车辆类型计算，未设置车辆时按默认规则。
- 只有上报人可以维护自己提交的停车场；修改收费规则后会清空旧的点赞/踩并把可信度重置为初始值（60），投票不会刷新数据的更新时间。
- 没有填写价格的停车场显示为「价格待补充」，排在有价格的停车场之后，不会被当成免费。
- 其他登录用户可以对停车场信息点赞或踩，影响可信度并参与推荐排序。
- 录入页支持拍照/上传收费牌或入口照片，由模型识别后自动回填收费规则。
- 导航跳转 Apple 地图、高德、百度或腾讯地图，可选具体入口，也可复制坐标。

## 本地测试

```bash
npm ci
npm test
```

覆盖计费、推荐排序、路线距离、出入口/范围校验、识别结果解析、登录与注销，以及后端接口。iOS 逻辑层的测试见 `ios/README.md`。

## 后端 API

本地启动 Node 后端：

```bash
cp .env.example .env
# 编辑 .env，至少补齐 SUPABASE_URL 和 SUPABASE_SERVICE_KEY
npm run dev:api
```

服务会自动读取项目根目录的 `.env`，已存在的系统环境变量优先级更高。iOS App 默认请求 `https://parking.kuaidianfanfan.com`，连本地后端的方法见 `ios/README.md`。

主要接口：

- `GET /health`：健康检查。
- `POST /api/login`：仅供本地开发，把 `code` 当作用户 ID；`NODE_ENV=production` 时返回 503。
- `POST /api/auth/apple`：iOS「通过 Apple 登录」。校验 Apple identity token（签名、`aud` = `APPLE_BUNDLE_ID`、nonce），账号 openid 为 `apple:<sub>`。
- `POST /api/auth/personal`：个人口令登录，给 App 主人自己用。配置了 `PERSONAL_LOGIN_PASSPHRASE`（至少 16 个字符）才开启，账号固定为 `personal:owner`；同一来源 15 分钟内输错 5 次会暂时拒绝。
- `DELETE /api/account`：注销账号。删除车辆、评价、反馈和头像昵称，分享过的停车场改为匿名保留；带 `authorizationCode` 且配置了 `APPLE_TEAM_ID` / `APPLE_KEY_ID` / `APPLE_PRIVATE_KEY` 时同时撤销 Apple 授权。
- `GET /api/parking-lots`、`GET /api/parking-lots/:id`：停车场列表和详情。`latitude`/`longitude` 是目的地，可选 `from_latitude`/`from_longitude` 是用户当前位置；配置了路线服务时，返回的停车场带 `routes`（见下方「路线距离」）。
- `POST /api/parking-lots`、`PUT /api/parking-lots/:id`：上报和维护停车场。
- `POST /api/parking-lots/:id/vote`：点赞/踩。
- `GET /api/vehicles`、`POST /api/vehicles`、`DELETE /api/vehicles/:id`：车辆管理。
- `POST /api/upload`：图片上传；服务端写入 Supabase Storage，默认 bucket 为 `parking-evidence`。
- `POST /api/recognize-parking`：停车场照片和文本识别。

数据库表结构在 `server/migration.sql`，执行后可用 `node server/seed.js` 导入示例停车场。

已有数据库升级时，按文件名顺序执行 `server/migrations/` 下的增量脚本（可重复执行），**先执行迁移再部署后端**。同一天的按文件名排序，例如先 `2026-12-20-entrances.sql`，再 `2026-12-20-parking-area.sql`。

没有配置模型环境变量时，服务会使用 mock 识别，方便先测试端到端流程。要启用模型识别，在 `.env` 中设置：

```bash
SENSENOVA_API_KEY=你的模型密钥
SENSENOVA_BASE_URL=https://token.sensenova.cn
SENSENOVA_MODEL=sensenova-6.7-flash-lite
MODEL_API_MOCK=0
```

不要把模型密钥写进 App 代码或提交到仓库。App 会下发到用户设备，密钥必须只存在服务端环境变量里。

当前识别默认使用支持图片输入的 `sensenova-6.7-flash-lite`，通过 SenseNova OpenAI 兼容接口 `POST https://token.sensenova.cn/v1/chat/completions` 调用。服务端会把 App 上传的照片 base64 转为 `image_url` data URL，多张图片会和文本提示一起发送给模型。

## 路线距离

停车场的距离不用地图直线算（隔着河、高架、围墙时直线距离会严重偏短），而是由服务端调用腾讯位置服务 WebService「距离矩阵」（`https://apis.map.qq.com/ws/distance/v1/matrix`）计算：

- 步行：目的地 ↔ 停车场每个出入口（出口也算，通常能走人；没标出入口时用中心点）。取最近的口，用于「到目的地步行 X」、步行分钟数、综合排序和「离得最近」排序。
- 驾车：用户当前位置 → 每个能进车的入口（入口/出入口；没有时用中心点）。用于卡片上的「驾车 X km」，以及推荐从哪个口进。
- 推荐入口：按「开到这个口 + 从这个口走到目的地」的总耗时最短来选；导航菜单第一项标「（推荐）」，详情页对应出入口标「推荐」。

在服务端环境变量（本地 `.env`，生产 `.env.server`）中配置：

```bash
TENCENT_MAP_KEY=腾讯位置服务 key（需开启 WebService）
TENCENT_MAP_SK=签名校验 SK（key 开启了签名校验时填写，否则留空）
TENCENT_MAP_TIMEOUT_MS=2500
```

- 没配 `TENCENT_MAP_KEY`、请求超时、配额用完或某个点附近没有路时，对应停车场退回直线距离，界面上明确标为「直线」，不会冒充步行距离。
- 计费按「计算次数」（起终点对数）算：每次搜索约为「停车场出入口数 + 能进车的口数」次。服务端按点对缓存（步行 24 小时、驾车 30 分钟，起点精确到约 11 米），key 无效或配额用完时暂停请求 1～10 分钟。
- 搜索范围（3 公里/10 公里）仍按直线判断「在不在范围内」，只决定候选集合；展示和排序用路线距离。
- 目的地和用户当前位置会经服务端发给腾讯位置服务，需在 App 隐私政策中说明位置信息的用途和第三方。

## Deployment

Production API traffic is served from `https://parking.kuaidianfanfan.com`.

- Runtime: Docker Compose on the self-owned server
- HTTPS/reverse proxy: an independently managed Caddy service on the server
- Database and evidence photos: hosted Supabase
- Auto deploy: pushes to `main` that touch the backend run `.github/workflows/deploy-api.yml` (test → rsync → `docker compose up --build`)
- Deployment runbook: `docs/self-hosted-deployment.md`

Tencent CloudBase is no longer part of the production runtime.

## 数据模型

示例数据在 `data/seedParking.js`，可通过 `node server/seed.js` 导入 Supabase。App 不读取本地示例或离线缓存，停车场、车辆、投票和维护都只通过后端 API 读写：

- `pricing.chargeType`：`hourly`、`flat`、`ladder`，分别表示按时、按次/包段、阶梯计费。
- `pricing.freeMinutes`：免费分钟数。
- `pricing.billingUnitMinutes` / `pricing.unitPrice`：计费单位和单价。
- `pricing.flatDurationMinutes` / `pricing.flatPrice` / `pricing.flatRepeat`：按次或 24 小时包段收费，例如 24 小时 10 元。
- `pricing.ladder`：阶梯计费。
- `pricing.pricingByVehicle.new_energy` / `pricing.pricingByVehicle.fuel`：按车型覆盖默认收费规则；未填写的字段会继承默认规则。
- `availability`：`high`、`medium`、`low`、`unknown`。历史字段，新分享不再填写，也不参与推荐。
- `parking_type`：`offstreet`（停车场/车库）、`street`（路边停车位）、`unknown`（老数据，按名称推测）。
- `entrances`：出入口列表 `[{kind, name, latitude, longitude, note}]`，`kind` 为 `entrance`/`exit`/`both`。停车场自身坐标是中心点；搜索时中心点或任一出入口在半径内即命中，导航可选具体出入口（出口不作为导航目标）。出入口必须在中心点 1 公里内，录入页和服务端都会拦截。共用逻辑在 `utils/entrances.js`。
- `area`：停车场范围，多边形顶点 `[{latitude, longitude}]`，至少 3 个、最多 30 个点，首尾不重复，边不能交叉，顶点须在停车场位置 1 公里内；空数组表示没圈范围。录入页在地图上点选，校验逻辑在 `utils/area.js`。
- `routes`（接口返回，不入库）：`{ provider, walking: [{ entranceIndex, meters, seconds }], driving: [...] }`，`entranceIndex` 为出入口下标，`-1` 表示中心点。计算逻辑在 `utils/routes.js`、`server/routeDistance.js`。
- `evidence.photos`：拍照/上传的收费牌或入口证据。
- `evidence.recognitionStatus`：识别/复核状态。
- `evidence.recognitionWarnings`：模型或 mock 识别给出的复核提示。
- `ownerId` / `owner`：上报用户信息，用于展示头像来源和判断维护权限。
- `confidence`：基础可信度；用户点赞/踩会动态调整展示可信度。
- `confidenceResetAt`：上报人维护后记录重置时间，同时清空该停车场旧评价。

核心计算在 `utils/pricing.js` 和 `utils/recommendation.js`。

## 车辆与车型计费

车辆管理页目前只支持小型车辆，类型为：

- `new_energy`：新能源小型车。
- `fuel`：燃油小型车。

停车场录入页默认收费规则等同燃油车/基础规则；开启“新能源小型车优惠”后，可以只填写新能源免费分钟。例如常州市新能源 2 小时免费，可填 `120`，计费单位和单价留空，系统会在 2 小时后继承停车场默认计费规则。若收费牌写明新能源和燃油车价格不同，也可以填写新能源自己的计费单位、单价、封顶或包段价格。
