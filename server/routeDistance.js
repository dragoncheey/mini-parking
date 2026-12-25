// 路线距离：调用腾讯位置服务 WebService「距离矩阵」，给停车场附上
// - 步行：目的地 ↔ 每个出入口（没出入口时用中心点）的步行路线距离；
// - 驾车：用户当前位置 → 每个能进车的入口的驾车路线距离/耗时。
// 文档：https://lbs.qq.com/service/webService/webServiceGuide/route/webServiceMatrix
//
// 只在配置了 TENCENT_MAP_KEY 时启用。任何失败（超时、配额、网络）都不影响停车场列表，
// 只是不附路线数据，App 会退回直线距离并标注「直线」。
const crypto = require("crypto");
const { isValidCoordinate } = require("../utils/geo");
const { getDrivingTargets, getWalkingTargets } = require("../utils/routes");

const MATRIX_HOST = "https://apis.map.qq.com";
const MATRIX_PATH = "/ws/distance/v1/matrix";
// 一对多时一个起点最多 200 个终点。
const MAX_TARGETS_PER_REQUEST = 200;
const DEFAULT_TIMEOUT_MS = 2500;
// 路网变化慢；驾车耗时含路况，缓存时间短一些。
const WALKING_CACHE_TTL_MS = 24 * 60 * 60 * 1000;
const DRIVING_CACHE_TTL_MS = 30 * 60 * 1000;
const DEFAULT_MAX_CACHE_ENTRIES = 20000;
// 起点保留 4 位小数（约 11 米）：定位抖动不会让缓存失效；终点（出入口坐标）是固定点，保留 6 位。
const ORIGIN_PRECISION = 4;
const TARGET_PRECISION = 6;
// key 无效、未授权、配额用完时暂停一段时间，避免每次请求都白等一次超时、刷日志。
const COOLDOWN_STATUSES = new Set([110, 111, 112, 113, 120, 121, 190, 199, 301, 311]);
const DEFAULT_COOLDOWN_MS = 60 * 1000;
const DAILY_QUOTA_COOLDOWN_MS = 10 * 60 * 1000;
// 元素级 status=4：附近没有路，此时 distance 只是直线距离，不能当路线用。
const ELEMENT_NO_ROUTE_STATUS = 4;

function formatPoint(point, precision) {
  return `${Number(point.latitude).toFixed(precision)},${Number(point.longitude).toFixed(precision)}`;
}

// 签名：md5(path + "?" + 按参数名升序拼接的原始（未编码）参数 + SK)，小写十六进制。
function signMatrixParams(params, secretKey) {
  const raw = Object.keys(params)
    .sort()
    .map((key) => `${key}=${params[key]}`)
    .join("&");
  return crypto.createHash("md5").update(`${MATRIX_PATH}?${raw}${secretKey}`, "utf8").digest("hex");
}

function buildMatrixUrl(params, secretKey) {
  const query = Object.keys(params)
    .sort()
    .map((key) => `${key}=${encodeURIComponent(params[key])}`);
  if (secretKey) {
    query.push(`sig=${signMatrixParams(params, secretKey)}`);
  }
  return `${MATRIX_HOST}${MATRIX_PATH}?${query.join("&")}`;
}

function parseElement(element) {
  if (!element || typeof element !== "object") return null;
  if (element.status !== undefined && element.status !== null && Number(element.status) !== 0) {
    return null;
  }
  const meters = Number(element.distance);
  if (!Number.isFinite(meters) || meters < 0) return null;
  const seconds = Number(element.duration);
  return {
    meters: Math.round(meters),
    seconds: element.duration !== undefined && element.duration !== null && Number.isFinite(seconds) && seconds >= 0
      ? Math.round(seconds)
      : null
  };
}

function createRouteDistanceService(options) {
  const settings = options || {};
  const key = settings.key !== undefined ? settings.key : (process.env.TENCENT_MAP_KEY || "");
  const secretKey = settings.secretKey !== undefined ? settings.secretKey : (process.env.TENCENT_MAP_SK || "");
  const fetchImpl = settings.fetch || (typeof fetch === "function" ? fetch : null);
  const timeoutMs = Number(settings.timeoutMs) > 0
    ? Number(settings.timeoutMs)
    : (Number(process.env.TENCENT_MAP_TIMEOUT_MS) > 0 ? Number(process.env.TENCENT_MAP_TIMEOUT_MS) : DEFAULT_TIMEOUT_MS);
  const maxCacheEntries = Number(settings.maxCacheEntries) > 0 ? Number(settings.maxCacheEntries) : DEFAULT_MAX_CACHE_ENTRIES;
  const now = settings.now || Date.now;
  const logger = settings.logger || console;
  const enabled = Boolean(key && fetchImpl);

  // key → { value: {meters, seconds} | null, expiresAt }；Map 按插入顺序，超出上限时淘汰最旧的。
  const cache = new Map();
  let cooldownUntil = 0;

  function cacheGet(cacheKey) {
    const entry = cache.get(cacheKey);
    if (!entry) return undefined;
    if (entry.expiresAt <= now()) {
      cache.delete(cacheKey);
      return undefined;
    }
    return entry.value;
  }

  function cacheSet(cacheKey, value, ttlMs) {
    cache.delete(cacheKey);
    cache.set(cacheKey, { value, expiresAt: now() + ttlMs });
    while (cache.size > maxCacheEntries) {
      cache.delete(cache.keys().next().value);
    }
  }

  // 返回与 toTexts 对齐的数组；整次请求失败时返回 null（不缓存，下次再试）。
  async function requestMatrix(mode, fromText, toTexts) {
    const params = { from: fromText, key, mode, to: toTexts.join(";") };
    const controller = typeof AbortController === "function" ? new AbortController() : null;
    const timer = setTimeout(() => controller && controller.abort(), timeoutMs);
    try {
      const response = await fetchImpl(buildMatrixUrl(params, secretKey), controller ? { signal: controller.signal } : {});
      const body = await response.json();
      if (!body || Number(body.status) !== 0) {
        const status = body ? Number(body.status) : NaN;
        if (COOLDOWN_STATUSES.has(status)) {
          cooldownUntil = now() + (status === 121 ? DAILY_QUOTA_COOLDOWN_MS : DEFAULT_COOLDOWN_MS);
        }
        logger.warn("[route-distance] matrix request failed", { mode, status, message: body && body.message });
        return null;
      }
      const row = body.result && Array.isArray(body.result.rows) ? body.result.rows[0] : null;
      const elements = row && Array.isArray(row.elements) ? row.elements : [];
      return toTexts.map((_, index) => parseElement(elements[index]));
    } catch (error) {
      logger.warn("[route-distance] matrix request error", {
        mode,
        message: error && error.name === "AbortError" ? `timeout after ${timeoutMs}ms` : (error && error.message)
      });
      return null;
    } finally {
      clearTimeout(timer);
    }
  }

  // 一个起点到多个终点。返回与 targets 对齐的 [{meters, seconds} | null]，从不抛错。
  async function getDistances(mode, origin, targets) {
    const list = Array.isArray(targets) ? targets : [];
    const results = list.map(() => null);
    if (!enabled || !list.length || !isValidCoordinate(origin) || now() < cooldownUntil) {
      return results;
    }

    const ttlMs = mode === "driving" ? DRIVING_CACHE_TTL_MS : WALKING_CACHE_TTL_MS;
    const fromText = formatPoint(origin, ORIGIN_PRECISION);
    const pending = new Map(); // toText → [index in targets]
    list.forEach((target, index) => {
      if (!isValidCoordinate(target)) return;
      const toText = formatPoint(target, TARGET_PRECISION);
      const cached = cacheGet(`${mode}|${fromText}|${toText}`);
      if (cached !== undefined) {
        results[index] = cached;
        return;
      }
      if (!pending.has(toText)) pending.set(toText, []);
      pending.get(toText).push(index);
    });

    const toTexts = Array.from(pending.keys());
    for (let start = 0; start < toTexts.length; start += MAX_TARGETS_PER_REQUEST) {
      if (now() < cooldownUntil) break;
      const chunk = toTexts.slice(start, start + MAX_TARGETS_PER_REQUEST);
      const legs = await requestMatrix(mode, fromText, chunk);
      if (!legs) continue;
      chunk.forEach((toText, chunkIndex) => {
        const leg = legs[chunkIndex];
        // 「附近没有路」也缓存，避免反复为算不出的点计费。
        cacheSet(`${mode}|${fromText}|${toText}`, leg, ttlMs);
        pending.get(toText).forEach((index) => {
          results[index] = leg;
        });
      });
    }
    return results;
  }

  // 给停车场附上 routes：{ provider, walking: [{entranceIndex, meters, seconds}], driving: [...] }。
  // destination 是停车目的地；origin 是用户当前位置（可选，没有就不算驾车）。
  async function annotateLots(lots, context) {
    const list = Array.isArray(lots) ? lots : [];
    const destination = context && context.destination;
    const origin = context && context.origin;
    if (!enabled || !list.length || !isValidCoordinate(destination)) return list;

    const walkingJobs = [];
    const drivingJobs = [];
    list.forEach((lot, lotIndex) => {
      getWalkingTargets(lot).forEach((target) => walkingJobs.push({ lotIndex, target }));
      if (isValidCoordinate(origin)) {
        getDrivingTargets(lot).forEach((target) => drivingJobs.push({ lotIndex, target }));
      }
    });

    const [walkingLegs, drivingLegs] = await Promise.all([
      getDistances("walking", destination, walkingJobs.map((job) => job.target)),
      drivingJobs.length ? getDistances("driving", origin, drivingJobs.map((job) => job.target)) : []
    ]);

    const routesByLot = list.map(() => ({ provider: "tencent", walking: [], driving: [] }));
    walkingJobs.forEach((job, index) => {
      const leg = walkingLegs[index];
      if (leg) routesByLot[job.lotIndex].walking.push({ entranceIndex: job.target.entranceIndex, ...leg });
    });
    drivingJobs.forEach((job, index) => {
      const leg = drivingLegs[index];
      if (leg) routesByLot[job.lotIndex].driving.push({ entranceIndex: job.target.entranceIndex, ...leg });
    });

    list.forEach((lot, lotIndex) => {
      const routes = routesByLot[lotIndex];
      if (lot && (routes.walking.length || routes.driving.length)) {
        lot.routes = routes;
      }
    });
    return list;
  }

  return {
    enabled,
    annotateLots,
    getDistances,
    clearCache() {
      cache.clear();
      cooldownUntil = 0;
    }
  };
}

module.exports = {
  MATRIX_PATH,
  MAX_TARGETS_PER_REQUEST,
  buildMatrixUrl,
  createRouteDistanceService,
  signMatrixParams
};
