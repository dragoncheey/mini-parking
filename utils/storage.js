// 停车场数据归一化：把接口返回（或数据库行）整理成统一结构。
// iOS 端对应 ParkingCore 的 Models.swift，由 golden.json 逐项比对。
const { normalizeEntrances } = require("./entrances");
const { normalizeRoutes } = require("./routes");
const { normalizeArea } = require("./area");

const APP_AVAILABILITY_MAP = {
  plenty: "high",
  few: "medium",
  full: "low",
  high: "high",
  medium: "medium",
  low: "low",
  unknown: "unknown"
};

function normalizeEvidencePhotos(photos) {
  return (Array.isArray(photos) ? photos : []).map((photo) => {
    if (typeof photo === "string") {
      return { path: photo, uploadedUrl: photo, uploaded: true };
    }
    return photo;
  });
}

function normalizeParkingLot(lot) {
  const source = lot || {};
  const confidence = Number.isFinite(Number(source.confidence))
    ? Number(source.confidence)
    : (Number.isFinite(Number(source.credibility)) ? Number(source.credibility) : 50);
  const latitude = (source.location && source.location.latitude != null)
    ? source.location.latitude
    : source.latitude;
  const longitude = (source.location && source.location.longitude != null)
    ? source.location.longitude
    : source.longitude;
  const access = source.access || {};
  const evidence = source.evidence || {};
  const evidencePhotos = normalizeEvidencePhotos(evidence.photos || source.evidence_photos);
  const upvotes = Number(source.upvotes != null ? source.upvotes : source.voteStats && source.voteStats.up) || 0;
  const downvotes = Number(source.downvotes != null ? source.downvotes : source.voteStats && source.voteStats.down) || 0;
  const ownerId = source.ownerId || source.owner_openid || (source.owner && source.owner.id) || "";
  const ownerName = source.owner_nickname || (source.owner && source.owner.nickname) || (source.source === "user" ? "用户分享" : "官方数据");

  return {
    ...source,
    updatedAt: source.updatedAt || source.updated_at || source.created_at || "",
    confidence,
    rawConfidence: Number.isFinite(Number(source.rawConfidence)) ? Number(source.rawConfidence) : confidence,
    availability: APP_AVAILABILITY_MAP[source.availability] || "unknown",
    distanceHintMeters: source.distanceHintMeters || source.distance,
    location: {
      latitude,
      longitude
    },
    entrances: normalizeEntrances(source.entrances),
    routes: normalizeRoutes(source.routes),
    area: normalizeArea(source.area),
    access: {
      entrance: access.entrance || source.entrance_tip || "入口待补充",
      walkingPenaltyMinutes: access.walkingPenaltyMinutes || source.walk_extra_minutes || 0,
      tags: Array.isArray(access.tags) ? access.tags : []
    },
    evidence: {
      ...evidence,
      photos: evidencePhotos,
      recognitionStatus: evidence.recognitionStatus || (evidencePhotos.length ? "已上传现场图片" : "无照片证据"),
      recognitionWarnings: Array.isArray(evidence.recognitionWarnings) ? evidence.recognitionWarnings : []
    },
    ownerId,
    owner: source.owner || {
      id: ownerId,
      nickname: ownerName,
      avatarUrl: source.owner_avatar || "",
      avatarText: ownerName ? ownerName.slice(0, 1) : "用",
      avatarColor: source.source === "user" ? "#166a5b" : "#5d6f7d"
    },
    voteStats: {
      up: upvotes,
      down: downvotes,
      total: upvotes + downvotes,
      score: upvotes - downvotes,
      currentUserVote: ""
    }
  };
}

module.exports = {
  normalizeParkingLot
};
