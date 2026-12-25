const crypto = require("crypto");

// 个人口令登录：没有 Apple / 微信登录资质时，给 App 主人自己用的登录方式。
// 服务器配置 PERSONAL_LOGIN_PASSPHRASE 后才开启；所有用这个口令登录的设备都是同一个账号。
const PERSONAL_OPENID = "personal:owner";
const MIN_PASSPHRASE_LENGTH = 16;
const MAX_FAILURES = 5;
const FAILURE_WINDOW_MS = 15 * 60 * 1000;

function codedError(message, code) {
  const error = new Error(message);
  error.code = code;
  return error;
}

function digest(value) {
  return crypto.createHash("sha256").update(String(value), "utf8").digest();
}

// 服务只监听 127.0.0.1，外网请求都经过 Caddy。X-Forwarded-For 的最后一段是 Caddy 看到的真实来源，
// 前面的部分可能是客户端自己写的，不能用。
function clientAddress(req) {
  const forwarded = String((req.headers && req.headers["x-forwarded-for"]) || "").split(",").pop().trim();
  return forwarded || (req.socket && req.socket.remoteAddress) || "unknown";
}

function createPersonalAuth(options) {
  const { env = process.env, now = Date.now } = options || {};
  const passphrase = String(env.PERSONAL_LOGIN_PASSPHRASE || "").trim();
  const failures = new Map();

  function recentFailures(address) {
    const since = now() - FAILURE_WINDOW_MS;
    failures.forEach((times, key) => {
      const recent = times.filter((time) => time > since);
      if (recent.length) failures.set(key, recent);
      else failures.delete(key);
    });
    return failures.get(address) || [];
  }

  // 口令正确时返回登录用的 openid，否则抛出带 code 的错误。
  function verify(input, address) {
    if (!passphrase) {
      throw codedError("PERSONAL_LOGIN_PASSPHRASE is not set", "LOGIN_NOT_CONFIGURED");
    }
    if (passphrase.length < MIN_PASSPHRASE_LENGTH) {
      throw codedError(`PERSONAL_LOGIN_PASSPHRASE must be at least ${MIN_PASSPHRASE_LENGTH} characters`, "LOGIN_NOT_CONFIGURED");
    }
    const recent = recentFailures(address);
    if (recent.length >= MAX_FAILURES) {
      throw codedError("too many failed personal logins", "LOGIN_RATE_LIMITED");
    }
    if (!crypto.timingSafeEqual(digest(String(input).trim()), digest(passphrase))) {
      failures.set(address, [...recent, now()]);
      throw codedError("personal passphrase mismatch", "PASSPHRASE_INVALID");
    }
    failures.delete(address);
    return PERSONAL_OPENID;
  }

  return { verify };
}

module.exports = {
  MAX_FAILURES,
  PERSONAL_OPENID,
  clientAddress,
  createPersonalAuth
};
