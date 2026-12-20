const { entranceLabel, getDrivableEntrances, normalizeEntrances } = require("./entrances");
const EARTH_RADIUS_METERS = 6371000;

function toRadians(degrees) {
  return degrees * Math.PI / 180;
}

function isValidCoordinate(location) {
  return Boolean(
    location
      && Number.isFinite(Number(location.latitude))
      && Number.isFinite(Number(location.longitude))
  );
}

function calculateDistanceMeters(origin, target) {
  if (!isValidCoordinate(origin) || !isValidCoordinate(target)) {
    return null;
  }

  const lat1 = toRadians(Number(origin.latitude));
  const lat2 = toRadians(Number(target.latitude));
  const deltaLat = toRadians(Number(target.latitude) - Number(origin.latitude));
  const deltaLng = toRadians(Number(target.longitude) - Number(origin.longitude));
  const a = Math.sin(deltaLat / 2) * Math.sin(deltaLat / 2)
    + Math.cos(lat1) * Math.cos(lat2)
    * Math.sin(deltaLng / 2) * Math.sin(deltaLng / 2);
  const c = 2 * Math.atan2(Math.sqrt(a), Math.sqrt(1 - a));

  return Math.round(EARTH_RADIUS_METERS * c);
}

function estimateWalkingMinutes(distanceMeters, extraMinutes) {
  const distance = Number.isFinite(Number(distanceMeters)) ? Number(distanceMeters) : 0;
  const penalty = Number.isFinite(Number(extraMinutes)) ? Number(extraMinutes) : 0;
  return Math.max(1, Math.ceil(distance / 80 + penalty));
}

function formatDistance(distanceMeters) {
  const distance = Number(distanceMeters);
  if (!Number.isFinite(distance)) {
    return "距离待定位";
  }

  if (distance >= 1000) {
    return `${(distance / 1000).toFixed(1)} km`;
  }

  return `${Math.max(1, Math.round(distance))} m`;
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

function openParkingLocation(lot) {
  if (!lot || !isValidCoordinate(lot.location)) {
    wx.showToast({
      title: "缺少坐标",
      icon: "none"
    });
    return;
  }

  const actions = buildNavigationActions(lot);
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

function buildNavigationActions(lot) {
  // 有能进车的出入口时，每个口一项，直接导航到口上；否则导航到停车场中心点。
  const entrances = getDrivableEntrances(lot);
  const actions = entrances.map((entrance) => ({
    label: `导航到${entrance.label}`,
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

function copyParkingLocation(lot, title) {
  const text = [
    lot.name,
    lot.address,
    `坐标：${lot.location.latitude},${lot.location.longitude}`
  ].filter(Boolean).join("\n");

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
