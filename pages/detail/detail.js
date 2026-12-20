const {
  getLoggedInUser,
  asyncGetCurrentVehicle,
  asyncGetParkingLotDetail,
  asyncVoteParkingLot,
  asyncReportParkingLot,
  asyncDeleteParkingLot
} = require("../../utils/storage");

const REPORT_OPTIONS = [
  { type: "price_wrong", label: "收费变了" },
  { type: "closed", label: "停车场关了/不对外" },
  { type: "location_wrong", label: "位置不对" },
  { type: "entrance_wrong", label: "出入口不对" },
  { type: "other", label: "其他问题" }
];

function buildReportSummaryText(byType) {
  return REPORT_OPTIONS
    .filter((option) => byType && byType[option.type])
    .map((option) => `${option.label} ${byType[option.type]}`)
    .join("、");
}
const { recommendParkingLots } = require("../../utils/recommendation");
const { buildCopiedLocationText, openEntranceLocation, openParkingLocation } = require("../../utils/location");
const {
  ENTRANCE_KIND_LABELS,
  buildEntranceMarkers,
  entranceLabel,
  normalizeEntrances
} = require("../../utils/entrances");
const { formatDrivingText, formatWalkingLegText, summarizeLotRoutes } = require("../../utils/routes");
const { areaSquareMeters, buildAreaPolygon, buildFocusPoints, formatAreaSize, normalizeArea } = require("../../utils/area");

function getRouteContext() {
  return {
    destination: app.globalData.destination || app.globalData.userLocation || null,
    origin: app.globalData.userLocation || null
  };
}

const LOT_MARKER_ID = 1;
const ENTRANCE_MARKER_START_ID = 100;

// 详情页小地图：停车场中心点 + 全部出入口；列表里每个口带上到目的地的步行距离、驾车距离和推荐标记。
function buildEntranceMapState(lot, destination) {
  const entrances = normalizeEntrances(lot.entrances);
  const routeSummary = summarizeLotRoutes(lot, destination);
  const recommendedIndex = routeSummary.recommendedEntrance ? routeSummary.recommendedEntrance.index : null;
  const markers = [{
    id: LOT_MARKER_ID,
    latitude: Number(lot.location.latitude),
    longitude: Number(lot.location.longitude),
    title: lot.name,
    width: 22,
    height: 30,
    zIndex: 98,
    callout: {
      content: "停车场",
      color: "#ffffff",
      bgColor: "#1a7f64",
      fontSize: 12,
      padding: 5,
      borderRadius: 10,
      display: "ALWAYS"
    }
  }];
  buildEntranceMarkers(lot, ENTRANCE_MARKER_START_ID, { recommendedIndex }).forEach((marker) => {
    delete marker.entranceIndex;
    markers.push(marker);
  });
  const area = normalizeArea(lot.area);
  const areaPolygon = buildAreaPolygon(area);
  return {
    hasArea: area.length > 0,
    areaText: area.length ? `已圈范围 ${formatAreaSize(areaSquareMeters(area))}` : "",
    entrancePolygons: areaPolygon ? [areaPolygon] : [],
    entranceList: entrances.map((entrance, index) => {
      const walkLeg = routeSummary.walkingLegs.find((leg) => leg.entranceIndex === index);
      const driveLeg = routeSummary.drivingLegs.find((leg) => leg.entranceIndex === index);
      return {
        index,
        kind: entrance.kind,
        kindLabel: ENTRANCE_KIND_LABELS[entrance.kind],
        label: entranceLabel(entrance, index),
        note: entrance.note,
        recommended: index === recommendedIndex,
        routeText: [
          walkLeg ? `距目的地${formatWalkingLegText(walkLeg)}` : "",
          formatDrivingText(driveLeg)
        ].filter(Boolean).join(" · ")
      };
    }),
    entranceMarkers: markers,
    entrancePoints: buildFocusPoints(lot, entrances)
  };
}

const app = getApp();
const DEFAULT_DURATION_MINUTES = 30;
const MIN_DURATION_MINUTES = 1;

Page({
  data: {
    lot: null,
    detail: null,
    sourceText: "手动录入",
    evidenceStatus: "无照片证据",
    evidencePhotos: [],
    evidencePhotoCount: 0,
    currentVehicle: null,
    currentVehicleText: "未设置车辆",
    canVote: false,
    upVoteClass: "",
    downVoteClass: "",
    userVote: null,
    voteUp: 0,
    voteDown: 0,
    reportSummary: { total: 0, byType: {}, latest: [] },
    reportSummaryText: "",
    hasArea: false,
    areaText: "",
    entrancePolygons: [],
    entranceList: [],
    entranceMarkers: [],
    entrancePoints: [],
    loading: true
  },

  onLoad(query) {
    const durationMinutes = Math.max(
      MIN_DURATION_MINUTES,
      Number(query.duration) || app.globalData.durationMinutes || DEFAULT_DURATION_MINUTES
    );
    app.globalData.durationMinutes = durationMinutes;
    this._lotId = query.id;
    this._durationMinutes = durationMinutes;
    this.loadDetail(query.id, durationMinutes);
  },

  onShow() {
    // 从编辑页返回后刷新
    if (this._needsReload) {
      this._needsReload = false;
      this.loadDetail(this._lotId, this._durationMinutes);
    }
  },

  async loadDetail(id, durationMinutes) {
    this.setData({ loading: true });
    let lot = null;
    let userVote = null;
    let reportSummary = { total: 0, byType: {}, latest: [] };

    const routeContext = getRouteContext();
    try {
      const result = await asyncGetParkingLotDetail(id, routeContext);
      lot = result.lot;
      userVote = result.userVote;
      reportSummary = result.reports || reportSummary;
    } catch (e) {
      console.error("loadDetail error:", e.message);
      wx.showToast({ title: "加载失败，请检查网络", icon: "none" });
    } finally {
      this.setData({ loading: false });
    }

    if (!lot) {
      this.setData({ lot: null, detail: null });
      return;
    }

    let currentVehicle = null;
    try {
      currentVehicle = getLoggedInUser() ? await asyncGetCurrentVehicle() : null;
    } catch (error) {
      console.error("load current vehicle error:", error.message);
    }

    const detail = recommendParkingLots({
      lots: [lot],
      durationMinutes,
      destination: routeContext.destination,
      vehicleType: currentVehicle ? currentVehicle.vehicleType : ""
    })[0];
    const evidence = lot.evidence || {};

    let upClass = "";
    let downClass = "";
    if (userVote) {
      upClass = userVote === "up" ? "is-active" : "";
      downClass = userVote === "down" ? "is-active" : "";
    }

    this.setData({
      lot,
      detail,
      currentVehicle,
      currentVehicleText: currentVehicle
        ? `${currentVehicle.plateNumber} · ${currentVehicle.vehicleTypeLabel}`
        : "未设置车辆",
      sourceText: lot.source === "user" ? "用户分享" : "手动录入",
      evidenceStatus: evidence.recognitionStatus || "无照片证据",
      evidencePhotos: evidence.photos || [],
      evidencePhotoCount: evidence.photos ? evidence.photos.length : 0,
      canVote: Boolean(getLoggedInUser() && !lot.canEdit),
      upVoteClass: upClass,
      downVoteClass: downClass,
      userVote: userVote || null,
      reportSummary,
      reportSummaryText: buildReportSummaryText(reportSummary.byType),
      voteUp: (lot.voteStats && lot.voteStats.up) || 0,
      voteDown: (lot.voteStats && lot.voteStats.down) || 0,
      ...buildEntranceMapState(lot, routeContext.destination)
    });
  },

  navigateToEntrance(event) {
    const index = Number(event.currentTarget.dataset.index);
    openEntranceLocation(this.data.lot, index);
  },

  onEntranceMarkerTap(event) {
    const index = event.detail.markerId - ENTRANCE_MARKER_START_ID;
    if (index >= 0 && index < this.data.entranceList.length) {
      openEntranceLocation(this.data.lot, index);
    }
  },

  openNavigation() {
    openParkingLocation(this.data.lot, { destination: getRouteContext().destination });
  },

  openOwnerMenu() {
    wx.showActionSheet({
      itemList: ["编辑信息", "删除这个停车场"],
      success: (res) => {
        if (res.tapIndex === 0) this.goEdit();
        if (res.tapIndex === 1) this.confirmDelete();
      }
    });
  },

  confirmDelete() {
    const lot = this.data.lot;
    if (!lot || !lot.canEdit) return;
    wx.showModal({
      title: "删除停车场",
      content: `确定删除「${lot.name}」吗？它的评价和反馈会一起删除，无法恢复。`,
      confirmText: "删除",
      confirmColor: "#d4380d",
      success: async (res) => {
        if (!res.confirm) return;
        try {
          await asyncDeleteParkingLot(lot.id);
          app.globalData.parkingLotsDirty = true;
          wx.showToast({ title: "已删除", icon: "success" });
          setTimeout(() => {
            if (getCurrentPages().length > 1) {
              wx.navigateBack();
            } else {
              wx.reLaunch({ url: "/pages/index/index" });
            }
          }, 600);
        } catch (error) {
          console.error("delete lot failed:", error.message);
          if (!error.sessionExpired) wx.showToast({ title: "删除失败，请重试", icon: "none" });
        }
      }
    });
  },

  reportProblem() {
    const lot = this.data.lot;
    if (!lot) return;
    if (!getLoggedInUser()) {
      wx.showModal({
        title: "登录后才能反馈",
        content: "反馈会提醒上报人更新，也会提示其他车主注意。",
        confirmText: "去登录",
        success: (res) => {
          if (res.confirm) wx.navigateTo({ url: "/pages/profile/profile" });
        }
      });
      return;
    }
    wx.showActionSheet({
      itemList: REPORT_OPTIONS.map((option) => option.label),
      success: (res) => {
        const option = REPORT_OPTIONS[res.tapIndex];
        if (!option) return;
        wx.showModal({
          title: option.label,
          editable: true,
          placeholderText: option.type === "price_wrong" ? "现在怎么收费？例如：每小时 8 元" : "补充说明（选填）",
          confirmText: "提交",
          success: async (modalRes) => {
            if (!modalRes.confirm) return;
            await this.submitReport(option.type, modalRes.content || "");
          }
        });
      }
    });
  },

  async submitReport(type, note) {
    const lot = this.data.lot;
    try {
      await asyncReportParkingLot(lot.id, type, note);
      app.globalData.parkingLotsDirty = true;
      wx.showToast({ title: "已反馈，谢谢", icon: "success" });
      this.loadDetail(this._lotId, this._durationMinutes);
    } catch (error) {
      console.error("report failed:", error.message);
      if (!error.sessionExpired) wx.showToast({ title: "反馈失败，请重试", icon: "none" });
    }
  },

  goEdit() {
    const lot = this.data.lot;
    if (!lot || !lot.canEdit) {
      wx.showToast({ title: "只能维护自己上报的信息", icon: "none" });
      return;
    }
    this._needsReload = true;
    wx.navigateTo({ url: `/pages/add/add?id=${lot.id}` });
  },

  async vote(event) {
    const voteValue = event.currentTarget.dataset.vote;
    const lot = this.data.lot;
    if (!lot) return;
    if (voteValue === this.data.userVote) {
      wx.showToast({ title: "已经评价过了", icon: "none" });
      return;
    }

    if (lot.canEdit) {
      wx.showToast({ title: "自己上报的信息不能评价", icon: "none" });
      return;
    }

    if (!getLoggedInUser()) {
      wx.showToast({ title: "请先登录再评价", icon: "none" });
      return;
    }

    try {
      await asyncVoteParkingLot(lot.id, voteValue);
      app.globalData.parkingLotsDirty = true;
      const previousVote = this.data.userVote;
      const counts = { up: this.data.voteUp, down: this.data.voteDown };
      if (previousVote && counts[previousVote] > 0) counts[previousVote] -= 1;
      counts[voteValue] += 1;
      this.setData({
        userVote: voteValue,
        voteUp: counts.up,
        voteDown: counts.down,
        upVoteClass: voteValue === "up" ? "is-active" : "",
        downVoteClass: voteValue === "down" ? "is-active" : ""
      });
      wx.showToast({ title: "已更新评价", icon: "success" });
    } catch (error) {
      console.error("Vote failed:", error.message);
      wx.showToast({ title: "评价失败，请检查网络", icon: "none" });
    }
  },

  copyLocation() {
    const lot = this.data.lot;
    if (!lot) return;
    const text = buildCopiedLocationText(lot);

    wx.setClipboardData({
      data: text,
      success() { wx.showToast({ title: "已复制", icon: "success" }); }
    });
  },

  previewEvidence(event) {
    const index = Number(event.currentTarget.dataset.index) || 0;
    const urls = this.data.evidencePhotos.map((photo) => photo.uploadedUrl || photo.path);
    wx.previewImage({ current: urls[index], urls });
  },

  onShareAppMessage() {
    const lot = this.data.lot;
    return {
      title: lot ? `${lot.name} 停车费用参考` : "停车场费用参考",
      path: lot
        ? `/pages/detail/detail?id=${lot.id}&duration=${app.globalData.durationMinutes}`
        : "/pages/index/index"
    };
  }
});
