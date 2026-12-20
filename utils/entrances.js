// 停车场出入口：服务端和小程序共用。
// 停车场本身的坐标是「中心点」，用于搜索兜底；出入口是开车真正要去的点。
const { calculateDistanceMeters } = require("./geo");

const ENTRANCE_KINDS = ["entrance", "exit", "both"];
const ENTRANCE_KIND_LABELS = {
  entrance: "入口",
  exit: "出口",
  both: "出入口"
};
const ENTRANCE_KIND_SHORT = {
  entrance: "入",
  exit: "出",
  both: "出入"
};
const MAX_ENTRANCES = 8;
const MAX_ENTRANCE_NAME_LENGTH = 20;
const MAX_ENTRANCE_NOTE_LENGTH = 40;
// 出入口离停车场中心点的最大距离。再远基本是选点选错了，会让停车场出现在错误的搜索结果里。
const MAX_ENTRANCE_DISTANCE_METERS = 1000;

function toCoordinate(value, min, max) {
  if (value === null || value === undefined || `${value}`.trim() === "") return null;
  const number = Number(value);
  return Number.isFinite(number) && number >= min && number <= max ? number : null;
}

function cleanText(value, maxLength) {
  return typeof value === "string" ? value.trim().slice(0, maxLength) : "";
}

function normalizeEntrance(raw) {
  if (!raw || typeof raw !== "object") return null;
  const latitude = toCoordinate(raw.latitude, -90, 90);
  const longitude = toCoordinate(raw.longitude, -180, 180);
  if (latitude === null || longitude === null) return null;
  const kind = ENTRANCE_KINDS.includes(raw.kind) ? raw.kind : "both";
  return {
    kind,
    name: cleanText(raw.name, MAX_ENTRANCE_NAME_LENGTH),
    latitude,
    longitude,
    note: cleanText(raw.note, MAX_ENTRANCE_NOTE_LENGTH)
  };
}

// 接受数组或 JSON 字符串；丢掉坐标无效的项，最多保留 MAX_ENTRANCES 个。
function normalizeEntrances(value) {
  let list = value;
  if (typeof list === "string") {
    try {
      list = JSON.parse(list);
    } catch (error) {
      return [];
    }
  }
  if (!Array.isArray(list)) return [];
  return list.map(normalizeEntrance).filter(Boolean).slice(0, MAX_ENTRANCES);
}

function entranceLabel(entrance, index) {
  const kindLabel = ENTRANCE_KIND_LABELS[entrance.kind] || ENTRANCE_KIND_LABELS.both;
  if (entrance.name) return entrance.name;
  return typeof index === "number" ? `${kindLabel}${index + 1}` : kindLabel;
}

function isDrivableEntrance(entrance) {
  return entrance.kind === "entrance" || entrance.kind === "both";
}

// 开车导航的目标：能进车的口（入口/出入口）。没有的话返回空数组，由调用方回退到中心点。
function getDrivableEntrances(lot) {
  const entrances = normalizeEntrances(lot && lot.entrances);
  return entrances
    .map((entrance, index) => ({ ...entrance, index, label: entranceLabel(entrance, index) }))
    .filter(isDrivableEntrance);
}

// 离中心点太远的出入口：[{ index, label, distanceMeters }]。中心点无效时不判断。
function findFarEntrances(center, entrances) {
  return normalizeEntrances(entrances)
    .map((entrance, index) => ({
      index,
      label: entranceLabel(entrance, index),
      distanceMeters: calculateDistanceMeters(center, entrance)
    }))
    .filter((item) => item.distanceMeters != null && item.distanceMeters > MAX_ENTRANCE_DISTANCE_METERS);
}

// 停车场所有可用来算距离的点：中心点 + 全部出入口。
function getAccessPoints(lot) {
  const points = [];
  const location = lot && lot.location;
  if (location && toCoordinate(location.latitude, -90, 90) !== null
    && toCoordinate(location.longitude, -180, 180) !== null) {
    points.push({ latitude: Number(location.latitude), longitude: Number(location.longitude) });
  }
  normalizeEntrances(lot && lot.entrances).forEach((entrance) => {
    points.push({ latitude: entrance.latitude, longitude: entrance.longitude });
  });
  return points;
}

// 地图上的出入口标记。小程序 map 的 marker 格式；id 从 startId 起连续编号。
// options.recommendedIndex：推荐开进去的口，标「荐」并放在最上层。
function buildEntranceMarkers(lot, startId, options) {
  const recommendedIndex = options && Number.isInteger(options.recommendedIndex) ? options.recommendedIndex : null;
  return normalizeEntrances(lot && lot.entrances).map((entrance, index) => {
    const recommended = index === recommendedIndex;
    const text = entrance.name
      ? `${ENTRANCE_KIND_SHORT[entrance.kind]}·${entrance.name}`
      : ENTRANCE_KIND_LABELS[entrance.kind];
    return {
      id: startId + index,
      latitude: entrance.latitude,
      longitude: entrance.longitude,
      title: entranceLabel(entrance, index),
      width: recommended ? 18 : 14,
      height: recommended ? 24 : 18,
      zIndex: recommended ? 98 : 97,
      callout: {
        content: recommended ? `荐·${text}` : text,
        color: "#ffffff",
        bgColor: recommended ? "#1a7f64" : (entrance.kind === "exit" ? "#9b4e34" : "#2f6fb2"),
        fontSize: 11,
        padding: 4,
        borderRadius: 8,
        display: "ALWAYS"
      },
      entranceIndex: index
    };
  });
}

module.exports = {
  buildEntranceMarkers,
  ENTRANCE_KINDS,
  ENTRANCE_KIND_LABELS,
  ENTRANCE_KIND_SHORT,
  MAX_ENTRANCES,
  MAX_ENTRANCE_DISTANCE_METERS,
  entranceLabel,
  findFarEntrances,
  getAccessPoints,
  getDrivableEntrances,
  isDrivableEntrance,
  normalizeEntrance,
  normalizeEntrances
};
