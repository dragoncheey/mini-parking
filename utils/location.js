const { entranceLabel, getDrivableEntrances, normalizeEntrances } = require("./entrances");
const { calculateDistanceMeters, formatDistance, isValidCoordinate } = require("./geo");
const { rankDrivableEntrances } = require("./routes");

// 微信 showActionSheet 最多 6 项：出入口最多列 5 个，留一项给「复制坐标」。
// 出入口更多时，详情页「怎么进」里能看到并导航到全部出入口。
const MAX_NAVIGATION_ENTRANCES = 5;
const MAX_COPIED_ENTRANCES = 5;

function estimateWalkingMinutes(distanceMeters, extraMinutes) {
  const distance = Number.isFinite(Number(distanceMeters)) ? Number(distanceMeters) : 0;
  const penalty = Number.isFinite(Number(extraMinutes)) ? Number(extraMinutes) : 0;
  return Math.max(1, Math.ceil(distance / 80 + penalty));
}

function getDefaultWxClient() {
  if (typeof wx !== "undefined") {
    return wx;
  }

  throw new Error("wx client is unavailable");
}

function requirePrivacyAuthorization(wxClient) {
  if (!wxClient || typeof wxClient.requirePrivacyAuthorize !== "function") {
    return Promise.resolve();
  }

  return new Promise((resolve, reject) => {
    wxClient.requirePrivacyAuthorize({
      success: resolve,
      fail: reject
    });
  });
}

function ensurePrivacyAuthorization(wxClient) {
  if (!wxClient || typeof wxClient.requirePrivacyAuthorize !== "function") {
    return Promise.resolve();
  }

  if (typeof wxClient.getPrivacySetting !== "function") {
    return requirePrivacyAuthorization(wxClient);
  }

  return new Promise((resolve, reject) => {
    wxClient.getPrivacySetting({
      success(res) {
        if (!res || res.needAuthorization !== true) {
          resolve();
          return;
        }

        requirePrivacyAuthorization(wxClient).then(resolve, reject);
      },
      fail() {
        requirePrivacyAuthorization(wxClient).then(resolve, reject);
      }
    });
  });
}

function requestCurrentLocation(options) {
  const sourceOptions = options || {};
  const wxClient = sourceOptions.wxClient || getDefaultWxClient();
  const locationOptions = {};
  Object.keys(sourceOptions).forEach((key) => {
    if (key !== "wxClient") {
      locationOptions[key] = sourceOptions[key];
    }
  });

  return ensurePrivacyAuthorization(wxClient).then(() => new Promise((resolve, reject) => {
    wxClient.getLocation({
      ...locationOptions,
      success: resolve,
      fail: reject
    });
  }));
}

// options.destination：用来挑「推荐」的出入口（开到口 + 走到目的地最快的那个）。
function openParkingLocation(lot, options) {
  if (!lot || !isValidCoordinate(lot.location)) {
    wx.showToast({
      title: "缺少坐标",
      icon: "none"
    });
    return;
  }

  const actions = buildNavigationActions(lot, options);
  wx.showActionSheet({
    itemList: actions.map((item) => item.label),
    success(res) {
      const action = actions[res.tapIndex];
      if (action) {
        action.run();
      }
    }
  });
}

function buildNavigationActions(lot, options) {
  // 有能进车的出入口时，每个口一项，直接导航到口上；否则导航到停车场中心点。
  // 有距离数据时按「开到口 + 走到目的地」排序，第一个标为推荐。
  const destination = options && options.destination;
  const ranked = rankDrivableEntrances(lot, destination);
  const showRecommended = ranked.length > 1 && ranked[0].cost != null;
  const actions = ranked.slice(0, MAX_NAVIGATION_ENTRANCES).map((entrance, position) => ({
    label: `导航到${entrance.label}${showRecommended && position === 0 ? "（推荐）" : ""}`,
    run() {
      openLocationFallback(lot, entrance);
    }
  }));

  if (!actions.length) {
    actions.push({
      label: "微信位置页",
      run() {
        openLocationFallback(lot);
      }
    });
  }

  actions.push({
    label: "复制坐标",
    run() {
      copyParkingLocation(lot, "已复制坐标");
    }
  });

  return actions;
}

function openLocationFallback(lot, entrance) {
  const target = entrance || lot.location;
  wx.openLocation({
    latitude: Number(target.latitude),
    longitude: Number(target.longitude),
    name: entrance ? `${lot.name} · ${entrance.label}` : lot.name,
    address: [entrance && entrance.note, lot.address].filter(Boolean).join(" · "),
    scale: 18,
    fail() {
      copyParkingLocation(lot, "已复制位置");
    }
  });
}

// 导航到某个出入口（index 是它在 lot.entrances 里的位置）。
function openEntranceLocation(lot, index) {
  const entrance = normalizeEntrances(lot && lot.entrances)[index];
  if (!entrance) {
    openParkingLocation(lot);
    return;
  }
  openLocationFallback(lot, { ...entrance, label: entranceLabel(entrance, index) });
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

function copyParkingLocation(lot, title) {
  const text = buildCopiedLocationText(lot);

  wx.setClipboardData({
    data: text,
    success() {
      wx.showToast({
        title,
        icon: "none"
      });
    }
  });
}

module.exports = {
  MAX_NAVIGATION_ENTRANCES,
  buildCopiedLocationText,
  buildNavigationActions,
  calculateDistanceMeters,
  copyParkingLocation,
  estimateWalkingMinutes,
  formatDistance,
  isValidCoordinate,
  openEntranceLocation,
  openParkingLocation,
  requestCurrentLocation
};
