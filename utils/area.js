// 停车场范围（多边形）：服务端和小程序共用。
// 停车场往往是一片区域（比如整个小区），范围用顶点数组表示：[{ latitude, longitude }, ...]，
// 至少 3 个点，首尾不重复（地图会自动闭合）。空数组表示没圈范围。
const { calculateDistanceMeters, isValidCoordinate } = require("./geo");

const MIN_AREA_POINTS = 3;
const MAX_AREA_POINTS = 30;
// 顶点离停车场位置（中心点）的最大距离，与出入口一致；再远基本是点错了。
const MAX_AREA_DISTANCE_METERS = 1000;
// 地图聚焦到某个停车场时，范围太小（或只有一个点）就补一个最小视野，避免缩放到最大。
const MIN_FOCUS_SPAN_METERS = 160;
const METERS_PER_DEGREE_LATITUDE = 111320;

function toCoordinate(value, min, max) {
  if (value === null || value === undefined || `${value}`.trim() === "") return null;
  const number = Number(value);
  return Number.isFinite(number) && number >= min && number <= max ? number : null;
}

function toPoint(raw) {
  if (!raw || typeof raw !== "object") return null;
  const latitude = toCoordinate(raw.latitude, -90, 90);
  const longitude = toCoordinate(raw.longitude, -180, 180);
  if (latitude === null || longitude === null) return null;
  return {
    latitude: Math.round(latitude * 1e6) / 1e6,
    longitude: Math.round(longitude * 1e6) / 1e6
  };
}

function samePoint(a, b) {
  return a.latitude === b.latitude && a.longitude === b.longitude;
}

// 接受数组或 JSON 字符串；丢掉无效点、相邻重复点和首尾重复的闭合点。不足 3 个点返回 []。
function normalizeArea(value) {
  let list = value;
  if (typeof list === "string") {
    try {
      list = JSON.parse(list);
    } catch (error) {
      return [];
    }
  }
  if (!Array.isArray(list)) return [];

  const points = [];
  list.forEach((raw) => {
    const point = toPoint(raw);
    if (point && !(points.length && samePoint(points[points.length - 1], point))) {
      points.push(point);
    }
  });
  if (points.length > 1 && samePoint(points[0], points[points.length - 1])) {
    points.pop();
  }
  return points.length >= MIN_AREA_POINTS ? points.slice(0, MAX_AREA_POINTS) : [];
}

// 以第一个点为原点，把经纬度投影成平面米坐标（停车场范围很小，等距投影足够准）。
function projectPoints(points) {
  if (!points.length) return [];
  const origin = points[0];
  const metersPerDegreeLongitude = METERS_PER_DEGREE_LATITUDE * Math.cos(origin.latitude * Math.PI / 180);
  return points.map((point) => ({
    x: (point.longitude - origin.longitude) * metersPerDegreeLongitude,
    y: (point.latitude - origin.latitude) * METERS_PER_DEGREE_LATITUDE
  }));
}

function areaSquareMeters(area) {
  const points = projectPoints(normalizeArea(area));
  if (points.length < MIN_AREA_POINTS) return 0;
  let sum = 0;
  points.forEach((point, index) => {
    const next = points[(index + 1) % points.length];
    sum += point.x * next.y - next.x * point.y;
  });
  return Math.abs(sum) / 2;
}

function cross(o, a, b) {
  return (a.x - o.x) * (b.y - o.y) - (a.y - o.y) * (b.x - o.x);
}

function segmentsCross(p1, p2, p3, p4) {
  const d1 = cross(p3, p4, p1);
  const d2 = cross(p3, p4, p2);
  const d3 = cross(p1, p2, p3);
  const d4 = cross(p1, p2, p4);
  return ((d1 > 0 && d2 < 0) || (d1 < 0 && d2 > 0)) && ((d3 > 0 && d4 < 0) || (d3 < 0 && d4 > 0));
}

// 边是否交叉（点的顺序不对时会画成「8」字形）。
function isSelfIntersecting(area) {
  const points = projectPoints(Array.isArray(area) ? area.map(toPoint).filter(Boolean) : []);
  const count = points.length;
  if (count < 4) return false;
  for (let i = 0; i < count; i += 1) {
    for (let j = i + 1; j < count; j += 1) {
      const adjacent = j === i + 1 || (i === 0 && j === count - 1);
      if (!adjacent && segmentsCross(points[i], points[(i + 1) % count], points[j], points[(j + 1) % count])) {
        return true;
      }
    }
  }
  return false;
}

function findFarAreaPoints(center, area) {
  return normalizeArea(area)
    .map((point, index) => ({ index, distanceMeters: calculateDistanceMeters(center, point) }))
    .filter((item) => item.distanceMeters != null && item.distanceMeters > MAX_AREA_DISTANCE_METERS);
}

// 校验范围；没问题返回 ""。center 是停车场位置。
function validateArea(center, area) {
  const raw = Array.isArray(area) ? area.map(toPoint).filter(Boolean) : [];
  if (!raw.length) return "";
  const points = normalizeArea(raw);
  if (points.length < MIN_AREA_POINTS) return `停车场范围至少需要 ${MIN_AREA_POINTS} 个点`;
  if (raw.length > MAX_AREA_POINTS) return `停车场范围最多 ${MAX_AREA_POINTS} 个点`;
  if (isSelfIntersecting(points)) return "停车场范围的边有交叉，请按顺序沿边界点";
  if (isValidCoordinate(center) && findFarAreaPoints(center, points).length) {
    return `停车场范围离停车场位置超过 ${MAX_AREA_DISTANCE_METERS / 1000} 公里，请检查`;
  }
  return "";
}

function formatAreaSize(squareMeters) {
  const value = Number(squareMeters) || 0;
  if (value >= 10000) return `约 ${(value / 10000).toFixed(1)} 万平方米`;
  return `约 ${Math.max(1, Math.round(value / 10) * 10)} 平方米`;
}

// 小程序 map 组件的 polygons 项。
function buildAreaPolygon(area, options) {
  const points = normalizeArea(area);
  if (!points.length) return null;
  const style = options || {};
  return {
    points,
    strokeWidth: style.strokeWidth || 2,
    strokeColor: style.strokeColor || "#1a7f64",
    fillColor: style.fillColor || "#1a7f6426",
    zIndex: style.zIndex || 1
  };
}

// 聚焦某个停车场时要放进视野的点：中心点 + 范围顶点 + 出入口。范围太小时在中心点周围补一圈。
function buildFocusPoints(lot, entrances) {
  const points = [];
  const location = lot && lot.location;
  if (isValidCoordinate(location)) {
    points.push({ latitude: Number(location.latitude), longitude: Number(location.longitude) });
  }
  normalizeArea(lot && lot.area).forEach((point) => points.push(point));
  (Array.isArray(entrances) ? entrances : []).forEach((entrance) => {
    if (isValidCoordinate(entrance)) {
      points.push({ latitude: Number(entrance.latitude), longitude: Number(entrance.longitude) });
    }
  });
  if (!points.length) return [];

  const latitudes = points.map((point) => point.latitude);
  const longitudes = points.map((point) => point.longitude);
  const centerLatitude = (Math.min(...latitudes) + Math.max(...latitudes)) / 2;
  const centerLongitude = (Math.min(...longitudes) + Math.max(...longitudes)) / 2;
  const spanMeters = calculateDistanceMeters(
    { latitude: Math.min(...latitudes), longitude: Math.min(...longitudes) },
    { latitude: Math.max(...latitudes), longitude: Math.max(...longitudes) }
  ) || 0;

  if (spanMeters < MIN_FOCUS_SPAN_METERS) {
    const half = MIN_FOCUS_SPAN_METERS / 2;
    const latitudeDelta = half / METERS_PER_DEGREE_LATITUDE;
    const longitudeDelta = half / (METERS_PER_DEGREE_LATITUDE * Math.cos(centerLatitude * Math.PI / 180));
    points.push(
      { latitude: centerLatitude + latitudeDelta, longitude: centerLongitude + longitudeDelta },
      { latitude: centerLatitude - latitudeDelta, longitude: centerLongitude - longitudeDelta }
    );
  }
  return points;
}

module.exports = {
  MAX_AREA_DISTANCE_METERS,
  MAX_AREA_POINTS,
  MIN_AREA_POINTS,
  areaSquareMeters,
  buildAreaPolygon,
  buildFocusPoints,
  findFarAreaPoints,
  formatAreaSize,
  isSelfIntersecting,
  normalizeArea,
  validateArea
};
