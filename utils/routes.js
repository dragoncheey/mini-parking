// 路线距离：服务端使用，也是 iOS ParkingCore 的参考实现。
//
// 停车场的「距离」不按地图直线算：
// - 步行：目的地 ↔ 停车场出入口的步行路线距离（没标出入口时用停车场中心点）。
// - 驾车：用户当前位置 → 能进车的入口的驾车路线距离。
// 路线由服务端调用地图路线服务后附在停车场数据上（lot.routes）；
// 服务未配置或请求失败时才退回直线距离，并明确标为「直线」。
const { calculateDistanceMeters, formatDistance, isValidCoordinate } = require("./geo");
const { getDrivableEntrances, normalizeEntrances } = require("./entrances");

// 中心点在 entranceIndex 里记为 -1，出入口用它在 lot.entrances 里的下标。
const CENTER_INDEX = -1;
const WALKING_METERS_PER_MINUTE = 80;
const ROUTE_SOURCE = "route";
const STRAIGHT_SOURCE = "straight";

function centerTarget(lot) {
  const location = lot && lot.location;
  if (!isValidCoordinate(location)) return null;
  return {
    entranceIndex: CENTER_INDEX,
    latitude: Number(location.latitude),
    longitude: Number(location.longitude)
  };
}

// 步行目标：停车场全部出入口（车行出口通常也能走人）；没标出入口时用中心点。
function getWalkingTargets(lot) {
  const entrances = normalizeEntrances(lot && lot.entrances);
  if (entrances.length) {
    return entrances.map((entrance, index) => ({
      entranceIndex: index,
      latitude: entrance.latitude,
      longitude: entrance.longitude
    }));
  }
  const center = centerTarget(lot);
  return center ? [center] : [];
}

// 驾车目标：能进车的口（入口/出入口）；一个都没有时用中心点。
function getDrivingTargets(lot) {
  const drivable = getDrivableEntrances(lot);
  if (drivable.length) {
    return drivable.map((entrance) => ({
      entranceIndex: entrance.index,
      latitude: entrance.latitude,
      longitude: entrance.longitude
    }));
  }
  const center = centerTarget(lot);
  return center ? [center] : [];
}

function toNonNegativeNumber(value) {
  if (value === null || value === undefined || value === "") return null;
  const number = Number(value);
  return Number.isFinite(number) && number >= 0 ? number : null;
}

function normalizeLegs(list) {
  if (!Array.isArray(list)) return [];
  return list.map((leg) => {
    if (!leg || typeof leg !== "object") return null;
    const entranceIndex = Number(leg.entranceIndex);
    const meters = toNonNegativeNumber(leg.meters);
    if (!Number.isInteger(entranceIndex) || entranceIndex < CENTER_INDEX || meters === null) return null;
    return {
      entranceIndex,
      meters: Math.round(meters),
      seconds: toNonNegativeNumber(leg.seconds)
    };
  }).filter(Boolean);
}

// 服务端附加的路线数据：{ provider, walking: [{ entranceIndex, meters, seconds }], driving: [...] }
function normalizeRoutes(value) {
  if (!value || typeof value !== "object") return null;
  const walking = normalizeLegs(value.walking);
  const driving = normalizeLegs(value.driving);
  if (!walking.length && !driving.length) return null;
  return {
    provider: typeof value.provider === "string" ? value.provider : "",
    walking,
    driving
  };
}

function walkingSecondsFromMeters(meters) {
  return (meters / WALKING_METERS_PER_MINUTE) * 60;
}

function findLeg(legs, entranceIndex) {
  return legs.find((leg) => leg.entranceIndex === entranceIndex) || null;
}

// 每个步行目标到目的地的距离：有路线用路线，没有时用直线兜底（source 标明是哪种）。
function buildWalkingLegs(lot, destination, routes) {
  const routeLegs = routes ? routes.walking : [];
  return getWalkingTargets(lot).map((target) => {
    const routeLeg = findLeg(routeLegs, target.entranceIndex);
    if (routeLeg) {
      return {
        entranceIndex: target.entranceIndex,
        meters: routeLeg.meters,
        seconds: routeLeg.seconds != null ? routeLeg.seconds : walkingSecondsFromMeters(routeLeg.meters),
        source: ROUTE_SOURCE
      };
    }
    const meters = calculateDistanceMeters(destination, target);
    if (meters == null) return null;
    return {
      entranceIndex: target.entranceIndex,
      meters,
      seconds: walkingSecondsFromMeters(meters),
      source: STRAIGHT_SOURCE
    };
  }).filter(Boolean);
}

function pickMin(list, getValue) {
  return list.reduce((best, item) => (best === null || getValue(item) < getValue(best) ? item : best), null);
}

// 开车该去哪个口：按「开到这个口 + 从这个口走到目的地」的耗时排序。
// 驾车耗时只有所有口都有数据时才参与比较，否则只比步行，避免拿缺数据的口去比。
function rankEntrancesWithLegs(lot, routes, walkingLegs) {
  const drivable = getDrivableEntrances(lot);
  const driveLegs = drivable.map((entrance) => (routes ? findLeg(routes.driving, entrance.index) : null));
  const useDriving = drivable.length > 0 && driveLegs.every((leg) => leg && leg.seconds != null);

  return drivable
    .map((entrance, order) => {
      const walk = findLeg(walkingLegs, entrance.index);
      const drive = driveLegs[order];
      let cost = walk ? walk.seconds : null;
      if (useDriving) cost = (cost || 0) + drive.seconds;
      return { ...entrance, walk, drive, cost, order };
    })
    .sort((a, b) => {
      if (a.cost == null && b.cost == null) return a.order - b.order;
      if (a.cost == null) return 1;
      if (b.cost == null) return -1;
      return a.cost - b.cost || a.order - b.order;
    });
}

function rankDrivableEntrances(lot, destination) {
  const routes = normalizeRoutes(lot && lot.routes);
  return rankEntrancesWithLegs(lot, routes, buildWalkingLegs(lot, destination, routes));
}

function summarizeLotRoutes(lot, destination) {
  const routes = normalizeRoutes(lot && lot.routes);
  const walkingLegs = buildWalkingLegs(lot, destination, routes);
  // 只要有一条真实步行路线，就只在路线里挑：直线一定偏短，混着比会选错口。
  const routeWalkingLegs = walkingLegs.filter((leg) => leg.source === ROUTE_SOURCE);
  const walking = pickMin(routeWalkingLegs.length ? routeWalkingLegs : walkingLegs, (leg) => leg.meters);

  const rankedEntrances = rankEntrancesWithLegs(lot, routes, walkingLegs);
  const recommendedEntrance = rankedEntrances.length > 1 && rankedEntrances[0].cost != null
    ? rankedEntrances[0]
    : null;

  const drivingLegs = routes ? routes.driving : [];
  const allDrivingTimed = drivingLegs.length > 0 && drivingLegs.every((leg) => leg.seconds != null);
  const driving = (rankedEntrances[0] && rankedEntrances[0].drive)
    || pickMin(drivingLegs, (leg) => (allDrivingTimed ? leg.seconds : leg.meters));

  return {
    walking,
    walkingLegs,
    driving,
    drivingLegs,
    rankedEntrances,
    recommendedEntrance
  };
}

function minutesFromSeconds(seconds) {
  return Math.max(1, Math.ceil(Number(seconds) / 60));
}

function formatDrivingText(leg) {
  if (!leg) return "";
  const parts = [`驾车 ${formatDistance(leg.meters)}`];
  if (leg.seconds != null) parts.push(`${minutesFromSeconds(leg.seconds)}分钟`);
  return parts.join(" · ");
}

function formatWalkingLegText(leg) {
  if (!leg) return "";
  return leg.source === ROUTE_SOURCE
    ? `步行 ${formatDistance(leg.meters)}`
    : `直线 ${formatDistance(leg.meters)}`;
}

module.exports = {
  CENTER_INDEX,
  ROUTE_SOURCE,
  STRAIGHT_SOURCE,
  WALKING_METERS_PER_MINUTE,
  formatDrivingText,
  formatWalkingLegText,
  getDrivingTargets,
  getWalkingTargets,
  minutesFromSeconds,
  normalizeRoutes,
  rankDrivableEntrances,
  summarizeLotRoutes
};
