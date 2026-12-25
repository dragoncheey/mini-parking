const {
  MAX_ENTRANCE_DISTANCE_METERS,
  findFarEntrances,
  normalizeEntrances
} = require("../utils/entrances");
const { normalizeArea, validateArea } = require("../utils/area");
const { createClient } = require("@supabase/supabase-js");
const crypto = require("crypto");
const path = require("path");

// ---------------------------------------------------------------------------
// Supabase client singleton
// ---------------------------------------------------------------------------

let _supabase = null;
let _storageBucketReady = null;

const DEFAULT_STORAGE_BUCKET = "parking-evidence";

function getSupabase() {
  if (!_supabase) {
    const url = process.env.SUPABASE_URL;
    const key = process.env.SUPABASE_SERVICE_KEY;

    if (!url || !key) {
      throw new Error(
        "SUPABASE_URL and SUPABASE_SERVICE_KEY environment variables are required"
      );
    }

    _supabase = createClient(url, key, {
      auth: { persistSession: false }
    });
  }
  return _supabase;
}

function getStorageBucketName() {
  return process.env.SUPABASE_STORAGE_BUCKET || DEFAULT_STORAGE_BUCKET;
}

function resetSupabaseForTests(client) {
  _supabase = client || null;
  _storageBucketReady = null;
}

async function ensureStorageBucket() {
  if (_storageBucketReady) return _storageBucketReady;

  _storageBucketReady = (async () => {
    const supabase = getSupabase();
    const bucketName = getStorageBucketName();
    const { data: buckets, error: listError } = await supabase.storage.listBuckets();
    if (listError) {
      throw new Error(`list storage buckets failed: ${listError.message}`);
    }

    const existing = (buckets || []).find((bucket) => bucket.name === bucketName);
    const bucketOptions = {
      public: true,
      fileSizeLimit: "10MB",
      allowedMimeTypes: ["image/jpeg", "image/png", "image/webp", "image/gif"]
    };
    if (!existing) {
      const { error: createError } = await supabase.storage.createBucket(bucketName, {
        ...bucketOptions
      });
      if (createError) {
        throw new Error(`create storage bucket failed: ${createError.message}`);
      }
    } else if (!existing.public) {
      const { error: updateError } = await supabase.storage.updateBucket(bucketName, {
        ...bucketOptions
      });
      if (updateError) {
        throw new Error(`update storage bucket failed: ${updateError.message}`);
      }
    }

    return bucketName;
  })();

  try {
    return await _storageBucketReady;
  } catch (error) {
    _storageBucketReady = null;
    throw error;
  }
}

function safeStorageExtension(filename, mediaType) {
  const fromName = path.extname(String(filename || "")).toLowerCase();
  if ([".jpg", ".jpeg", ".png", ".webp", ".gif"].includes(fromName)) {
    return fromName === ".jpeg" ? ".jpg" : fromName;
  }

  const type = String(mediaType || "").toLowerCase();
  if (type === "image/png") return ".png";
  if (type === "image/webp") return ".webp";
  if (type === "image/gif") return ".gif";
  return ".jpg";
}

function buildEvidenceObjectPath(filename, mediaType) {
  const now = new Date();
  const year = now.getUTCFullYear();
  const month = `${now.getUTCMonth() + 1}`.padStart(2, "0");
  const random = crypto.randomBytes(8).toString("hex");
  const ext = safeStorageExtension(filename, mediaType);
  return `evidence/${year}/${month}/${Date.now()}-${random}${ext}`;
}

async function uploadEvidencePhoto({ buffer, filename, mediaType }) {
  const bucketName = await ensureStorageBucket();
  const objectPath = buildEvidenceObjectPath(filename, mediaType);
  const contentType = mediaType || "image/jpeg";
  const supabase = getSupabase();
  const { error } = await supabase.storage
    .from(bucketName)
    .upload(objectPath, buffer, {
      contentType,
      upsert: false
    });

  if (error) {
    throw new Error(`upload evidence photo failed: ${error.message}`);
  }

  const { data } = supabase.storage.from(bucketName).getPublicUrl(objectPath);
  return {
    url: data.publicUrl,
    uploadedUrl: data.publicUrl,
    storageBucket: bucketName,
    storagePath: objectPath
  };
}

async function downloadEvidencePhoto(bucketName, objectPath) {
  const supabase = getSupabase();
  const bucket = bucketName || getStorageBucketName();
  const { data, error } = await supabase.storage.from(bucket).download(objectPath);
  if (error) {
    throw new Error(`download evidence photo failed: ${error.message}`);
  }
  const arrayBuffer = await data.arrayBuffer();
  return Buffer.from(arrayBuffer);
}

// ---------------------------------------------------------------------------
// Credibility calculation
// ---------------------------------------------------------------------------

// JSON 序列化时按 key 排序，用来判断收费规则是否真的变了（JSONB 不保证 key 顺序）。
function canonicalJson(value) {
  if (Array.isArray(value)) {
    return `[${value.map(canonicalJson).join(",")}]`;
  }
  if (value && typeof value === "object") {
    return `{${Object.keys(value).sort().map((key) => `${JSON.stringify(key)}:${canonicalJson(value[key])}`).join(",")}}`;
  }
  return JSON.stringify(value === undefined ? null : value);
}

function parseJsonField(value) {
  return typeof value === "string" ? JSON.parse(value) : value;
}

const PARKING_TYPES = ["offstreet", "street", "unknown"];

function normalizeParkingType(value) {
  return PARKING_TYPES.includes(value) ? value : "unknown";
}

function computeCredibility(upvotes, downvotes) {
  const raw = 60 + (upvotes * 3) - (downvotes * 5);
  return Math.max(0, Math.min(100, raw));
}

// ---------------------------------------------------------------------------
// Availability mapping (seed -> DB convention)
// ---------------------------------------------------------------------------

const AVAILABILITY_MAP = {
  high: "plenty",
  medium: "few",
  low: "full",
  plenty: "plenty",
  few: "few",
  full: "full",
  unknown: "unknown"
};

const APP_AVAILABILITY_MAP = {
  plenty: "high",
  few: "medium",
  full: "low",
  high: "high",
  medium: "medium",
  low: "low",
  unknown: "unknown"
};

// ---------------------------------------------------------------------------
// Row normalisation: Supabase returns snake_case columns; keep them as-is
// but ensure JSONB columns are already parsed objects.
// ---------------------------------------------------------------------------

function normalizeEvidencePhotos(value) {
  const photos = Array.isArray(value) ? value : [];
  return photos.map((photo) => {
    if (typeof photo === "string") {
      return {
        path: photo,
        uploadedUrl: photo,
        uploaded: true
      };
    }
    return photo;
  });
}

function normalizeLotRow(row) {
  if (!row) return null;
  const evidencePhotos = normalizeEvidencePhotos(row.evidence_photos);
  const confidence = Number.isFinite(Number(row.credibility)) ? Math.round(Number(row.credibility)) : 60;
  const upvotes = Number(row.upvotes) || 0;
  const downvotes = Number(row.downvotes) || 0;
  const ownerId = row.owner_openid || "";
  const ownerNickname = row.owner_nickname || (row.source === "user" ? "用户分享" : "官方示例");
  const ownerAvatar = row.owner_avatar || "";

  return {
    id: row.id,
    name: row.name,
    address: row.address || "",
    source: row.source || "user",
    updatedAt: row.updated_at || row.created_at || "",
    createdAt: row.created_at || "",
    confidence,
    rawConfidence: confidence,
    availability: APP_AVAILABILITY_MAP[row.availability] || "unknown",
    parkingType: normalizeParkingType(row.parking_type),
    distanceHintMeters: Number.isFinite(Number(row.distance)) ? Math.round(Number(row.distance)) : undefined,
    location: {
      latitude: row.latitude,
      longitude: row.longitude
    },
    entrances: normalizeEntrances(row.entrances),
    area: normalizeArea(row.area),
    access: {
      entrance: row.entrance_tip || "入口待补充",
      walkingPenaltyMinutes: row.walk_extra_minutes || 0,
      tags: []
    },
    pricing: row.pricing || {},
    evidence: {
      photos: evidencePhotos,
      recognitionStatus: evidencePhotos.length ? "已上传现场图片" : "无照片证据",
      recognitionWarnings: []
    },
    ownerId,
    owner: {
      id: ownerId,
      nickname: ownerNickname,
      avatarUrl: ownerAvatar,
      avatarText: ownerNickname ? ownerNickname.slice(0, 1) : "用",
      avatarColor: row.source === "user" ? "#166a5b" : "#5d6f7d"
    },
    openReports: Number(row.open_reports) || 0,
    voteStats: {
      up: upvotes,
      down: downvotes,
      total: upvotes + downvotes,
      score: upvotes - downvotes,
      currentUserVote: ""
    }
  };
}

function getLotOwnerOpenid(row) {
  return row ? row.owner_openid || row.ownerId || "" : "";
}

// ---------------------------------------------------------------------------
// initDB – no-op for Supabase (tables created via migration.sql)
// ---------------------------------------------------------------------------

function initDB() {
  // Kept for API compatibility; Supabase tables are created via migration.sql
  return getSupabase();
}

// ---------------------------------------------------------------------------
// Users
// ---------------------------------------------------------------------------

async function findOrCreateUser(openid) {
  const supabase = getSupabase();

  // Try to find existing user
  const { data: existing, error: selectError } = await supabase
    .from("users")
    .select("*")
    .eq("openid", openid)
    .maybeSingle();

  if (selectError) {
    throw new Error(`findOrCreateUser select failed: ${selectError.message}`);
  }
  if (existing) return existing;

  // Insert new user
  const { data: created, error: insertError } = await supabase
    .from("users")
    .insert({ openid, nickname: "", avatar_url: "" })
    .select()
    .single();

  if (insertError) {
    // Race condition: another request may have inserted the same openid
    if (insertError.code === "23505") {
      const { data: retry, error: retryError } = await supabase
        .from("users")
        .select("*")
        .eq("openid", openid)
        .single();
      if (retryError) throw new Error(`findOrCreateUser retry failed: ${retryError.message}`);
      return retry;
    }
    throw new Error(`findOrCreateUser insert failed: ${insertError.message}`);
  }

  return created;
}

async function updateUserProfile(openid, { nickname, avatarUrl }) {
  const supabase = getSupabase();

  const updates = {};
  if (nickname !== undefined) updates.nickname = nickname;
  if (avatarUrl !== undefined) updates.avatar_url = avatarUrl;

  if (Object.keys(updates).length === 0) {
    const { data, error } = await supabase
      .from("users")
      .select("*")
      .eq("openid", openid)
      .single();
    if (error) throw new Error(`updateUserProfile select failed: ${error.message}`);
    return data;
  }

  const { data, error } = await supabase
    .from("users")
    .update(updates)
    .eq("openid", openid)
    .select()
    .single();

  if (error) throw new Error(`updateUserProfile failed: ${error.message}`);
  return data;
}

// ---------------------------------------------------------------------------
// Parking Lots
// ---------------------------------------------------------------------------

// 停车场上保存的是上报时的昵称/头像快照；用户改资料后同步更新。
async function syncOwnerProfile(openid, { nickname, avatarUrl }) {
  const supabase = getSupabase();
  const updates = {};
  if (nickname !== undefined) updates.owner_nickname = nickname || "";
  if (avatarUrl !== undefined) updates.owner_avatar = avatarUrl || "";
  if (!Object.keys(updates).length) return;
  const { error } = await supabase
    .from("parking_lots")
    .update(updates)
    .eq("owner_openid", openid);
  if (error) throw new Error(`syncOwnerProfile failed: ${error.message}`);
}

async function getAllParkingLots({ latitude, longitude, radiusMeters } = {}) {
  const supabase = getSupabase();

  let rows;

  if (latitude != null && longitude != null && radiusMeters != null) {
    // Use the PostGIS-style RPC function for geo filtering
    const { data, error } = await supabase.rpc("nearby_parking_lots", {
      lat: latitude,
      lng: longitude,
      radius_meters: radiusMeters
    });
    if (error) throw new Error(`getAllParkingLots rpc failed: ${error.message}`);
    rows = (data || []).map(normalizeLotRow);
  } else {
    // No geo filter – return all, ordered by credibility
    const { data, error } = await supabase
      .from("parking_lots")
      .select("*")
      .order("credibility", { ascending: false });
    if (error) throw new Error(`getAllParkingLots select failed: ${error.message}`);
    rows = (data || []).map(normalizeLotRow);

    // If lat/lng provided without radius, calculate approximate distance
    if (latitude != null && longitude != null) {
      rows.forEach((lot) => {
        const dLat = lot.location.latitude - latitude;
        const dLng = lot.location.longitude - longitude;
        lot.distanceHintMeters = Math.sqrt(
          Math.pow(dLat * 111320, 2) +
          Math.pow(dLng * 111320 * Math.cos(latitude * Math.PI / 180), 2)
        );
      });
    }
  }

  return rows;
}

// 出入口必须在停车场中心点附近：选点选错（比如选到了几公里外）会让停车场出现在错误的搜索结果里。
function assertEntrancesNearCenter(center, entrances) {
  const far = findFarEntrances(center, entrances);
  if (!far.length) return;
  const error = new Error(
    `entrance too far from parking lot: ${far.map((item) => `${item.label} ${item.distanceMeters}m`).join(", ")}`
      + ` (max ${MAX_ENTRANCE_DISTANCE_METERS}m)`
  );
  error.code = "ENTRANCE_TOO_FAR";
  throw error;
}

// 范围（多边形）：至少 3 个点、边不交叉、顶点在停车场位置 1 公里内。
function assertAreaValid(center, area) {
  const message = validateArea(center, area);
  if (!message) return;
  const error = new Error(`invalid parking area: ${message}`);
  error.code = "AREA_INVALID";
  throw error;
}

async function createParkingLot(lotData) {
  const supabase = getSupabase();

  // Ensure owner user exists
  await findOrCreateUser(lotData.owner_openid);

  const pricing = typeof lotData.pricing === "string"
    ? JSON.parse(lotData.pricing)
    : (lotData.pricing || {});

  const evidencePhotos = typeof lotData.evidence_photos === "string"
    ? JSON.parse(lotData.evidence_photos)
    : (lotData.evidence_photos || []);

  const row = {
    id: lotData.id,
    name: lotData.name,
    address: lotData.address || "",
    latitude: lotData.latitude,
    longitude: lotData.longitude,
    entrance_tip: lotData.entrance_tip || "",
    availability: AVAILABILITY_MAP[lotData.availability] || lotData.availability || "unknown",
    parking_type: normalizeParkingType(lotData.parking_type),
    walk_extra_minutes: lotData.walk_extra_minutes || 0,
    pricing,
    evidence_photos: evidencePhotos,
    owner_openid: lotData.owner_openid,
    owner_nickname: lotData.owner_nickname || "",
    owner_avatar: lotData.owner_avatar || "",
    source: lotData.source || "user"
  };

  // 没填出入口时不写这一列，迁移执行前的老库也能正常新建。
  const entrances = normalizeEntrances(lotData.entrances);
  if (entrances.length) {
    assertEntrancesNearCenter({ latitude: row.latitude, longitude: row.longitude }, entrances);
    row.entrances = entrances;
  }

  // 同上：没圈范围时不写 area 列。
  const area = normalizeArea(lotData.area);
  if (area.length) {
    assertAreaValid({ latitude: row.latitude, longitude: row.longitude }, area);
    row.area = area;
  }

  const { data, error } = await supabase
    .from("parking_lots")
    .insert(row)
    .select()
    .single();

  if (error) throw new Error(`createParkingLot failed: ${error.message}`);
  return normalizeLotRow(data);
}

async function updateParkingLot(id, ownerOpenid, lotData) {
  const supabase = getSupabase();

  // Verify ownership
  const { data: existing, error: selectError } = await supabase
    .from("parking_lots")
    .select("*")
    .eq("id", id)
    .maybeSingle();

  if (selectError) throw new Error(`updateParkingLot select failed: ${selectError.message}`);
  if (!existing) return null;
  if (getLotOwnerOpenid(existing) !== ownerOpenid) {
    throw new Error("not authorized: only the owner can update this parking lot");
  }

  const updates = {};

  // source 不允许用户修改，避免把自己的数据伪装成官方示例。
  const allowedFields = [
    "name", "address", "latitude", "longitude", "entrance_tip",
    "availability", "walk_extra_minutes"
  ];

  if (lotData.parking_type !== undefined) {
    updates.parking_type = normalizeParkingType(lotData.parking_type);
  }

  for (const key of allowedFields) {
    if (key === "availability" && lotData[key] !== undefined) {
      updates[key] = AVAILABILITY_MAP[lotData[key]] || lotData[key];
    } else if (lotData[key] !== undefined) {
      updates[key] = lotData[key];
    }
  }

  // 出入口整组替换。老库没有 entrances 列时跳过，避免整次更新失败。
  if (lotData.entrances !== undefined && Object.prototype.hasOwnProperty.call(existing, "entrances")) {
    updates.entrances = normalizeEntrances(lotData.entrances);
  }

  // 范围整组替换。老库没有 area 列时跳过。
  if (lotData.area !== undefined && Object.prototype.hasOwnProperty.call(existing, "area")) {
    updates.area = normalizeArea(lotData.area);
  }

  // 改了中心点、出入口或范围，都要检查它们还在停车场附近。
  const centerChanged = updates.latitude !== undefined || updates.longitude !== undefined;
  const nextCenter = {
    latitude: updates.latitude !== undefined ? updates.latitude : existing.latitude,
    longitude: updates.longitude !== undefined ? updates.longitude : existing.longitude
  };
  if (updates.entrances !== undefined || centerChanged) {
    assertEntrancesNearCenter(nextCenter, updates.entrances !== undefined ? updates.entrances : existing.entrances);
  }
  if (updates.area !== undefined || centerChanged) {
    assertAreaValid(nextCenter, updates.area !== undefined ? updates.area : normalizeArea(existing.area));
  }

  let pricingChanged = false;
  if (lotData.pricing !== undefined) {
    updates.pricing = parseJsonField(lotData.pricing);
    pricingChanged = canonicalJson(updates.pricing) !== canonicalJson(parseJsonField(existing.pricing) || {});
  }

  if (lotData.evidence_photos !== undefined) {
    updates.evidence_photos = typeof lotData.evidence_photos === "string"
      ? JSON.parse(lotData.evidence_photos)
      : lotData.evidence_photos;
  }

  if (Object.keys(updates).length === 0) {
    return normalizeLotRow(existing);
  }

  updates.updated_at = new Date().toISOString();

  // 收费规则变了，旧的点赞/踩评价的是旧价格：清空后让其他用户重新确认。
  if (pricingChanged) {
    const { error: clearVotesError } = await supabase
      .from("votes")
      .delete()
      .eq("lot_id", id);
    if (clearVotesError) throw new Error(`updateParkingLot clear votes failed: ${clearVotesError.message}`);
    updates.upvotes = 0;
    updates.downvotes = 0;
    updates.credibility = computeCredibility(0, 0);
  }

  // 上报人编辑过，就当作已处理了车主反馈。（迁移未执行、没有该列时跳过）
  if (Object.prototype.hasOwnProperty.call(existing, "open_reports")) {
    updates.open_reports = 0;
  }

  const { data, error } = await supabase
    .from("parking_lots")
    .update(updates)
    .eq("id", id)
    .select()
    .single();

  if (error) throw new Error(`updateParkingLot failed: ${error.message}`);

  await resolveOpenReports(id);
  return normalizeLotRow(data);
}

// ---------------------------------------------------------------------------
// Problem reports (车主反馈) and owner delete
// ---------------------------------------------------------------------------

const REPORT_TYPES = ["price_wrong", "closed", "location_wrong", "entrance_wrong", "other"];
const MAX_REPORT_NOTE_LENGTH = 200;

function isMissingReportsTable(error) {
  const message = String((error && error.message) || "");
  return message.includes("lot_reports") && (message.includes("Could not find") || message.includes("does not exist"));
}

async function countOpenReports(lotId) {
  const supabase = getSupabase();
  const { data, error } = await supabase
    .from("lot_reports")
    .select("id")
    .eq("lot_id", lotId)
    .is("resolved_at", null);
  if (error) throw new Error(`countOpenReports failed: ${error.message}`);
  return (data || []).length;
}

async function resolveOpenReports(lotId) {
  const supabase = getSupabase();
  const { error } = await supabase
    .from("lot_reports")
    .update({ resolved_at: new Date().toISOString() })
    .eq("lot_id", lotId)
    .is("resolved_at", null);
  if (error && !isMissingReportsTable(error)) {
    throw new Error(`resolveOpenReports failed: ${error.message}`);
  }
}

// 返回 null 表示停车场不存在。
async function reportParkingLot(userOpenid, lotId, type, note) {
  if (!REPORT_TYPES.includes(type)) {
    throw new Error("invalid report type");
  }
  const supabase = getSupabase();
  const { data: lot, error: lotError } = await supabase
    .from("parking_lots")
    .select("id, owner_openid")
    .eq("id", lotId)
    .maybeSingle();
  if (lotError) throw new Error(`reportParkingLot select lot failed: ${lotError.message}`);
  if (!lot) return null;
  if (getLotOwnerOpenid(lot) === userOpenid) {
    throw new Error("not authorized: owners should edit their own parking lot instead of reporting it");
  }

  await findOrCreateUser(userOpenid);

  // 每个用户对同一停车场只保留一条未处理的反馈（新的覆盖旧的）。
  const { error: deleteError } = await supabase
    .from("lot_reports")
    .delete()
    .eq("lot_id", lotId)
    .eq("user_openid", userOpenid)
    .is("resolved_at", null);
  if (deleteError) throw new Error(`reportParkingLot delete failed: ${deleteError.message}`);

  const { error: insertError } = await supabase
    .from("lot_reports")
    .insert({
      lot_id: lotId,
      user_openid: userOpenid,
      type,
      note: String(note || "").trim().slice(0, MAX_REPORT_NOTE_LENGTH)
    });
  if (insertError) throw new Error(`reportParkingLot insert failed: ${insertError.message}`);

  const openReports = await countOpenReports(lotId);
  const { error: updateError } = await supabase
    .from("parking_lots")
    .update({ open_reports: openReports })
    .eq("id", lotId);
  if (updateError) throw new Error(`reportParkingLot update lot failed: ${updateError.message}`);

  return { openReports };
}

// 详情页展示的未处理反馈摘要。表还没建（迁移没跑）时返回空摘要，不影响详情页。
async function getOpenReportSummary(lotId) {
  const empty = { total: 0, byType: {}, latest: [] };
  const supabase = getSupabase();
  const { data, error } = await supabase
    .from("lot_reports")
    .select("type, note, created_at")
    .eq("lot_id", lotId)
    .is("resolved_at", null);
  if (error) {
    if (isMissingReportsTable(error)) return empty;
    throw new Error(`getOpenReportSummary failed: ${error.message}`);
  }
  const rows = (data || []).slice().sort((a, b) => String(b.created_at).localeCompare(String(a.created_at)));
  const byType = {};
  rows.forEach((row) => {
    byType[row.type] = (byType[row.type] || 0) + 1;
  });
  return {
    total: rows.length,
    byType,
    latest: rows.filter((row) => row.note).slice(0, 3).map((row) => ({
      type: row.type,
      note: row.note,
      createdAt: row.created_at
    }))
  };
}

// 返回 null 表示停车场不存在；不是上报人会抛出 not authorized。
async function deleteParkingLot(id, ownerOpenid) {
  const supabase = getSupabase();
  const { data: existing, error: selectError } = await supabase
    .from("parking_lots")
    .select("id, owner_openid")
    .eq("id", id)
    .maybeSingle();
  if (selectError) throw new Error(`deleteParkingLot select failed: ${selectError.message}`);
  if (!existing) return null;
  if (getLotOwnerOpenid(existing) !== ownerOpenid) {
    throw new Error("not authorized: only the owner can delete this parking lot");
  }

  const { error: votesError } = await supabase.from("votes").delete().eq("lot_id", id);
  if (votesError) throw new Error(`deleteParkingLot votes failed: ${votesError.message}`);

  const { error: reportsError } = await supabase.from("lot_reports").delete().eq("lot_id", id);
  if (reportsError && !isMissingReportsTable(reportsError)) {
    throw new Error(`deleteParkingLot reports failed: ${reportsError.message}`);
  }

  const { error: deleteError } = await supabase.from("parking_lots").delete().eq("id", id);
  if (deleteError) throw new Error(`deleteParkingLot failed: ${deleteError.message}`);
  return true;
}

async function getParkingLotById(id) {
  const supabase = getSupabase();

  const { data, error } = await supabase
    .from("parking_lots")
    .select("*")
    .eq("id", id)
    .maybeSingle();

  if (error) throw new Error(`getParkingLotById failed: ${error.message}`);
  return normalizeLotRow(data);
}

// ---------------------------------------------------------------------------
// Votes
// ---------------------------------------------------------------------------

async function voteParkingLot(userOpenid, lotId, type) {
  const supabase = getSupabase();

  const { data: lot, error: lotError } = await supabase
    .from("parking_lots")
    .select("id, owner_openid")
    .eq("id", lotId)
    .maybeSingle();
  if (lotError) throw new Error(`voteParkingLot select lot failed: ${lotError.message}`);
  if (!lot) return null;
  if (getLotOwnerOpenid(lot) === userOpenid) {
    throw new Error("not authorized: owners cannot vote on their own parking lot");
  }

  // Ensure user exists
  await findOrCreateUser(userOpenid);

  // Delete existing vote for this user+lot, then insert new one
  const { error: deleteError } = await supabase
    .from("votes")
    .delete()
    .eq("user_openid", userOpenid)
    .eq("lot_id", lotId);

  if (deleteError) throw new Error(`voteParkingLot delete failed: ${deleteError.message}`);

  const { error: insertError } = await supabase
    .from("votes")
    .insert({ user_openid: userOpenid, lot_id: lotId, type });

  if (insertError) throw new Error(`voteParkingLot insert failed: ${insertError.message}`);

  return recountLotVotes(lotId);
}

// 按 votes 表重算停车场的赞/踩和可信度。
async function recountLotVotes(lotId) {
  const supabase = getSupabase();
  const { data: upvoteRows, error: upError } = await supabase
    .from("votes")
    .select("id", { count: "exact", head: false })
    .eq("lot_id", lotId)
    .eq("type", "up");

  const { data: downvoteRows, error: downError } = await supabase
    .from("votes")
    .select("id", { count: "exact", head: false })
    .eq("lot_id", lotId)
    .eq("type", "down");

  if (upError) throw new Error(`voteParkingLot count upvotes failed: ${upError.message}`);
  if (downError) throw new Error(`voteParkingLot count downvotes failed: ${downError.message}`);

  const upvotes = upvoteRows ? upvoteRows.length : 0;
  const downvotes = downvoteRows ? downvoteRows.length : 0;
  const credibility = computeCredibility(upvotes, downvotes);

  // Update parking lot with new counts.
  // 不改 updated_at：它代表收费信息最近一次被维护的时间，投票不算。
  const { error: updateError } = await supabase
    .from("parking_lots")
    .update({
      upvotes,
      downvotes,
      credibility
    })
    .eq("id", lotId);

  if (updateError) throw new Error(`voteParkingLot update lot failed: ${updateError.message}`);

  return { upvotes, downvotes, credibility };
}

async function getUserVote(userOpenid, lotId) {
  const supabase = getSupabase();

  const { data, error } = await supabase
    .from("votes")
    .select("*")
    .eq("user_openid", userOpenid)
    .eq("lot_id", lotId)
    .maybeSingle();

  if (error) throw new Error(`getUserVote failed: ${error.message}`);
  return data;
}

// ---------------------------------------------------------------------------
// Vehicles
// ---------------------------------------------------------------------------

async function getUserVehicles(userOpenid) {
  const supabase = getSupabase();

  const { data, error } = await supabase
    .from("vehicles")
    .select("*")
    .eq("user_openid", userOpenid)
    .order("created_at", { ascending: false });

  if (error) throw new Error(`getUserVehicles failed: ${error.message}`);
  return data || [];
}

async function addVehicle(userOpenid, plate, type) {
  const supabase = getSupabase();

  // Ensure user exists
  await findOrCreateUser(userOpenid);

  const { data, error } = await supabase
    .from("vehicles")
    .insert({ user_openid: userOpenid, plate, type })
    .select()
    .single();

  if (error) {
    // Unique violation – vehicle already exists for this user
    if (error.code === "23505") {
      const { data: existing, error: retryError } = await supabase
        .from("vehicles")
        .select("*")
        .eq("user_openid", userOpenid)
        .eq("plate", plate)
        .single();
      if (retryError) throw new Error(`addVehicle retry failed: ${retryError.message}`);
      return existing;
    }
    throw new Error(`addVehicle failed: ${error.message}`);
  }

  return data;
}

async function updateVehicle(userOpenid, vehicleId, plate, type) {
  const supabase = getSupabase();

  const { data, error } = await supabase
    .from("vehicles")
    .update({ plate, type })
    .eq("id", vehicleId)
    .eq("user_openid", userOpenid)
    .select()
    .maybeSingle();

  if (error) {
    if (error.code === "23505") {
      throw new Error("PLATE_DUPLICATED");
    }
    throw new Error(`updateVehicle failed: ${error.message}`);
  }
  return data || null;
}

async function deleteVehicle(userOpenid, vehicleId) {
  const supabase = getSupabase();

  const { count, error } = await supabase
    .from("vehicles")
    .delete({ count: "exact" })
    .eq("id", vehicleId)
    .eq("user_openid", userOpenid);

  if (error) throw new Error(`deleteVehicle failed: ${error.message}`);
  return count > 0;
}

// ---------------------------------------------------------------------------
// 注销账号
// ---------------------------------------------------------------------------

// 注销用户上报过的停车场转到这个占位账号名下：停车场信息是大家共用的，保留；上报人的身份去掉。
const DELETED_USER_OPENID = "system:deleted-user";

function uniqueLotIds(rows) {
  return Array.from(new Set((rows || []).map((row) => row.lot_id).filter(Boolean)));
}

function storagePathFromPublicUrl(url, bucket) {
  const marker = `/storage/v1/object/public/${bucket}/`;
  const value = String(url || "");
  const index = value.indexOf(marker);
  return index >= 0 ? decodeURIComponent(value.slice(index + marker.length).split("?")[0]) : "";
}

// 删除账号和个人数据：车辆、评价、反馈（含文字）、头像、用户记录；上报的停车场去掉上报人身份后保留。
// 返回 null 表示用户不存在。
async function deleteUserAccount(openid) {
  if (!openid || openid === DELETED_USER_OPENID) {
    throw new Error("not authorized: invalid account");
  }
  const supabase = getSupabase();

  const { data: user, error: userError } = await supabase
    .from("users")
    .select("*")
    .eq("openid", openid)
    .maybeSingle();
  if (userError) throw new Error(`deleteUserAccount select user failed: ${userError.message}`);
  if (!user) return null;

  const { error: vehiclesError } = await supabase.from("vehicles").delete().eq("user_openid", openid);
  if (vehiclesError) throw new Error(`deleteUserAccount vehicles failed: ${vehiclesError.message}`);

  // 评价：删掉后重算这些停车场的赞/踩和可信度。
  const { data: votes, error: votesSelectError } = await supabase
    .from("votes")
    .select("lot_id")
    .eq("user_openid", openid);
  if (votesSelectError) throw new Error(`deleteUserAccount select votes failed: ${votesSelectError.message}`);
  const { error: votesDeleteError } = await supabase.from("votes").delete().eq("user_openid", openid);
  if (votesDeleteError) throw new Error(`deleteUserAccount votes failed: ${votesDeleteError.message}`);
  const votedLotIds = uniqueLotIds(votes);
  for (const lotId of votedLotIds) {
    await recountLotVotes(lotId);
  }

  // 反馈：里面有用户写的文字，一并删除；重算未处理反馈数。
  const { data: reports, error: reportsSelectError } = await supabase
    .from("lot_reports")
    .select("lot_id")
    .eq("user_openid", openid);
  if (reportsSelectError && !isMissingReportsTable(reportsSelectError)) {
    throw new Error(`deleteUserAccount select reports failed: ${reportsSelectError.message}`);
  }
  const reportedLotIds = uniqueLotIds(reports);
  if (!reportsSelectError) {
    const { error: reportsDeleteError } = await supabase.from("lot_reports").delete().eq("user_openid", openid);
    if (reportsDeleteError) throw new Error(`deleteUserAccount reports failed: ${reportsDeleteError.message}`);
    for (const lotId of reportedLotIds) {
      const openReports = await countOpenReports(lotId);
      const { error } = await supabase.from("parking_lots").update({ open_reports: openReports }).eq("id", lotId);
      if (error) throw new Error(`deleteUserAccount update open reports failed: ${error.message}`);
    }
  }

  // 上报的停车场：转给占位账号，清掉昵称和头像。
  await findOrCreateUser(DELETED_USER_OPENID);
  const { data: ownedLots, error: lotsSelectError } = await supabase
    .from("parking_lots")
    .select("id")
    .eq("owner_openid", openid);
  if (lotsSelectError) throw new Error(`deleteUserAccount select lots failed: ${lotsSelectError.message}`);
  if ((ownedLots || []).length) {
    const { error: lotsUpdateError } = await supabase
      .from("parking_lots")
      .update({ owner_openid: DELETED_USER_OPENID, owner_nickname: "", owner_avatar: "" })
      .eq("owner_openid", openid);
    if (lotsUpdateError) throw new Error(`deleteUserAccount anonymize lots failed: ${lotsUpdateError.message}`);
  }

  const { error: deleteUserError } = await supabase.from("users").delete().eq("openid", openid);
  if (deleteUserError) throw new Error(`deleteUserAccount user failed: ${deleteUserError.message}`);

  // 头像存在证据图片 bucket 里：尽量删掉，失败不影响注销。
  const bucket = getStorageBucketName();
  const avatarPath = storagePathFromPublicUrl(user.avatar_url, bucket);
  if (avatarPath && supabase.storage) {
    try {
      await supabase.storage.from(bucket).remove([avatarPath]);
    } catch (error) {
      console.error("[shengxin-parking server] account:avatar-remove-failed", { message: error.message });
    }
  }

  return {
    anonymizedLots: (ownedLots || []).length,
    deletedVotes: (votes || []).length,
    deletedReports: (reports || []).length
  };
}

// ---------------------------------------------------------------------------
// Module exports
// ---------------------------------------------------------------------------

module.exports = {
  DELETED_USER_OPENID,
  deleteUserAccount,
  REPORT_TYPES,
  reportParkingLot,
  getOpenReportSummary,
  deleteParkingLot,
  normalizeParkingType,
  syncOwnerProfile,
  initDB,
  findOrCreateUser,
  updateUserProfile,
  getAllParkingLots,
  createParkingLot,
  updateParkingLot,
  getParkingLotById,
  voteParkingLot,
  getUserVote,
  getUserVehicles,
  addVehicle,
  updateVehicle,
  deleteVehicle,
  uploadEvidencePhoto,
  downloadEvidencePhoto,
  getStorageBucketName,
  resetSupabaseForTests,
  // Exposed for seed script and direct access if needed
  getSupabase,
  computeCredibility,
  AVAILABILITY_MAP
};
