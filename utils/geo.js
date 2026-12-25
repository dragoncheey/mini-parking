// 纯几何计算：服务端使用，也是 iOS ParkingCore 的参考实现。
// 注意这里只有「直线距离」，仅用于搜索范围和路线数据缺失时的兜底；
// 展示和排序优先使用 utils/routes.js 里的步行/驾车路线距离。
const EARTH_RADIUS_METERS = 6371000;

function toRadians(degrees) {
  return degrees * Math.PI / 180;
}

function isValidCoordinate(location) {
  return Boolean(
    location
      && location.latitude !== null && location.latitude !== undefined && `${location.latitude}`.trim() !== ""
      && location.longitude !== null && location.longitude !== undefined && `${location.longitude}`.trim() !== ""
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

function formatDistance(distanceMeters) {
  const distance = Number(distanceMeters);
  if (distanceMeters === null || distanceMeters === undefined || !Number.isFinite(distance)) {
    return "距离待定位";
  }

  if (distance >= 1000) {
    return `${(distance / 1000).toFixed(1)} km`;
  }

  return `${Math.max(1, Math.round(distance))} m`;
}

module.exports = {
  calculateDistanceMeters,
  formatDistance,
  isValidCoordinate
};
