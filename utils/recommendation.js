const { getAccessPoints } = require("./entrances");
const {
  calculateParkingFee,
  calculateParkingFeeForVehicle,
  describePricing,
  describePricingForVehicle,
  formatDuration,
  formatMoney,
  isPricingKnown
} = require("./pricing");
const { calculateDistanceMeters, estimateWalkingMinutes, formatDistance } = require("./location");

const RECOMMENDATION_PAGE_SIZE = 10;
// 新停车场的初始可信度，与 server/db.js computeCredibility(0, 0) 保持一致。
const INITIAL_CONFIDENCE = 60;
// 价格未知的停车场排在所有有价格的停车场之后。
const UNKNOWN_PRICE_SCORE_OFFSET = 100000;
const UNKNOWN_PRICE_TEXT = "价格待补充";
const REPORTED_TAG_TEXT = "有车主反馈";
// 每条未处理反馈加的排序惩罚（最多算 3 条），与 1 元费用同量级。
const REPORT_PENALTY_PER_REPORT = 2;
const MAX_PENALIZED_REPORTS = 3;

function daysSince(dateText) {
  const timestamp = Date.parse(dateText);
  if (!Number.isFinite(timestamp)) {
    return 999;
  }

  const now = Date.now();
  return Math.max(0, Math.floor((now - timestamp) / 86400000));
}

function freshnessPenalty(updatedAt) {
  const days = daysSince(updatedAt);
  if (days <= 14) {
    return 0;
  }
  if (days <= 45) {
    return 2;
  }
  return 6;
}

function confidencePenalty(confidence) {
  const value = Number.isFinite(Number(confidence)) ? Number(confidence) : 50;
  return Math.max(0, (85 - value) / 8);
}

function collectTags(lot, fee, cheapestFee, walkingMinutes) {
  const tags = [];

  if (!lot.priceKnown) {
    tags.push(UNKNOWN_PRICE_TEXT);
  } else if (fee === 0) {
    tags.push("当前时长免费");
  } else if (fee === cheapestFee) {
    tags.push("费用最低");
  }

  if (walkingMinutes <= 5) {
    tags.push("步行近");
  }

  if (Number(lot.openReports) > 0) {
    tags.push(REPORTED_TAG_TEXT);
  }

  // 只有可信度跌破初始值（有人踩过）才提示复核
  if (Number.isFinite(Number(lot.confidence)) && Number(lot.confidence) < INITIAL_CONFIDENCE) {
    tags.push("建议复核");
  }

  return tags;
}

function buildReason(item, cheapestFee) {
  const parts = [];

  if (!item.priceKnown) {
    parts.push("收费规则待补充");
  } else if (item.fee === 0) {
    parts.push(`${item.durationText}内预计免费`);
  } else {
    parts.push(`${item.durationText}预计${item.feeText}`);
  }

  parts.push(`步行约${item.walkingMinutes}分钟`);

  if (item.priceKnown && item.fee > cheapestFee) {
    parts.push("但距离或可信度更均衡");
  }

  return parts.join("，");
}

function isWithinSearchRadius(distanceMeters, radiusMeters) {
  const radius = Number(radiusMeters);
  if (!Number.isFinite(radius) || radius <= 0) {
    return true;
  }

  const distance = Number(distanceMeters);
  return Number.isFinite(distance) && distance <= radius;
}

// 到目的地的距离取「中心点和所有出入口」里最近的那个：大停车场的中心点可能离实际出口很远。
function nearestAccessDistance(destination, lot) {
  return getAccessPoints(lot).reduce((best, point) => {
    const distance = calculateDistanceMeters(destination, point);
    return distance != null && (best == null || distance < best) ? distance : best;
  }, null);
}

function recommendParkingLots(options) {
  const lots = Array.isArray(options.lots) ? options.lots : [];
  const durationMinutes = Math.max(1, Number(options.durationMinutes) || 60);
  const destination = options.destination || options.userLocation || null;
  const searchRadiusMeters = Number(options.searchRadiusMeters) || 0;
  const preferences = options.preferences || {};
  const vehicleType = options.vehicleType || "";
  const walkMinuteValue = Number.isFinite(Number(preferences.walkMinuteValue))
    ? Number(preferences.walkMinuteValue)
    : 0.8;

  const priced = lots.map((lot) => {
    const measuredDistance = nearestAccessDistance(destination, lot);
    const distanceMeters = measuredDistance == null ? lot.distanceHintMeters : measuredDistance;
    const walkingMinutes = estimateWalkingMinutes(distanceMeters, lot.access && lot.access.walkingPenaltyMinutes);
    const priceKnown = isPricingKnown(lot.pricing, vehicleType);
    const fee = !priceKnown
      ? null
      : vehicleType
        ? calculateParkingFeeForVehicle(durationMinutes, lot.pricing, vehicleType)
        : calculateParkingFee(durationMinutes, lot.pricing);
    const score = (priceKnown ? fee : UNKNOWN_PRICE_SCORE_OFFSET)
      + walkingMinutes * walkMinuteValue
      + confidencePenalty(lot.confidence)
      + freshnessPenalty(lot.updatedAt)
      + Math.min(Number(lot.openReports) || 0, MAX_PENALIZED_REPORTS) * REPORT_PENALTY_PER_REPORT;

    return {
      ...lot,
      fee,
      priceKnown,
      feeText: priceKnown ? formatMoney(fee) : UNKNOWN_PRICE_TEXT,
      durationText: formatDuration(durationMinutes),
      distanceMeters,
      distanceText: formatDistance(distanceMeters),
      walkingMinutes,
      pricingText: vehicleType
        ? describePricingForVehicle(lot.pricing, vehicleType)
        : describePricing(lot.pricing),
      measuredDistance: measuredDistance != null,
      score: Math.round(score * 10) / 10
    };
  }).filter((item) => isWithinSearchRadius(item.distanceMeters, searchRadiusMeters));

  const cheapestFee = priced.reduce((min, item) => (item.priceKnown ? Math.min(min, item.fee) : min), Infinity);
  const sorted = priced
    .map((item) => ({
      ...item,
      tags: collectTags(item, item.fee, cheapestFee, item.walkingMinutes)
    }))
    .sort((a, b) => a.score - b.score
      || getFiniteNumber(a.fee, Infinity) - getFiniteNumber(b.fee, Infinity)
      || a.walkingMinutes - b.walkingMinutes)
    .map((item, index) => ({
      ...item,
      rank: index + 1,
      isBest: index === 0,
      bestClass: index === 0 ? "is-best" : "",
      reason: buildReason(item, cheapestFee)
    }));

  return sorted;
}

function getFiniteNumber(value, fallback) {
  if (value === null || value === undefined || value === "") {
    return fallback;
  }
  const number = Number(value);
  return Number.isFinite(number) ? number : fallback;
}

function sortRecommendationsByMode(recommendations, mode) {
  const list = Array.isArray(recommendations) ? recommendations : [];
  const sortMode = mode === "price" || mode === "distance" ? mode : "comprehensive";
  const sorted = list.slice().sort((a, b) => {
    const aFee = getFiniteNumber(a.fee, Infinity);
    const bFee = getFiniteNumber(b.fee, Infinity);
    const aDistance = getFiniteNumber(a.distanceMeters, Infinity);
    const bDistance = getFiniteNumber(b.distanceMeters, Infinity);
    const aScore = getFiniteNumber(a.score, Infinity);
    const bScore = getFiniteNumber(b.score, Infinity);

    if (sortMode === "price") {
      return aFee - bFee || aDistance - bDistance || aScore - bScore;
    }
    if (sortMode === "distance") {
      return aDistance - bDistance || aFee - bFee || aScore - bScore;
    }
    return aScore - bScore || aFee - bFee || aDistance - bDistance;
  });

  return sorted.map((item, index) => ({
    ...item,
    rank: index + 1,
    isBest: index === 0,
    bestClass: index === 0 ? "is-best" : ""
  }));
}

function paginateRecommendations(recommendations, limit, pageSize) {
  const list = Array.isArray(recommendations) ? recommendations : [];
  const size = Math.max(1, Number(pageSize) || RECOMMENDATION_PAGE_SIZE);
  const visibleLimit = Math.max(size, Number(limit) || size);
  const items = list.slice(0, visibleLimit);

  return {
    items,
    nextLimit: visibleLimit + size,
    hasMore: items.length < list.length
  };
}

function buildRecommendationSummary(recommendations) {
  if (!recommendations.length) {
    return "目的地 3 公里内还没有匹配的停车场，可以换个目的地、清空搜索词，或先录入停车场。";
  }

  const best = recommendations[0];
  const priced = recommendations.filter((item) => item.priceKnown !== false);
  if (!priced.length) {
    return `附近停车场的收费规则都还没补充，${best.name} 距离最合适。`;
  }
  const cheapest = priced.reduce((current, item) => (item.fee < current.fee ? item : current), priced[0]);

  if (best.id === cheapest.id) {
    return `综合推荐 ${best.name}：${best.reason}。`;
  }

  return `费用最低是 ${cheapest.name}（${cheapest.feeText}），但综合距离和可信度，更推荐 ${best.name}。`;
}

module.exports = {
  INITIAL_CONFIDENCE,
  RECOMMENDATION_PAGE_SIZE,
  UNKNOWN_PRICE_TEXT,
  REPORTED_TAG_TEXT,
  buildRecommendationSummary,
  paginateRecommendations,
  recommendParkingLots,
  sortRecommendationsByMode
};
