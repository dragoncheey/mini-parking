#!/usr/bin/env node
// 用小程序/服务端共用的 JS 逻辑（utils/*.js、pages/add、pages/vehicles）算出一批参考结果，
// 写到 ios/ParkingCore/Tests/ParkingCoreTests/Fixtures/golden.json。
// Swift 版 ParkingCore 的测试读这份文件逐项比对，保证 iOS 算出来的费用、距离、排序和小程序一致。
//
// 用法：node ios/scripts/generate-core-fixtures.js
// 改了 utils/*.js 的计费/推荐/路线逻辑后要重新生成，并同步修改 Swift 实现。

const fs = require("fs");
const path = require("path");

const ROOT = path.join(__dirname, "..", "..");
const OUTPUT = path.join(__dirname, "..", "ParkingCore", "Tests", "ParkingCoreTests", "Fixtures", "golden.json");

// 固定「现在」，新鲜度惩罚才可复现。Swift 测试用同一个时间。
const NOW = Date.parse("2026-12-21T04:00:00.000Z");
Date.now = () => NOW;

// 页面脚本需要的最小 wx / getApp / Page 环境。
const storage = {};
global.wx = {
  getStorageSync: (key) => storage[key],
  setStorageSync: (key, value) => { storage[key] = value; },
  removeStorageSync: (key) => { delete storage[key]; },
  showToast: () => {},
  showModal: () => {},
  showActionSheet: () => {}
};
global.getApp = () => ({ globalData: {} });

const req = (relative) => require(path.join(ROOT, relative));
const { seedParkingLots } = req("data/seedParking");
const pricing = req("utils/pricing");
const recommendation = req("utils/recommendation");
const routes = req("utils/routes");
const area = req("utils/area");
const entrances = req("utils/entrances");
const geo = req("utils/geo");
const location = req("utils/location");
const storageUtils = req("utils/storage");
const { normalizeRecognition } = req("utils/recognition");

function loadPage(relative) {
  let config = null;
  global.Page = (value) => { config = value; };
  const file = require.resolve(path.join(ROOT, relative));
  delete require.cache[file];
  require(file);
  delete global.Page;
  return config;
}

function setDataPath(target, keyPath, value) {
  const keys = keyPath.replace(/\[(\d+)\]/g, ".$1").split(".");
  let node = target;
  for (let index = 0; index < keys.length - 1; index += 1) {
    const key = keys[index];
    node[key] = Array.isArray(node[key]) ? node[key].slice() : { ...(node[key] || {}) };
    node = node[key];
  }
  node[keys[keys.length - 1]] = value;
}

function createPage(config, data) {
  const page = { data: JSON.parse(JSON.stringify({ ...config.data, ...(data || {}) })) };
  page.setData = function setData(updates, callback) {
    Object.keys(updates).forEach((key) => setDataPath(this.data, key, updates[key]));
    if (typeof callback === "function") callback();
  };
  Object.keys(config).forEach((key) => {
    if (typeof config[key] === "function") page[key] = config[key];
  });
  return page;
}

const clean = (value) => JSON.parse(JSON.stringify(value === undefined ? null : value));
const orNull = (value) => (value === undefined ? null : value);

// ---------------------------------------------------------------------------
// 计费
// ---------------------------------------------------------------------------

const pricingRules = [
  ...seedParkingLots.map((lot) => lot.pricing),
  {},
  { chargeType: "hourly", billingUnitMinutes: 60 },
  { chargeType: "hourly", unitPrice: 0 },
  { chargeType: "hourly", freeMinutes: 15, billingUnitMinutes: 30, unitPrice: 2.5, minCharge: 4 },
  { chargeType: "hourly", freeMinutes: 0, billingUnitMinutes: 60, unitPrice: 6, maxDailyPrice: 30 },
  { chargeType: "hourly", billingUnitMinutes: "45", unitPrice: "3.3", notes: "字符串数字" },
  { chargeType: "flat", flatDurationMinutes: 1440, flatPrice: 10, flatRepeat: false },
  { chargeType: "flat", flatDurationMinutes: 720, flatPrice: 8, freeMinutes: 30, maxDailyPrice: 12 },
  { chargeType: "flat", packageMinutes: 1440, packagePrice: 20 },
  { chargeType: "flat", flatDurationMinutes: 0, packageMinutes: 600, flatPrice: 5 },
  { chargeType: "flat", flatDurationMinutes: 1440 },
  { chargeType: "ladder", ladder: [{ untilMinutes: 360, billingUnitMinutes: 360, unitPrice: 5 }, { untilMinutes: null, billingUnitMinutes: 60, unitPrice: 2 }] },
  { chargeType: "ladder", freeMinutes: 60, ladder: [{ untilMinutes: 120, billingUnitMinutes: 30, unitPrice: 3 }, { untilMinutes: 1440, billingUnitMinutes: 60, unitPrice: 4 }], maxDailyPrice: 50 },
  { chargeType: "ladder", freeMinutes: 200, ladder: [{ untilMinutes: 120, billingUnitMinutes: 60, unitPrice: 5 }, { billingUnitMinutes: 60, unitPrice: 1.5 }] },
  { chargeType: "ladder", ladder: [{ untilMinutes: 60, billingUnitMinutes: 60 }] },
  { ladder: [{ billingUnitMinutes: 60, unitPrice: 4 }] },
  { chargeType: "ladder", ladder: [{ untilMinutes: 90.5, billingUnitMinutes: 15, unitPrice: 1.25 }, { untilMinutes: 60, billingUnitMinutes: 60, unitPrice: 9 }, { untilMinutes: null, billingUnitMinutes: 120, unitPrice: 7 }] },
  { chargeType: "hourly", unitPrice: 5, billingUnitMinutes: 60, pricingByVehicle: { new_energy: { freeMinutes: 120 } } },
  { chargeType: "flat", flatPrice: 5, freeMinutes: 60, pricingByVehicle: { new_energy: { freeMinutes: 120, flatPrice: 3 }, fuel: { flatRepeat: false } } },
  { chargeType: "ladder", ladder: [{ untilMinutes: 120, billingUnitMinutes: 60, unitPrice: 5 }, { untilMinutes: null, billingUnitMinutes: 60, unitPrice: 8 }], pricingByVehicle: { new_energy: { ladder: [{ untilMinutes: null, billingUnitMinutes: 60, unitPrice: 1 }], maxDailyPrice: 10 } } },
  { chargeType: "hourly", billingUnitMinutes: 60, pricingByVehicle: { new_energy: { unitPrice: 2 } } },
  { chargeType: "hourly", freeMinutes: 30, unitPrice: 1.1, billingUnitMinutes: 10, notes: "免费30分钟" }
];

const durations = [0, 1, 15, 29, 30, 31, 59, 60, 61, 90, 119, 120, 121, 180, 240, 360, 361, 480, 600, 1439, 1440, 1441, 1500, 2880, 4321, 10080];
const vehicleTypes = [null, "fuel", "new_energy"];

const pricingCases = pricingRules.map((rule) => ({
  pricing: rule,
  results: vehicleTypes.map((vehicleType) => ({
    vehicleType,
    known: pricing.isPricingKnown(rule, vehicleType),
    description: vehicleType ? pricing.describePricingForVehicle(rule, vehicleType) : pricing.describePricing(rule),
    fees: durations.map((minutes) => (vehicleType
      ? pricing.calculateParkingFeeForVehicle(minutes, rule, vehicleType)
      : pricing.calculateParkingFee(minutes, rule)))
  }))
}));

const moneyValues = [0, 0.004, 0.005, 1, 2.5, 3.333, 10, 12.345, 1.005, 0.125, 99.999, 100];
const durationValues = [0, 1, 30, 59.5, 60, 61, 90, 120, 1439, 1440, 1441, 1500, 2880, 10080, 10141];
const distanceValues = [null, 0, 0.4, 1, 12.5, 999, 999.5, 1000, 1049, 1050, 1250, 1350, 2450, 9999, 12345];

// ---------------------------------------------------------------------------
// 地理
// ---------------------------------------------------------------------------

const geoPairs = [
  [{ latitude: 31.23041, longitude: 121.4737 }, { latitude: 31.23208, longitude: 121.47665 }],
  [{ latitude: 31.2, longitude: 121.4 }, { latitude: 31.2, longitude: 121.4 }],
  [{ latitude: 39.9087, longitude: 116.3975 }, { latitude: 31.2304, longitude: 121.4737 }],
  [{ latitude: 22.54, longitude: 114.05 }, { latitude: 22.5412, longitude: 114.0533 }],
  [{ latitude: 31, longitude: 121 }, { latitude: 31.002, longitude: 121 }]
].map(([a, b]) => ({ a, b, meters: geo.calculateDistanceMeters(a, b) }));

// ---------------------------------------------------------------------------
// 范围
// ---------------------------------------------------------------------------

const SQUARE = [
  { latitude: 31.2005, longitude: 121.3995 },
  { latitude: 31.2005, longitude: 121.4005 },
  { latitude: 31.1995, longitude: 121.4005 },
  { latitude: 31.1995, longitude: 121.3995 }
];
const areaInputs = [
  SQUARE,
  [SQUARE[0], SQUARE[2], SQUARE[1], SQUARE[3]],
  [...SQUARE, SQUARE[0]],
  [SQUARE[0], SQUARE[0], SQUARE[1], SQUARE[2]],
  [SQUARE[0], SQUARE[1]],
  [{ latitude: 31.2000004, longitude: 121.40000049 }, { latitude: 31.2010001, longitude: 121.4 }, { latitude: 31.2, longitude: 121.4012 }],
  [{ latitude: 31.3, longitude: 121.4 }, { latitude: 31.3, longitude: 121.401 }, { latitude: 31.301, longitude: 121.401 }],
  Array.from({ length: 32 }, (_, index) => ({
    latitude: 31.2 + 0.0004 * Math.sin((index / 32) * 2 * Math.PI),
    longitude: 121.4 + 0.0004 * Math.cos((index / 32) * 2 * Math.PI)
  })),
  [{ latitude: 31.2, longitude: 121.4 }, { latitude: 31.25, longitude: 121.4 }, { latitude: 31.25, longitude: 121.45 }, { latitude: 31.2, longitude: 121.45 }],
  []
];
const areaCenter = { latitude: 31.2, longitude: 121.4 };
const areaCases = areaInputs.map((input) => ({
  input,
  normalized: area.normalizeArea(input),
  squareMeters: area.areaSquareMeters(input),
  selfIntersecting: area.isSelfIntersecting(input),
  validation: area.validateArea(areaCenter, input),
  sizeText: area.formatAreaSize(area.areaSquareMeters(input)),
  focusPoints: area.buildFocusPoints({ location: areaCenter, area: input }, [])
}));
const areaSizeValues = [0, 3, 14, 15, 99, 9999, 10000, 12345, 15000, 250000];

// ---------------------------------------------------------------------------
// 停车场：出入口、路线、推荐
// ---------------------------------------------------------------------------

const daysAgo = (days) => new Date(NOW - days * 86400000).toISOString();
const DEST = { latitude: 31.23041, longitude: 121.4737 };

const syntheticLots = [
  {
    id: "gated-community",
    name: "翠苑小区地面停车场",
    address: "示例市翠苑路 1 号",
    source: "user",
    parkingType: "offstreet",
    updatedAt: daysAgo(3),
    confidence: 63,
    location: { latitude: 31.2321, longitude: 121.4751 },
    entrances: [
      { kind: "entrance", name: "北门", latitude: 31.2329, longitude: 121.4751, note: "限高2.1米" },
      { kind: "exit", name: "", latitude: 31.2316, longitude: 121.4745, note: "" },
      { kind: "both", name: "", latitude: 31.2321, longitude: 121.4762, note: "" }
    ],
    area: SQUARE,
    routes: {
      provider: "tencent",
      walking: [{ entranceIndex: 0, meters: 410, seconds: 330 }, { entranceIndex: 1, meters: 260 }, { entranceIndex: 2, meters: 380, seconds: 300 }],
      driving: [{ entranceIndex: 0, meters: 2100, seconds: 420 }, { entranceIndex: 2, meters: 1800, seconds: 480 }]
    },
    access: { entrance: "从北门进", walkingPenaltyMinutes: 2, tags: [] },
    pricing: { chargeType: "hourly", freeMinutes: 15, billingUnitMinutes: 60, unitPrice: 4, maxDailyPrice: 30 },
    openReports: 1
  },
  {
    id: "partial-driving",
    name: "地下车库（驾车数据不全）",
    address: "示例市中山路 5 号",
    source: "user",
    parkingType: "offstreet",
    updatedAt: daysAgo(20),
    confidence: 60,
    location: { latitude: 31.2289, longitude: 121.4712 },
    entrances: [
      { kind: "entrance", name: "东入口", latitude: 31.2290, longitude: 121.4719, note: "" },
      { kind: "entrance", name: "西入口", latitude: 31.2288, longitude: 121.4705, note: "" }
    ],
    routes: {
      provider: "tencent",
      walking: [{ entranceIndex: 0, meters: 520, seconds: 400 }, { entranceIndex: 1, meters: 450, seconds: 380 }],
      driving: [{ entranceIndex: 0, meters: 1500, seconds: 300 }, { entranceIndex: 1, meters: 1700 }]
    },
    pricing: { chargeType: "ladder", ladder: [{ untilMinutes: 120, billingUnitMinutes: 60, unitPrice: 5 }, { untilMinutes: null, billingUnitMinutes: 60, unitPrice: 8 }] }
  },
  {
    id: "straight-only",
    name: "滨江路边停车",
    address: "滨江路",
    source: "user",
    parkingType: "street",
    updatedAt: daysAgo(60),
    confidence: 40,
    location: { latitude: 31.2352, longitude: 121.4790 },
    entrances: [{ kind: "both", name: "", latitude: 31.2353, longitude: 121.4792, note: "" }],
    pricing: { chargeType: "flat", flatDurationMinutes: 1440, flatPrice: 15 },
    openReports: 5
  },
  {
    id: "center-route",
    name: "只有中心点路线",
    address: "",
    source: "manual",
    updatedAt: "2026-12-01",
    confidence: 90,
    location: { latitude: 31.2268, longitude: 121.4760 },
    routes: { provider: "tencent", walking: [{ entranceIndex: -1, meters: 700, seconds: 560 }], driving: [{ entranceIndex: -1, meters: 3200, seconds: 610 }] },
    pricing: { chargeType: "hourly", unitPrice: 0 }
  },
  {
    id: "no-price-far",
    name: "收费待补充的停车楼",
    address: "示例市远方路",
    source: "user",
    updatedAt: daysAgo(1),
    confidence: 60,
    location: { latitude: 31.2520, longitude: 121.4737 },
    pricing: {}
  },
  {
    id: "exit-only",
    name: "只有出口",
    address: "测试路",
    source: "user",
    parkingType: "unknown",
    updatedAt: daysAgo(10),
    confidence: 70,
    location: { latitude: 31.2310, longitude: 121.4725 },
    entrances: [{ kind: "exit", name: "南出口", latitude: 31.2306, longitude: 121.4725, note: "" }],
    routes: { provider: "tencent", walking: [], driving: [{ entranceIndex: -1, meters: 900, seconds: 200 }, { entranceIndex: 0, meters: 950, seconds: 180 }] },
    pricing: { chargeType: "hourly", billingUnitMinutes: 30, unitPrice: 2, pricingByVehicle: { new_energy: { freeMinutes: 120 } } }
  },
  {
    id: "hint-only",
    name: "没有坐标",
    address: "坐标缺失",
    source: "user",
    updatedAt: "not a date",
    confidence: 55,
    distanceHintMeters: 640,
    pricing: { chargeType: "hourly", billingUnitMinutes: 60, unitPrice: 3 }
  }
];

const lots = [...seedParkingLots, ...syntheticLots];

function routeSummaryOutput(lot, destination) {
  const decorated = storageUtils.decorateLot(lot);
  const summary = routes.summarizeLotRoutes(decorated, destination);
  const leg = (item) => (item ? { entranceIndex: item.entranceIndex, meters: item.meters, seconds: orNull(item.seconds), source: orNull(item.source) } : null);
  return {
    id: lot.id,
    walking: leg(summary.walking),
    walkingLegs: summary.walkingLegs.map(leg),
    driving: leg(summary.driving),
    rankedEntrances: summary.rankedEntrances.map((item) => ({ index: item.index, label: item.label, cost: orNull(item.cost) })),
    recommendedEntrance: summary.recommendedEntrance ? summary.recommendedEntrance.index : null,
    navigationLabels: location.buildNavigationActions(decorated, { destination }).map((item) => item.label),
    copiedText: decorated.location && decorated.location.latitude != null ? location.buildCopiedLocationText(decorated) : null,
    drivingText: routes.formatDrivingText(summary.driving),
    walkingTexts: summary.walkingLegs.map(routes.formatWalkingLegText)
  };
}

const routeCases = lots.map((lot) => routeSummaryOutput(lot, DEST));

function recommendationOutput(item) {
  return {
    id: item.id,
    fee: orNull(item.fee),
    priceKnown: item.priceKnown,
    feeText: item.feeText,
    durationText: item.durationText,
    distanceMeters: orNull(item.distanceMeters),
    distanceText: item.distanceText,
    distanceSource: item.distanceSource,
    walkingMinutes: item.walkingMinutes,
    walkSummaryText: item.walkSummaryText,
    drivingMeters: orNull(item.drivingMeters),
    drivingMinutes: orNull(item.drivingMinutes),
    drivingText: item.drivingText,
    recommendedEntranceIndex: orNull(item.recommendedEntranceIndex),
    recommendedEntranceLabel: item.recommendedEntranceLabel,
    routeHintText: item.routeHintText,
    pricingText: item.pricingText,
    radiusDistanceMeters: orNull(item.radiusDistanceMeters),
    score: item.score,
    tags: item.tags,
    rank: item.rank,
    isBest: item.isBest,
    reason: item.reason
  };
}

const scenarios = [
  { durationMinutes: 60, destination: DEST, searchRadiusMeters: 3000, vehicleType: "" },
  { durationMinutes: 180, destination: DEST, searchRadiusMeters: 3000, vehicleType: "" },
  { durationMinutes: 180, destination: DEST, searchRadiusMeters: 3000, vehicleType: "new_energy" },
  { durationMinutes: 30, destination: DEST, searchRadiusMeters: 10000, vehicleType: "fuel" },
  { durationMinutes: 1500, destination: { latitude: 31.2300, longitude: 121.4750 }, searchRadiusMeters: 3000, vehicleType: "" },
  { durationMinutes: 240, destination: null, searchRadiusMeters: 0, vehicleType: "" },
  { durationMinutes: 120, destination: { latitude: 40, longitude: 116 }, searchRadiusMeters: 3000, vehicleType: "" }
];

const recommendationCases = scenarios.map((scenario) => {
  const decorated = lots.map(storageUtils.decorateLot);
  const list = recommendation.recommendParkingLots({ ...scenario, lots: decorated });
  return {
    scenario,
    results: list.map(recommendationOutput),
    summary: recommendation.buildRecommendationSummary(list),
    sorted: {
      comprehensive: recommendation.sortRecommendationsByMode(list, "comprehensive").map((item) => item.id),
      price: recommendation.sortRecommendationsByMode(list, "price").map((item) => item.id),
      distance: recommendation.sortRecommendationsByMode(list, "distance").map((item) => item.id)
    }
  };
});

// 首页按名称关键词推测路内/路外（老数据没有 parkingType）。
const homePage = loadPage("pages/index/index.js");
void homePage;

// ---------------------------------------------------------------------------
// 分享/编辑表单
// ---------------------------------------------------------------------------

const addPage = loadPage("pages/add/add.js");
const availabilityValues = ["high", "medium", "low", "unknown"];
const emptyForm = JSON.parse(JSON.stringify(addPage.data.form));

const formInputs = [
  { name: "A", address: "B", latitude: "31", longitude: "120", parkingType: "offstreet", chargeType: "hourly", billingUnitMinutes: "60", unitPrice: "5" },
  { name: " 星河广场 ", address: " 中心路 88 号 ", latitude: "31.23041", longitude: "121.4737", parkingType: "street", chargeType: "hourly", freeMinutes: "15", billingUnitMinutes: "30", unitPrice: "2.5", maxDailyPrice: "40", minCharge: "3", notes: " 夜间另算 ", walkingPenaltyMinutes: "2", entrance: "东门下坡" },
  { name: "A", address: "B", latitude: "31", longitude: "120", parkingType: "offstreet", chargeType: "flat", flatDurationMinutes: "1440", flatPrice: "5", freeMinutes: "60", newEnergyEnabled: true, newEnergyFreeMinutes: "120", newEnergyBillingUnitMinutes: "60", newEnergyUnitPrice: "5", newEnergyFlatPrice: "3" },
  { name: "A", address: "B", latitude: "31", longitude: "120", parkingType: "offstreet", chargeType: "hourly", billingUnitMinutes: "60", unitPrice: "5", newEnergyEnabled: true, newEnergyFreeMinutes: "120", newEnergyUnitPrice: "2", newEnergyFlatPrice: "9", newEnergyMaxDailyPrice: "20" },
  { name: "A", address: "B", latitude: "31", longitude: "120", parkingType: "offstreet", chargeType: "ladder", ladderRows: [{ id: "a", untilMinutes: "", billingUnitMinutes: "60", unitPrice: "5" }], newEnergyEnabled: true, newEnergyFreeMinutes: "", newEnergyUnitPrice: "2", newEnergyNotes: "新能源 2 小时免费" },
  { name: "A", address: "B", latitude: "31", longitude: "120", parkingType: "offstreet", chargeType: "ladder", ladderRows: [{ id: "a", untilMinutes: "360", billingUnitMinutes: "360", unitPrice: "5" }, { id: "b", untilMinutes: " ", billingUnitMinutes: "", unitPrice: "2" }] },
  { name: "A", address: "B", latitude: "31", longitude: "120", parkingType: "offstreet", chargeType: "flat", flatPrice: "5", flatRepeat: false, newEnergyEnabled: false, newEnergyFreeMinutes: "120" },
  { name: "A", address: "B", latitude: "31.2", longitude: "121.4", parkingType: "offstreet", chargeType: "hourly", unitPrice: "1", area: SQUARE, entrances: [{ kind: "entrance", name: "  北门入口很长很长很长很长很长很长很长很长很长  ", latitude: 31.2005, longitude: 121.4, note: "限高" }, { kind: "both", name: "", latitude: 31.1996, longitude: 121.4004, note: " 夜间关闭 " }] },
  // 校验失败的各种情况
  { name: "", address: "B" },
  { name: "A", address: " " },
  { name: "A", address: "B", parkingType: "" },
  { name: "A", address: "B", parkingType: "street", latitude: "abc", longitude: "120" },
  { name: "A", address: "B", parkingType: "street", latitude: "31.2", longitude: "121.4", entrances: [{ kind: "entrance", name: "", latitude: 31.3, longitude: 121.4, note: "" }] },
  { name: "A", address: "B", parkingType: "street", latitude: "31.2", longitude: "121.4", area: [SQUARE[0], SQUARE[2], SQUARE[1], SQUARE[3]] },
  { name: "A", address: "B", parkingType: "street", latitude: "31.2", longitude: "121.4", chargeType: "flat", flatDurationMinutes: "0", flatPrice: "5" },
  { name: "A", address: "B", parkingType: "street", latitude: "31.2", longitude: "121.4", chargeType: "flat", flatPrice: "" },
  { name: "A", address: "B", parkingType: "street", latitude: "31.2", longitude: "121.4", chargeType: "flat", flatPrice: "-1" },
  { name: "A", address: "B", parkingType: "street", latitude: "31.2", longitude: "121.4", chargeType: "ladder", ladderRows: [] },
  { name: "A", address: "B", parkingType: "street", latitude: "31.2", longitude: "121.4", chargeType: "ladder", ladderRows: [{ id: "a", untilMinutes: "60", billingUnitMinutes: "0", unitPrice: "5" }] },
  { name: "A", address: "B", parkingType: "street", latitude: "31.2", longitude: "121.4", chargeType: "ladder", ladderRows: [{ id: "a", untilMinutes: "60", billingUnitMinutes: "60", unitPrice: "5" }, { id: "b", untilMinutes: "", billingUnitMinutes: "60", unitPrice: "" }] },
  { name: "A", address: "B", parkingType: "street", latitude: "31.2", longitude: "121.4", chargeType: "ladder", ladderRows: [{ id: "a", untilMinutes: "-5", billingUnitMinutes: "60", unitPrice: "5" }] },
  { name: "A", address: "B", parkingType: "street", latitude: "31.2", longitude: "121.4", chargeType: "hourly", billingUnitMinutes: "0", unitPrice: "5" },
  { name: "A", address: "B", parkingType: "street", latitude: "31.2", longitude: "121.4", chargeType: "hourly", unitPrice: "" },
  { name: "A", address: "B", parkingType: "street", latitude: "31.2", longitude: "121.4", chargeType: "hourly", unitPrice: "-2" }
];

const formCases = formInputs.map((overrides, index) => {
  const availability = availabilityValues[index % availabilityValues.length];
  const form = { ...emptyForm, ...overrides };
  const page = createPage(addPage, { form, availabilityIndex: availabilityValues.indexOf(availability), evidencePhotos: [] });
  page.updatePricePreview();
  return {
    form: { ...form, availability },
    validation: addPage.validate.call(page, form) || null,
    priceFilled: addPage.isPriceFilled.call(page, form),
    payload: clean(page.buildApiPayload()),
    pricePreview: page.data.pricePreview.map((item) => item.feeText)
  };
});

const recognitionInputs = [
  { name: "星河广场停车场", address: "中心路 88 号", pricing: { chargeType: "hourly", freeMinutes: 30, billingUnitMinutes: 60, unitPrice: 5, maxDailyPrice: 40 }, availability: "medium", confidence: 82, location: { latitude: 31.2, longitude: 121.4 }, walkingPenaltyMinutes: 3 },
  { pricing: { chargeType: "flat", flatPrice: 0, flatDurationMinutes: 720, flatRepeat: "否", pricingByVehicle: { new_energy: { freeMinutes: 120, flatPrice: 3, notes: "新能源优惠" } } }, warnings: ["看不清"] },
  { pricing: { tiers: [{ untilMinutes: 360, billingUnitMinutes: 360, unitPrice: 5 }, { untilMinutes: null, unitPrice: 2 }], notes: "前6小时5元" }, access: { entrance: "B2 入口" } },
  {}
];
const recognitionCases = recognitionInputs.map((raw, index) => {
  const recognition = normalizeRecognition(raw);
  const baseForm = { ...emptyForm, name: "旧名称", latitude: "30", longitude: "120", flatPrice: "9", maxDailyPrice: "50", notes: "旧备注" };
  const page = createPage(addPage, { form: baseForm, availabilityIndex: 3 });
  page.applyRecognition(recognition);
  return {
    form: { ...baseForm, availability: "unknown" },
    recognition,
    result: { ...page.data.form, availability: availabilityValues[page.data.availabilityIndex] },
    index
  };
});

// ---------------------------------------------------------------------------
// 车牌键盘
// ---------------------------------------------------------------------------

const vehiclesPage = loadPage("pages/vehicles/vehicles.js");
const plateSequences = [
  ["苏", "A", "1", "2", "3", "4", "5"],
  ["苏", "A", "1", "2", "3", "4", "5", "6"],
  ["京", "1", "A", "B", "学", "C", "D", "E", "F", "G", "H"],
  ["粤", "B", "D", "1", "2", "删除", "删除", "3", "4", "5", "6", "7"],
  ["沪", "A", "1", "2", "focus:1", "C", "删除", "删除", "删除", "删除"],
  ["删除", "浙", "focus:0", "苏", "A", "警"],
  ["川", "A", "1", "2", "3", "4", "5", "6", "7", "8"]
];
const plateCases = plateSequences.map((keys) => {
  const page = createPage(vehiclesPage, {});
  const steps = keys.map((key) => {
    if (key.startsWith("focus:")) {
      page.setPlateFocus({ currentTarget: { dataset: { index: Number(key.slice(6)) } } });
    } else {
      page.onPlateKeyTap({ currentTarget: { dataset: { key } } });
    }
    return { plate: page.data.form.plateNumber, activeIndex: page.data.form.activePlateIndex };
  });
  return {
    keys,
    steps,
    display: page.data.form.plateDisplay,
    vehicleType: page.data.form.vehicleType,
    validation: vehiclesPage.validatePlate.call(page, page.data.form.plateNumber) || null
  };
});

const output = {
  generatedFrom: "utils/*.js, pages/add/add.js, pages/vehicles/vehicles.js",
  now: new Date(NOW).toISOString(),
  durations,
  pricingCases,
  money: moneyValues.map((value) => ({ value, text: pricing.formatMoney(value) })),
  durationTexts: durationValues.map((value) => ({ value, text: pricing.formatDuration(value) })),
  distanceTexts: distanceValues.map((value) => ({ value, text: geo.formatDistance(value) })),
  geoPairs,
  areaCenter,
  areaCases,
  areaSizes: areaSizeValues.map((value) => ({ value, text: area.formatAreaSize(value) })),
  lots,
  destination: DEST,
  routeCases,
  recommendationCases,
  formCases,
  recognitionCases,
  plateCases,
  entranceLabels: entrances.normalizeEntrances(syntheticLots[0].entrances).map((item, index) => entrances.entranceLabel(item, index))
};

fs.mkdirSync(path.dirname(OUTPUT), { recursive: true });
fs.writeFileSync(OUTPUT, `${JSON.stringify(output, null, 2)}\n`);
console.log(`wrote ${path.relative(ROOT, OUTPUT)}: ${pricingCases.length} pricing rules, ${recommendationCases.length} recommendation scenarios, ${formCases.length} forms, ${plateCases.length} plate sequences`);
