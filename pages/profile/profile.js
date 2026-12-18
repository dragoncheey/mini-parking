const {
  getLoggedInUser,
  asyncGetUserVehicles,
  getCurrentVehicleId
} = require("../../utils/storage");
const api = require("../../utils/api");
const { showErrorModal } = require("../../utils/error");

const LOGIN_KEY = "parkingLoginState";
const CURRENT_USER_KEY = "parkingCurrentUser";
const CURRENT_VEHICLE_KEY = "parkingCurrentVehicleId";

function guestUser() {
  return {
    nickname: "未登录",
    avatarUrl: "",
    avatarText: "我"
  };
}

Page({
  data: {
    isLoggedIn: false,
    user: guestUser(),
    vehicleCount: 0,
    currentVehicleText: "暂未设置",
    loading: false
  },

  onShow() {
    this.refresh();
  },

  async refresh() {
    const user = getLoggedInUser();
    if (!user) {
      this.setData({
        isLoggedIn: false,
        user: guestUser(),
        vehicleCount: 0,
        currentVehicleText: "登录后设置"
      });
      return;
    }

    this.setData({
      isLoggedIn: true,
      user: {
        ...user,
        avatarText: user.avatarText || (user.nickname || "我").slice(0, 1)
      }
    });

    try {
      const vehicles = await asyncGetUserVehicles();
      const currentId = getCurrentVehicleId();
      const currentVehicle = vehicles.find((item) => `${item.id}` === `${currentId}`) || vehicles[0] || null;
      this.setData({
        vehicleCount: vehicles.length,
        currentVehicleText: currentVehicle ? currentVehicle.plateNumber : "暂未设置"
      });
    } catch (error) {
      console.error("profile vehicles error:", error.message);
      this.setData({ vehicleCount: 0, currentVehicleText: "加载失败" });
    }
  },

  login() {
    this.authenticate();
  },

  async authenticate() {
    this.setData({ loading: true });
    try {
      const loginCode = await new Promise((resolve, reject) => {
        wx.login({
          success: (res) => res.code ? resolve(res.code) : reject(new Error("登录凭证为空")),
          fail: reject
        });
      });
      const loginResult = await api.login(loginCode, {});
      api.setToken(loginResult.token);
      getApp().globalData.authToken = loginResult.token;

      const responseUser = loginResult.user || {};
      const hasNickname = Boolean(responseUser.nickname);
      this.saveLocalUser({
        id: responseUser.openid || responseUser.id || "",
        nickname: responseUser.nickname || "停车用户",
        avatarUrl: responseUser.avatar_url || responseUser.avatarUrl || "",
        createdAt: Date.now()
      });
      wx.setStorageSync(LOGIN_KEY, { loggedAt: Date.now() });
      await this.refresh();
      wx.showToast({
        title: hasNickname ? "已登录" : "已登录，点头像和昵称完善资料",
        icon: hasNickname ? "success" : "none"
      });
    } catch (error) {
      console.error("profile login error:", error.message);
      showErrorModal("登录失败", error, "登录失败，请检查网络后重试。");
    } finally {
      this.setData({ loading: false });
    }
  },

  saveLocalUser(patch) {
    let current = {};
    try {
      current = wx.getStorageSync(CURRENT_USER_KEY) || {};
    } catch (error) {
      current = {};
    }
    const nickname = patch.nickname || current.nickname || "停车用户";
    const nextUser = {
      ...current,
      ...patch,
      nickname,
      avatarText: nickname.slice(0, 1),
      avatarColor: current.avatarColor || "#1a7f64"
    };
    wx.setStorageSync(CURRENT_USER_KEY, nextUser);
    return nextUser;
  },

  // 微信头像昵称填写能力：头像是本地临时文件，需要先上传再保存地址。
  async onChooseAvatar(event) {
    const avatarPath = event.detail && event.detail.avatarUrl;
    if (!avatarPath || !this.data.isLoggedIn) return;
    wx.showLoading({ title: "上传头像" });
    try {
      const upload = await api.uploadImage(avatarPath);
      const avatarUrl = upload && (upload.uploadedUrl || upload.url);
      if (!avatarUrl) throw new Error("头像上传失败");
      await this.saveProfile({ avatarUrl });
      wx.showToast({ title: "头像已更新", icon: "success" });
    } catch (error) {
      console.error("update avatar error:", error.message);
      if (!error.sessionExpired) wx.showToast({ title: "头像更新失败", icon: "none" });
    } finally {
      wx.hideLoading();
    }
  },

  async onNicknameBlur(event) {
    const nickname = String((event.detail && event.detail.value) || "").trim();
    if (!this.data.isLoggedIn || !nickname || nickname === this.data.user.nickname) return;
    try {
      await this.saveProfile({ nickname });
      wx.showToast({ title: "昵称已更新", icon: "success" });
    } catch (error) {
      console.error("update nickname error:", error.message);
      if (!error.sessionExpired) wx.showToast({ title: "昵称更新失败", icon: "none" });
      this.setData({ "user.nickname": this.data.user.nickname });
    }
  },

  async saveProfile(profile) {
    const user = await api.updateProfile(profile);
    this.saveLocalUser({
      nickname: (user && user.nickname) || profile.nickname,
      avatarUrl: (user && (user.avatar_url || user.avatarUrl)) || profile.avatarUrl
    });
    await this.refresh();
  },

  logout() {
    wx.showModal({
      title: "退出当前账号？",
      content: "退出后本机将清除登录状态，云端车辆和上报数据不会被删除。",
      confirmText: "退出",
      confirmColor: "#9b4e34",
      success: (res) => {
        if (!res.confirm) return;
        api.clearToken();
        wx.removeStorageSync(LOGIN_KEY);
        wx.removeStorageSync(CURRENT_USER_KEY);
        wx.removeStorageSync(CURRENT_VEHICLE_KEY);
        const app = getApp();
        app.globalData.authToken = "";
        app.globalData.currentVehicle = null;
        this.refresh();
        wx.showToast({ title: "已退出", icon: "success" });
      }
    });
  },

  goVehicles() {
    if (!this.data.isLoggedIn) {
      wx.showToast({ title: "请先登录", icon: "none" });
      return;
    }
    wx.navigateTo({ url: "/pages/vehicles/vehicles" });
  },

  goAdd() {
    if (!this.data.isLoggedIn) {
      wx.showToast({ title: "请先登录", icon: "none" });
      return;
    }
    wx.navigateTo({ url: "/pages/add/add" });
  },

  goHome() {
    if (getCurrentPages().length > 1) {
      wx.navigateBack();
      return;
    }
    wx.reLaunch({ url: "/pages/index/index" });
  }
});
