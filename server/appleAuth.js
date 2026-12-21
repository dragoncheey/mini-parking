// 通过 Apple 登录（iOS App）。
//
// 1. App 用 Sign in with Apple 拿到 identityToken（JWT，RS256），连同生成它时用的原始 nonce 发给 /api/auth/apple。
// 2. 服务端用 Apple 公钥（https://appleid.apple.com/auth/keys）验签，校验 iss / aud（App 的 Bundle ID）/ exp / nonce。
// 3. 用户 ID 取 token 里的 sub，存成 openid = "apple:<sub>"，和微信用户的 openid 不会冲突。
//
// 注销账号时，App 会让用户再确认一次 Apple 登录，把新的 authorizationCode 发过来；
// 配好 APPLE_TEAM_ID / APPLE_KEY_ID / APPLE_PRIVATE_KEY 时，服务端用它换 token 并调用 Apple 的 revoke 接口，
// 撤销 App 的 Apple 登录授权（App Store 对支持 Apple 登录的 App 的要求）。
const crypto = require("crypto");

const APPLE_ISSUER = "https://appleid.apple.com";
const APPLE_KEYS_URL = "https://appleid.apple.com/auth/keys";
const APPLE_TOKEN_URL = "https://appleid.apple.com/auth/token";
const APPLE_REVOKE_URL = "https://appleid.apple.com/auth/revoke";
const KEYS_CACHE_MS = 6 * 60 * 60 * 1000;
const CLOCK_SKEW_SECONDS = 300;
const APPLE_OPENID_PREFIX = "apple:";

function codedError(message, code) {
  const error = new Error(message);
  error.code = code;
  return error;
}

function invalidToken(message) {
  return codedError(message, "APPLE_TOKEN_INVALID");
}

function parseAudiences(env) {
  return String(env.APPLE_BUNDLE_ID || "")
    .split(",")
    .map((item) => item.trim())
    .filter(Boolean);
}

function decodeSegment(segment) {
  return JSON.parse(Buffer.from(segment, "base64url").toString("utf8"));
}

function decodeJwt(token) {
  const parts = String(token || "").split(".");
  if (parts.length !== 3 || parts.some((part) => !part)) {
    throw invalidToken("malformed identity token");
  }
  try {
    return {
      header: decodeSegment(parts[0]),
      payload: decodeSegment(parts[1]),
      signingInput: `${parts[0]}.${parts[1]}`,
      signature: Buffer.from(parts[2], "base64url")
    };
  } catch (error) {
    throw invalidToken("malformed identity token");
  }
}

function sha256Hex(value) {
  return crypto.createHash("sha256").update(String(value)).digest("hex");
}

// .env 里私钥常写成一行，换行用 \n 表示。
function normalizePrivateKey(value) {
  return String(value || "").replace(/\\n/g, "\n").trim();
}

function createAppleAuth(options) {
  const settings = options || {};
  const env = settings.env || process.env;
  const fetchImpl = settings.fetch || (typeof fetch === "function" ? fetch : null);
  const now = settings.now || (() => Date.now());
  let cachedKeys = null;
  let cachedAt = 0;

  function isConfigured() {
    return parseAudiences(env).length > 0 && Boolean(fetchImpl);
  }

  function isRevokeConfigured() {
    return isConfigured() && Boolean(env.APPLE_TEAM_ID && env.APPLE_KEY_ID && env.APPLE_PRIVATE_KEY);
  }

  async function fetchKeys(force) {
    if (!force && cachedKeys && now() - cachedAt < KEYS_CACHE_MS) return cachedKeys;
    const response = await fetchImpl(APPLE_KEYS_URL);
    if (!response.ok) {
      throw codedError(`apple keys request failed: ${response.status}`, "APPLE_KEYS_UNAVAILABLE");
    }
    const body = await response.json();
    cachedKeys = Array.isArray(body && body.keys) ? body.keys : [];
    cachedAt = now();
    return cachedKeys;
  }

  async function findKey(kid) {
    let key = (await fetchKeys(false)).find((item) => item.kid === kid);
    if (!key) {
      // Apple 会轮换公钥：缓存里没有就强制刷新一次。
      key = (await fetchKeys(true)).find((item) => item.kid === kid);
    }
    return key || null;
  }

  // 返回 { sub, email }；任何一项校验不通过都抛 APPLE_TOKEN_INVALID。
  async function verifyIdentityToken(identityToken, verifyOptions) {
    if (!isConfigured()) {
      throw codedError("apple login is not configured", "LOGIN_NOT_CONFIGURED");
    }
    const { header, payload, signingInput, signature } = decodeJwt(identityToken);
    if (header.alg !== "RS256" || !header.kid) {
      throw invalidToken("unsupported identity token algorithm");
    }

    const jwk = await findKey(header.kid);
    if (!jwk) throw invalidToken("unknown identity token key");
    const publicKey = crypto.createPublicKey({ key: jwk, format: "jwk" });
    if (!crypto.verify("RSA-SHA256", Buffer.from(signingInput), publicKey, signature)) {
      throw invalidToken("identity token signature mismatch");
    }

    if (payload.iss !== APPLE_ISSUER) throw invalidToken("identity token issuer mismatch");
    const audiences = Array.isArray(payload.aud) ? payload.aud : [payload.aud];
    const allowed = parseAudiences(env);
    if (!audiences.some((aud) => allowed.includes(aud))) throw invalidToken("identity token audience mismatch");

    const nowSeconds = Math.floor(now() / 1000);
    if (!Number.isFinite(Number(payload.exp)) || Number(payload.exp) <= nowSeconds) {
      throw invalidToken("identity token expired");
    }
    if (Number.isFinite(Number(payload.iat)) && Number(payload.iat) > nowSeconds + CLOCK_SKEW_SECONDS) {
      throw invalidToken("identity token issued in the future");
    }

    // App 发起登录时把 sha256(原始 nonce) 交给 Apple，token 里带的是这个哈希；防止 token 被截获后重放。
    const rawNonce = verifyOptions && verifyOptions.nonce;
    if (!rawNonce || !payload.nonce || sha256Hex(rawNonce) !== payload.nonce) {
      throw invalidToken("identity token nonce mismatch");
    }

    if (!payload.sub) throw invalidToken("identity token missing subject");
    return { sub: String(payload.sub), email: payload.email || "" };
  }

  function buildClientSecret() {
    const issuedAt = Math.floor(now() / 1000);
    const header = { alg: "ES256", kid: env.APPLE_KEY_ID };
    const claims = {
      iss: env.APPLE_TEAM_ID,
      iat: issuedAt,
      exp: issuedAt + 300,
      aud: APPLE_ISSUER,
      sub: parseAudiences(env)[0]
    };
    const encode = (value) => Buffer.from(JSON.stringify(value)).toString("base64url");
    const signingInput = `${encode(header)}.${encode(claims)}`;
    const signature = crypto.sign("sha256", Buffer.from(signingInput), {
      key: normalizePrivateKey(env.APPLE_PRIVATE_KEY),
      dsaEncoding: "ieee-p1363"
    });
    return `${signingInput}.${signature.toString("base64url")}`;
  }

  async function postForm(url, fields) {
    return fetchImpl(url, {
      method: "POST",
      headers: { "content-type": "application/x-www-form-urlencoded" },
      body: new URLSearchParams(fields).toString()
    });
  }

  // 用注销前新拿到的 authorizationCode 换 token，再撤销。返回是否撤销成功；没配置时返回 false。
  async function revokeAuthorization(authorizationCode) {
    if (!isRevokeConfigured() || !authorizationCode) return false;
    const clientId = parseAudiences(env)[0];
    const clientSecret = buildClientSecret();
    const tokenResponse = await postForm(APPLE_TOKEN_URL, {
      client_id: clientId,
      client_secret: clientSecret,
      code: authorizationCode,
      grant_type: "authorization_code"
    });
    if (!tokenResponse.ok) {
      throw codedError(`apple token exchange failed: ${tokenResponse.status}`, "APPLE_REVOKE_FAILED");
    }
    const tokens = await tokenResponse.json();
    const token = tokens.refresh_token || tokens.access_token;
    if (!token) throw codedError("apple token exchange returned no token", "APPLE_REVOKE_FAILED");

    const revokeResponse = await postForm(APPLE_REVOKE_URL, {
      client_id: clientId,
      client_secret: clientSecret,
      token,
      token_type_hint: tokens.refresh_token ? "refresh_token" : "access_token"
    });
    if (!revokeResponse.ok) {
      throw codedError(`apple revoke failed: ${revokeResponse.status}`, "APPLE_REVOKE_FAILED");
    }
    return true;
  }

  return {
    isConfigured,
    isRevokeConfigured,
    verifyIdentityToken,
    revokeAuthorization
  };
}

function appleOpenid(sub) {
  return `${APPLE_OPENID_PREFIX}${sub}`;
}

module.exports = {
  APPLE_ISSUER,
  APPLE_OPENID_PREFIX,
  appleOpenid,
  createAppleAuth,
  sha256Hex
};
