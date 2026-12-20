// 圈停车场范围、标出入口：录入页通过 eventChannel 传入 { center, area, entrances, name }，
// 完成时回传 { area, entrances }。出入口的名称、备注在录入页里填，这里只管位置和类型。
const { formatDistance } = require("../../utils/location");
const { calculateDistanceMeters, isValidCoordinate } = require("../../utils/geo");
const {
  ENTRANCE_KINDS,
  ENTRANCE_KIND_LABELS,
  MAX_ENTRANCES,
  MAX_ENTRANCE_DISTANCE_METERS,
  buildEntranceMarkers,
  normalizeEntrances
} = require("../../utils/entrances");
const {
  MAX_AREA_POINTS,
  MIN_AREA_POINTS,
  areaSquareMeters,
  buildAreaPolygon,
  buildFocusPoints,
  formatAreaSize,
  isSelfIntersecting,
  normalizeArea,
  validateArea
} = require("../../utils/area");

const MODE_AREA = "area";
const MODE_ENTRANCE = "entrance";
const CENTER_MARKER_ID = 1;
const VERTEX_MARKER_START_ID = 100;
const ENTRANCE_MARKER_START_ID = 200;
// 点 marker 时部分机型还会再触发一次地图点击，这段时间内的地图点击忽略。
const MARKER_TAP_GUARD_MS = 400;
const AREA_COLOR = "#1a7f64";
const MOVING_COLOR = "#d4380d";

function pointFromEvent(event) {
  const detail = (event && event.detail) || {};
  return isValidCoordinate(detail)
    ? { latitude: Number(detail.latitude), longitude: Number(detail.longitude) }
    : null;
}

function pickEntranceKind() {
  return new Promise((resolve) => {
    wx.showActionSheet({
      itemList: ENTRANCE_KINDS.map((kind) => ENTRANCE_KIND_LABELS[kind]),
      success: (res) => resolve(ENTRANCE_KINDS[res.tapIndex] || null),
      fail: () => resolve(null)
    });
  });
}

function showActionSheet(itemList) {
  return new Promise((resolve) => {
    wx.showActionSheet({
      itemList,
      success: (res) => resolve(res.tapIndex),
      fail: () => resolve(-1)
    });
  });
}

Page({
  data: {
    mode: MODE_AREA,
    satellite: true,
    latitude: 31.23041,
    longitude: 121.4737,
    scale: 17,
    includePoints: [],
    markers: [],
    polygons: [],
    polyline: [],
    pointCount: 0,
    entranceCount: 0,
    moving: false,
    hintText: ""
  },

  onLoad() {
    this.area = [];
    this.entrances = [];
    this.center = null;
    this.pendingMove = null;
    this.ignoreMapTapUntil = 0;
    this.eventChannel = typeof this.getOpenerEventChannel === "function" ? this.getOpenerEventChannel() : null;
    if (this.eventChannel && typeof this.eventChannel.on === "function") {
      this.eventChannel.on("init", (payload) => this.init(payload));
    } else {
      this.init({});
    }
  },

  init(payload) {
    const source = payload || {};
    this.center = isValidCoordinate(source.center)
      ? { latitude: Number(source.center.latitude), longitude: Number(source.center.longitude) }
      : null;
    this.area = normalizeArea(source.area);
    this.entrances = normalizeEntrances(source.entrances);
    const focusPoints = buildFocusPoints({ location: this.center, area: this.area }, this.entrances);
    this.setData({
      latitude: this.center ? this.center.latitude : this.data.latitude,
      longitude: this.center ? this.center.longitude : this.data.longitude,
      includePoints: focusPoints,
      // 已经圈过范围就直接进「标出入口」，否则先圈范围。
      mode: this.area.length ? MODE_ENTRANCE : MODE_AREA
    }, () => this.render());
  },

  render() {
    const mode = this.data.mode;
    const moving = this.pendingMove;
    const markers = [];

    if (this.center) {
      markers.push({
        id: CENTER_MARKER_ID,
        latitude: this.center.latitude,
        longitude: this.center.longitude,
        width: 20,
        height: 26,
        zIndex: 50,
        callout: {
          content: "停车场位置",
          color: "#ffffff",
          bgColor: "#17201e",
          fontSize: 11,
          padding: 4,
          borderRadius: 8,
          display: "ALWAYS"
        }
      });
    }

    if (mode === MODE_AREA) {
      this.area.forEach((point, index) => {
        const isMoving = Boolean(moving && moving.type === "vertex" && moving.index === index);
        markers.push({
          id: VERTEX_MARKER_START_ID + index,
          latitude: point.latitude,
          longitude: point.longitude,
          width: 14,
          height: 18,
          zIndex: 60,
          callout: {
            content: `${index + 1}`,
            color: "#ffffff",
            bgColor: isMoving ? MOVING_COLOR : AREA_COLOR,
            fontSize: 11,
            padding: 3,
            borderRadius: 6,
            display: "ALWAYS"
          }
        });
      });
    }

    buildEntranceMarkers({ entrances: this.entrances }, ENTRANCE_MARKER_START_ID).forEach((marker) => {
      const index = marker.entranceIndex;
      delete marker.entranceIndex;
      if (moving && moving.type === "entrance" && moving.index === index) {
        marker.callout = { ...marker.callout, bgColor: MOVING_COLOR };
      }
      markers.push(marker);
    });

    const polygon = buildAreaPolygon(this.area, { strokeColor: AREA_COLOR });
    this.setData({
      markers,
      polygons: polygon ? [polygon] : [],
      // 还不够 3 个点时先用折线连起来，看得出画到哪了。
      polyline: this.area.length === 2
        ? [{ points: this.area.slice(), color: AREA_COLOR, width: 3, dottedLine: true }]
        : [],
      pointCount: this.area.length,
      entranceCount: this.entrances.length,
      moving: Boolean(moving),
      hintText: this.buildHintText()
    });
  },

  buildHintText() {
    if (this.pendingMove) {
      return this.pendingMove.type === "vertex"
        ? `点地图，把第 ${this.pendingMove.index + 1} 个点移到新位置`
        : "点地图，把选中的出入口移到新位置";
    }
    if (this.data.mode === MODE_ENTRANCE) {
      return this.entrances.length
        ? `已标 ${this.entrances.length} 个出入口。点地图继续添加，点已有的可修改`
        : "在地图上点入口、出口的位置（车辆进出的口）";
    }
    const count = this.area.length;
    if (!count) return "沿停车场边界（比如小区围墙）依次点拐角，至少 3 个点";
    if (count < MIN_AREA_POINTS) return `已点 ${count} 个，至少 ${MIN_AREA_POINTS} 个点`;
    return `已圈 ${count} 个点，${formatAreaSize(areaSquareMeters(this.area))}。点数字可移动或删除`;
  },

  isNearCenter(point) {
    const distance = calculateDistanceMeters(this.center, point);
    if (distance == null || distance <= MAX_ENTRANCE_DISTANCE_METERS) return true;
    wx.showToast({
      title: `离停车场位置约 ${formatDistance(distance)}，请在 ${MAX_ENTRANCE_DISTANCE_METERS / 1000} 公里内`,
      icon: "none"
    });
    return false;
  },

  onMapTap(event) {
    if (Date.now() < this.ignoreMapTapUntil) return;
    const point = pointFromEvent(event);
    if (point) this.handlePointTap(point);
  },

  // 点到地图上的地点名称时不会触发 bindtap，按同样的点击处理。
  onPoiTap(event) {
    this.onMapTap(event);
  },

  async handlePointTap(point) {
    if (this.pendingMove) {
      this.applyMove(point);
      return;
    }
    if (!this.isNearCenter(point)) return;

    if (this.data.mode === MODE_AREA) {
      if (this.area.length >= MAX_AREA_POINTS) {
        wx.showToast({ title: `范围最多 ${MAX_AREA_POINTS} 个点`, icon: "none" });
        return;
      }
      this.area = this.area.concat(point);
      this.render();
      if (isSelfIntersecting(this.area)) {
        wx.showToast({ title: "边交叉了，可以撤销后沿边界按顺序点", icon: "none" });
      }
      return;
    }

    if (this.entrances.length >= MAX_ENTRANCES) {
      wx.showToast({ title: `最多 ${MAX_ENTRANCES} 个出入口`, icon: "none" });
      return;
    }
    const kind = await pickEntranceKind();
    if (!kind) return;
    this.entrances = this.entrances.concat({ kind, name: "", note: "", ...point });
    this.render();
  },

  applyMove(point) {
    const move = this.pendingMove;
    if (!this.isNearCenter(point)) return;
    if (move.type === "vertex" && this.area[move.index]) {
      this.area = this.area.map((item, index) => (index === move.index ? point : item));
    } else if (move.type === "entrance" && this.entrances[move.index]) {
      this.entrances = this.entrances.map((item, index) => (index === move.index ? { ...item, ...point } : item));
    }
    this.pendingMove = null;
    this.render();
  },

  cancelMove() {
    this.pendingMove = null;
    this.render();
  },

  async onMarkerTap(event) {
    this.ignoreMapTapUntil = Date.now() + MARKER_TAP_GUARD_MS;
    const markerId = Number(event && event.detail && event.detail.markerId);

    const vertexIndex = markerId - VERTEX_MARKER_START_ID;
    if (this.data.mode === MODE_AREA && vertexIndex >= 0 && vertexIndex < this.area.length) {
      const choice = await showActionSheet(["移动这个点", "删除这个点"]);
      if (choice === 0) {
        this.pendingMove = { type: "vertex", index: vertexIndex };
        this.render();
      } else if (choice === 1) {
        this.area = this.area.filter((item, index) => index !== vertexIndex);
        this.render();
      }
      return;
    }

    const entranceIndex = markerId - ENTRANCE_MARKER_START_ID;
    if (entranceIndex >= 0 && entranceIndex < this.entrances.length) {
      const choice = await showActionSheet(["修改类型", "移动位置", "删除这个出入口"]);
      if (choice === 0) {
        const kind = await pickEntranceKind();
        if (!kind) return;
        this.entrances = this.entrances.map((item, index) => (index === entranceIndex ? { ...item, kind } : item));
        this.render();
      } else if (choice === 1) {
        this.pendingMove = { type: "entrance", index: entranceIndex };
        this.render();
      } else if (choice === 2) {
        this.entrances = this.entrances.filter((item, index) => index !== entranceIndex);
        this.render();
      }
    }
  },

  switchMode(event) {
    const mode = event.currentTarget.dataset.mode;
    if (mode !== MODE_AREA && mode !== MODE_ENTRANCE) return;
    this.pendingMove = null;
    this.setData({ mode }, () => this.render());
  },

  toggleSatellite() {
    this.setData({ satellite: !this.data.satellite });
  },

  undo() {
    if (this.data.mode === MODE_AREA) {
      if (!this.area.length) return;
      this.area = this.area.slice(0, -1);
    } else {
      if (!this.entrances.length) return;
      this.entrances = this.entrances.slice(0, -1);
    }
    this.render();
  },

  clearArea() {
    if (!this.area.length) return;
    wx.showModal({
      title: "清空范围",
      content: "确定清空已经圈的范围吗？出入口不受影响。",
      success: (res) => {
        if (!res.confirm) return;
        this.area = [];
        this.pendingMove = null;
        this.render();
      }
    });
  },

  finish() {
    const message = validateArea(this.center, this.area);
    if (message) {
      wx.showModal({
        title: "范围还不能保存",
        content: `${message}。可以继续调整，或点「清空范围」不圈范围。`,
        showCancel: false,
        confirmText: "知道了"
      });
      return;
    }
    if (this.eventChannel && typeof this.eventChannel.emit === "function") {
      this.eventChannel.emit("done", {
        area: normalizeArea(this.area),
        entrances: normalizeEntrances(this.entrances)
      });
    }
    wx.navigateBack();
  }
});
