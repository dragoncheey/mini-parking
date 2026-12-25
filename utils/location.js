const { getDrivableEntrances } = require("./entrances");
const { calculateDistanceMeters, formatDistance, isValidCoordinate } = require("./geo");
const { rankDrivableEntrances } = require("./routes");

// 导航菜单最多列 5 个出入口；更多时在详情页「怎么进」里逐个导航。
const MAX_NAVIGATION_ENTRANCES = 5;
const MAX_COPIED_ENTRANCES = 5;

function estimateWalkingMinutes(distanceMeters, extraMinutes) {
  const distance = Number.isFinite(Number(distanceMeters)) ? Number(distanceMeters) : 0;
  const penalty = Number.isFinite(Number(extraMinutes)) ? Number(extraMinutes) : 0;
  return Math.max(1, Math.ceil(distance / 80 + penalty));
}

// 导航菜单的各项文字。有能进车的出入口时每个口一项，否则只有停车场中心点一项。
// 有距离数据时按「开到口 + 走到 options.destination」排序，第一个标为推荐。
// 「微信位置页」是 golden.json 里沿用的旧名，iOS 测试会映射成「导航到停车场」。
function buildNavigationLabels(lot, options) {
  const destination = options && options.destination;
  const ranked = rankDrivableEntrances(lot, destination);
  const showRecommended = ranked.length > 1 && ranked[0].cost != null;
  const labels = ranked.slice(0, MAX_NAVIGATION_ENTRANCES).map((entrance, position) => (
    `导航到${entrance.label}${showRecommended && position === 0 ? "（推荐）" : ""}`
  ));
  return [...(labels.length ? labels : ["微信位置页"]), "复制坐标"];
}

function buildCopiedLocationText(lot) {
  const entranceLines = getDrivableEntrances(lot)
    .slice(0, MAX_COPIED_ENTRANCES)
    .map((entrance) => `${entrance.label}：${entrance.latitude},${entrance.longitude}`);
  return [
    lot.name,
    lot.address,
    `${entranceLines.length ? "停车场" : ""}坐标：${lot.location.latitude},${lot.location.longitude}`,
    ...entranceLines
  ].filter(Boolean).join("\n");
}

module.exports = {
  MAX_NAVIGATION_ENTRANCES,
  buildCopiedLocationText,
  buildNavigationLabels,
  calculateDistanceMeters,
  estimateWalkingMinutes,
  formatDistance,
  isValidCoordinate
};
