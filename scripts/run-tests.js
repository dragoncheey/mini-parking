const assert = require("assert");
const fs = require("fs");
const path = require("path");
const { seedParkingLots } = require("../data/seedParking");
const { calculateParkingFee, calculateParkingFeeForVehicle } = require("../utils/pricing");
const {
  buildRecommendationSummary,
  paginateRecommendations,
  recommendParkingLots,
  sortRecommendationsByMode
} = require("../utils/recommendation");
const { buildMockRecognition, normalizeRecognition, parseJsonFromText } = require("../utils/recognition");
const { recognizeWithSenseNovaApi } = require("../server/modelClient");
const { decodeToken, extractOpenid, generateToken } = require("../server/auth");
const db = require("../server/db");
const { normalizeParkingLot } = require("../utils/storage");

const LEGACY_POI_KEY = "amap" + "PoiId";

function readProjectFile(filePath) {
  return fs.readFileSync(path.join(__dirname, "..", filePath), "utf8");
}

function testPricing() {
  assert.strictEqual(calculateParkingFee(60, seedParkingLots[0].pricing), 0);
  assert.strictEqual(calculateParkingFee(180, seedParkingLots[0].pricing), 10);
  assert.strictEqual(calculateParkingFee(180, seedParkingLots[1].pricing), 15);
  assert.strictEqual(calculateParkingFeeForVehicle(180, seedParkingLots[1].pricing, "new_energy"), 6);
  assert.strictEqual(calculateParkingFeeForVehicle(60, seedParkingLots[1].pricing, "new_energy"), 0);
  assert.strictEqual(calculateParkingFeeForVehicle(60, seedParkingLots[1].pricing, "fuel"), 3);
  assert.strictEqual(calculateParkingFee(180, seedParkingLots[3].pricing), 22);
  assert.strictEqual(calculateParkingFee(180, seedParkingLots[4].pricing), 20);
  assert.strictEqual(calculateParkingFee(1500, seedParkingLots[4].pricing), 40);
  assert.strictEqual(calculateParkingFee(180, {
    chargeType: "flat",
    flatDurationMinutes: 1440,
    flatPrice: 10,
    flatRepeat: false
  }), 10);
}

function testRecommendation() {
  const destination = {
    latitude: 31.23041,
    longitude: 121.4737
  };
  const oneHour = recommendParkingLots({
    lots: seedParkingLots,
    durationMinutes: 60,
    destination,
    searchRadiusMeters: 3000
  });
  const threeHours = recommendParkingLots({
    lots: seedParkingLots,
    durationMinutes: 180,
    destination,
    searchRadiusMeters: 3000
  });
  const farAway = recommendParkingLots({
    lots: seedParkingLots,
    durationMinutes: 180,
    destination: {
      latitude: 40,
      longitude: 116
    },
    searchRadiusMeters: 3000
  });
  const newEnergyThreeHours = recommendParkingLots({
    lots: seedParkingLots,
    durationMinutes: 180,
    destination,
    searchRadiusMeters: 3000,
    vehicleType: "new_energy"
  });

  assert.strictEqual(oneHour[0].id, "mall-free-60");
  assert.strictEqual(oneHour[0].fee, 0);
  assert.strictEqual(threeHours[0].id, "mall-free-60");
  assert.strictEqual(threeHours[0].fee, 10);
  assert.strictEqual(newEnergyThreeHours.find((item) => item.id === "office-half-hour").fee, 6);
  assert.strictEqual(farAway.length, 0);
  assert.ok(oneHour.every((item) => item.tags.every((tag) => !/车位|余位|满位/.test(tag))));
  assert.doesNotMatch(buildRecommendationSummary(threeHours), /车位|余位/);
}

function testRecommendationSortingAndPaging() {
  const recommendations = [
    { id: "balanced", score: 1, fee: 12, distanceMeters: 300, walkingMinutes: 4 },
    { id: "cheap-far", score: 6, fee: 4, distanceMeters: 900, walkingMinutes: 12 },
    { id: "close-expensive", score: 5, fee: 16, distanceMeters: 120, walkingMinutes: 2 },
    { id: "cheap-close", score: 7, fee: 4, distanceMeters: 240, walkingMinutes: 3 }
  ];

  assert.deepStrictEqual(
    sortRecommendationsByMode(recommendations, "comprehensive").map((item) => item.id),
    ["balanced", "close-expensive", "cheap-far", "cheap-close"]
  );
  assert.deepStrictEqual(
    sortRecommendationsByMode(recommendations, "distance").map((item) => item.id),
    ["close-expensive", "cheap-close", "balanced", "cheap-far"]
  );
  assert.deepStrictEqual(
    sortRecommendationsByMode(recommendations, "price").map((item) => item.id),
    ["cheap-close", "cheap-far", "balanced", "close-expensive"]
  );

  const manyRecommendations = Array.from({ length: 23 }, (_, index) => ({ id: `lot-${index + 1}` }));
  const firstPage = paginateRecommendations(manyRecommendations, 10, 10);
  const thirdPage = paginateRecommendations(manyRecommendations, 30, 10);

  assert.strictEqual(firstPage.items.length, 10);
  assert.strictEqual(firstPage.hasMore, true);
  assert.strictEqual(thirdPage.items.length, 23);
  assert.strictEqual(thirdPage.hasMore, false);
}

function testRecognitionParsing() {
  const parsed = parseJsonFromText("```json\n{\"name\":\"测试停车场\",\"pricing\":{\"freeMinutes\":30}}\n```");
  const normalized = normalizeRecognition(parsed);
  const mock = buildMockRecognition({
    form: {
      name: "测试停车场",
      address: "测试路 1 号",
      latitude: "31.1",
      longitude: "121.1"
    },
    textHint: "1 小时免费，之后每小时 5 元，封顶 40 元"
  });

  assert.strictEqual(normalized.name, "测试停车场");
  assert.strictEqual(normalized.pricing.freeMinutes, 30);
  assert.strictEqual(Object.prototype.hasOwnProperty.call(normalized.location, LEGACY_POI_KEY), false);
  assert.strictEqual(mock.pricing.freeMinutes, 60);
  assert.strictEqual(mock.pricing.chargeType, "hourly");
  assert.strictEqual(mock.pricing.billingUnitMinutes, 60);
  assert.strictEqual(mock.pricing.unitPrice, 5);
  assert.strictEqual(mock.pricing.maxDailyPrice, 40);

  const tariffBoardText = normalizeRecognition({
    name: "Xx小区停车场",
    pricing: {
      chargeType: "hourly",
      freeMinutes: 30,
      billingUnitMinutes: 30,
      unitPrice: 5,
      maxDailyPrice: 15,
      collectionMode: "进场取卡，离场读卡",
      tariffBoard: {
        pricingMethod: "政府指导价",
        operatorName: "深圳市某物业管理有限公司",
        complaintPhone: "12358",
        vehicleRows: [
          {
            label: "小车",
            temporaryText: "30分钟5元",
            overnightPrice: 15,
            monthlyPrice: 180
          }
        ]
      },
      pricingByVehicle: {
        new_energy: {
          freeMinutes: 120
        }
      }
    },
    confidence: 88
  });
  assert.strictEqual(tariffBoardText.pricing.chargeType, "hourly");
  assert.strictEqual(tariffBoardText.pricing.freeMinutes, 30);
  assert.strictEqual(tariffBoardText.pricing.maxDailyPrice, 15);
  assert.strictEqual(tariffBoardText.pricing.collectionMode, undefined);
  assert.strictEqual(tariffBoardText.pricing.tariffBoard, undefined);
  assert.strictEqual(tariffBoardText.pricing.pricingByVehicle.new_energy.freeMinutes, 120);

  const flatMock = buildMockRecognition({
    form: {
      name: "一次性停车场",
      address: "测试路 3 号"
    },
    textHint: "自动闸机收费，24小时10元，超过24小时重复计费，投诉电话 12358"
  });
  assert.strictEqual(flatMock.pricing.chargeType, "flat");
  assert.strictEqual(flatMock.pricing.flatDurationMinutes, 1440);
  assert.strictEqual(flatMock.pricing.flatPrice, 10);
  assert.strictEqual(flatMock.pricing.flatRepeat, true);
  assert.strictEqual(flatMock.pricing.collectionMode, undefined);
}

function withAuthEnv(values, fn) {
  const previous = {};
  Object.keys(values).forEach((key) => {
    previous[key] = process.env[key];
    if (values[key] === undefined) {
      delete process.env[key];
    } else {
      process.env[key] = values[key];
    }
  });

  const restore = () => {
    Object.keys(values).forEach((key) => {
      if (previous[key] === undefined) {
        delete process.env[key];
      } else {
        process.env[key] = previous[key];
      }
    });
  };

  try {
    const result = fn();
    if (result && typeof result.then === "function") {
      return result.finally(restore);
    }
    restore();
    return result;
  } catch (error) {
    restore();
    throw error;
  }
}

function testServerAuthHelpers() {
  withAuthEnv({
    AUTH_TOKEN_SECRET: "test-secret-for-hmac",
    AUTH_TOKEN_TTL_SECONDS: "60"
  }, () => {
    const token = generateToken("openid_1", { nowMs: 1_700_000_000_000 });
    assert.strictEqual(
      extractOpenid({ headers: { authorization: `Bearer ${token}` } }, { nowMs: 1_700_000_001_000 }),
      "openid_1"
    );
    assert.strictEqual(decodeToken(token, { nowMs: 1_700_000_001_000 }).openid, "openid_1");
    assert.strictEqual(extractOpenid({ headers: {} }), null);

    const tampered = token.replace(/.$/, token.endsWith("a") ? "b" : "a");
    assert.strictEqual(extractOpenid({ headers: { authorization: `Bearer ${tampered}` } }), null);

    const expired = generateToken("openid_2", {
      nowMs: 1_700_000_000_000,
      ttlSeconds: 1
    });
    assert.strictEqual(
      extractOpenid({ headers: { authorization: `Bearer ${expired}` } }, { nowMs: 1_700_000_002_000 }),
      null
    );
  });

  withAuthEnv({
    NODE_ENV: "production",
    AUTH_TOKEN_SECRET: undefined
  }, () => {
    assert.throws(
      () => generateToken("openid_3"),
      /AUTH_TOKEN_SECRET is required/
    );
  });
}

function requestNodeServer(server, options, body) {
  return new Promise((resolve, reject) => {
    const { Readable } = require("stream");
    const headers = {};
    Object.entries(options.headers || {}).forEach(([key, value]) => {
      headers[key.toLowerCase()] = value;
    });
    const payload = body
      ? [Buffer.isBuffer(body) ? body : Buffer.from(String(body))]
      : [];
    const req = Readable.from(payload);
    req.method = options.method || "GET";
    req.url = options.path;
    req.headers = headers;

    const chunks = [];
    const res = {
      statusCode: 200,
      headers: {},
      writeHead(statusCode, responseHeaders) {
        this.statusCode = statusCode;
        this.headers = responseHeaders || {};
      },
      write(chunk) {
        chunks.push(Buffer.isBuffer(chunk) ? chunk : Buffer.from(String(chunk)));
      },
      end(chunk) {
        if (chunk) {
          chunks.push(Buffer.isBuffer(chunk) ? chunk : Buffer.from(String(chunk)));
        }
        const text = Buffer.concat(chunks).toString("utf8");
        try {
          resolve({
            statusCode: this.statusCode,
            data: text ? JSON.parse(text) : {}
          });
        } catch (error) {
          reject(error);
        }
      }
    };

    server.emit("request", req, res);
  });
}

async function testServerRoutesRequireAuthAndLimitMultipart() {
  const { createAppServer } = require("../server/index");
  await withAuthEnv({
    AUTH_TOKEN_SECRET: "test-secret-for-hmac",
    AUTH_TOKEN_TTL_SECONDS: "60"
  }, async () => {
    const recognition = await requestNodeServer(
      createAppServer(),
      {
        path: "/api/recognize-parking",
        method: "POST",
        headers: { "content-type": "application/json" }
      },
      JSON.stringify({ photos: [] })
    );
    assert.strictEqual(recognition.statusCode, 401);
    assert.strictEqual(recognition.data.code, "UNAUTHORIZED");

    const token = generateToken("openid_1");
    const boundary = "----parking-where-test-boundary";
    const largeBody = Buffer.concat([
      Buffer.from(`--${boundary}\r\nContent-Disposition: form-data; name="file"; filename="large.jpg"\r\nContent-Type: image/jpeg\r\n\r\n`),
      Buffer.alloc(8 * 1024 * 1024 + 1, "x"),
      Buffer.from(`\r\n--${boundary}--\r\n`)
    ]);
    const upload = await requestNodeServer(
      createAppServer(),
      {
        path: "/api/upload",
        method: "POST",
        headers: {
          authorization: `Bearer ${token}`,
          "content-type": `multipart/form-data; boundary=${boundary}`,
          "content-length": largeBody.length
        }
      },
      largeBody
    );
    assert.strictEqual(upload.statusCode, 413);
    assert.strictEqual(upload.data.code, "BODY_TOO_LARGE");
  });
}

async function testSupabaseStorageUpload() {
  const originalBucket = process.env.SUPABASE_STORAGE_BUCKET;
  process.env.SUPABASE_STORAGE_BUCKET = "test-evidence";
  const calls = [];
  const mockSupabase = {
    storage: {
      async listBuckets() {
        calls.push(["listBuckets"]);
        return { data: [], error: null };
      },
      async createBucket(name, options) {
        calls.push(["createBucket", name, options.public, options.fileSizeLimit]);
        return { data: {}, error: null };
      },
      from(bucket) {
        return {
          async upload(objectPath, buffer, options) {
            calls.push(["upload", bucket, objectPath, buffer.toString("utf8"), options.contentType]);
            return { data: { path: objectPath }, error: null };
          },
          getPublicUrl(objectPath) {
            calls.push(["getPublicUrl", bucket, objectPath]);
            return {
              data: {
                publicUrl: `https://example.supabase.co/storage/v1/object/public/${bucket}/${objectPath}`
              }
            };
          }
        };
      }
    }
  };

  db.resetSupabaseForTests(mockSupabase);
  try {
    const result = await db.uploadEvidencePhoto({
      buffer: Buffer.from("jpg"),
      filename: "photo.jpeg",
      mediaType: "image/jpeg"
    });

    assert.strictEqual(result.storageBucket, "test-evidence");
    assert.match(result.storagePath, /^evidence\/\d{4}\/\d{2}\/\d+-[a-f0-9]+\.jpg$/);
    assert.strictEqual(result.url, result.uploadedUrl);
    assert.match(result.url, /^https:\/\/example\.supabase\.co\/storage\/v1\/object\/public\/test-evidence\/evidence\//);
    assert.deepStrictEqual(calls[0], ["listBuckets"]);
    assert.deepStrictEqual(calls[1], ["createBucket", "test-evidence", true, "10MB"]);
    assert.strictEqual(calls[2][0], "upload");
    assert.strictEqual(calls[2][1], "test-evidence");
    assert.strictEqual(calls[2][3], "jpg");
    assert.strictEqual(calls[2][4], "image/jpeg");
  } finally {
    db.resetSupabaseForTests();
    if (originalBucket === undefined) {
      delete process.env.SUPABASE_STORAGE_BUCKET;
    } else {
      process.env.SUPABASE_STORAGE_BUCKET = originalBucket;
    }
  }
}

function testUnknownPricingIsNotFree() {
  const { isPricingKnown, describePricing } = require("../utils/pricing");
  assert.strictEqual(isPricingKnown({}), false);
  assert.strictEqual(isPricingKnown(null), false);
  assert.strictEqual(isPricingKnown({ chargeType: "hourly", billingUnitMinutes: 60 }), false);
  assert.strictEqual(isPricingKnown({ chargeType: "flat", flatDurationMinutes: 1440 }), false);
  assert.strictEqual(isPricingKnown({ chargeType: "hourly", unitPrice: 0 }), true);
  assert.strictEqual(isPricingKnown({ chargeType: "flat", flatPrice: 10 }), true);
  assert.strictEqual(isPricingKnown({ ladder: [{ untilMinutes: 60, billingUnitMinutes: 60 }] }), false);
  assert.strictEqual(isPricingKnown({ ladder: [{ billingUnitMinutes: 60, unitPrice: 4 }] }), true);
  // 新能源覆盖规则只改免费时长时，价格仍继承基础规则
  assert.strictEqual(isPricingKnown({ unitPrice: 5, pricingByVehicle: { new_energy: { freeMinutes: 120 } } }, "new_energy"), true);
  assert.match(describePricing({}), /待补充/);

  const now = new Date().toISOString();
  const lot = (id, pricing, latOffset, confidence) => ({
    id,
    name: id,
    location: { latitude: 31 + latOffset, longitude: 121 },
    pricing,
    confidence,
    updatedAt: now
  });
  const recommendations = recommendParkingLots({
    lots: [
      lot("no-price", {}, 0, 60),
      lot("five", { chargeType: "hourly", billingUnitMinutes: 60, unitPrice: 5 }, 0.002, 60),
      lot("explicit-free", { chargeType: "hourly", unitPrice: 0 }, 0.004, 60),
      lot("downvoted", { chargeType: "flat", flatPrice: 20 }, 0.001, 55)
    ],
    durationMinutes: 120,
    destination: { latitude: 31, longitude: 121 }
  });
  const byId = Object.fromEntries(recommendations.map((item) => [item.id, item]));

  assert.strictEqual(byId["no-price"].priceKnown, false);
  assert.strictEqual(byId["no-price"].fee, null);
  assert.strictEqual(byId["no-price"].feeText, "价格待补充");
  assert.ok(byId["no-price"].tags.includes("价格待补充"));
  assert.ok(!byId["no-price"].tags.includes("当前时长免费"));
  assert.strictEqual(recommendations[recommendations.length - 1].id, "no-price");
  assert.strictEqual(byId["explicit-free"].feeText, "免费");

  const byPrice = sortRecommendationsByMode(recommendations, "price").map((item) => item.id);
  assert.deepStrictEqual(byPrice, ["explicit-free", "five", "downvoted", "no-price"]);

  // 初始可信度（60）不提示复核，被踩过（< 60）才提示
  assert.ok(!byId.five.tags.includes("建议复核"));
  assert.ok(byId.downvoted.tags.includes("建议复核"));
}

function testMockLoginOnlyOutsideProduction() {
  const { isMockLoginAllowed } = require("../server/index");
  assert.strictEqual(isMockLoginAllowed({ NODE_ENV: "production" }), false);
  assert.strictEqual(isMockLoginAllowed({ NODE_ENV: "production", ALLOW_MOCK_LOGIN: "1" }), true);
  assert.strictEqual(isMockLoginAllowed({ NODE_ENV: "development" }), true);
  assert.strictEqual(isMockLoginAllowed({}), true);
}

async function testDevelopmentLoginRoute() {
  const { createAppServer } = require("../server/index");
  const login = () => requestNodeServer(
    createAppServer(),
    { path: "/api/login", method: "POST", headers: { "content-type": "application/json" } },
    JSON.stringify({ code: "dev-user" })
  );
  const fake = createFakeSupabase({ users: [] });
  db.resetSupabaseForTests(fake.client);
  try {
    const base = { AUTH_TOKEN_SECRET: "test-secret-for-hmac", ALLOW_MOCK_LOGIN: undefined };
    // 生产环境一律拒绝，也不会建用户；残留的微信配置不起作用
    await withAuthEnv({ ...base, NODE_ENV: "production", WX_APPID: "wx-old", WX_APP_SECRET: "old" }, async () => {
      const response = await login();
      assert.strictEqual(response.statusCode, 503);
      assert.strictEqual(response.data.code, "LOGIN_NOT_CONFIGURED");
      assert.strictEqual(fake.tables.users.length, 0);
    });
    await withAuthEnv({ ...base, NODE_ENV: "development" }, async () => {
      const response = await login();
      assert.strictEqual(response.statusCode, 200);
      assert.strictEqual(decodeToken(response.data.token).openid, "dev-user");
    });
  } finally {
    db.resetSupabaseForTests();
  }
}

async function testPersonalPassphraseLoginRoute() {
  const { createAppServer, setPersonalAuthForTests } = require("../server/index");
  const { MAX_FAILURES, PERSONAL_OPENID, clientAddress, createPersonalAuth } = require("../server/personalAuth");
  const secret = "correct horse battery staple";
  const login = (body, address = "1.1.1.1") => requestNodeServer(
    createAppServer(),
    { path: "/api/auth/personal", method: "POST", headers: { "content-type": "application/json", "x-forwarded-for": address } },
    JSON.stringify(body)
  );
  const fake = createFakeSupabase({ users: [] });
  db.resetSupabaseForTests(fake.client);
  try {
    await withAuthEnv({ AUTH_TOKEN_SECRET: "test-secret-for-hmac", APP_AUTH_TOKEN_TTL_SECONDS: undefined, NODE_ENV: "production" }, async () => {
      // 没配置或口令太短：入口关闭
      for (const value of [undefined, "", "short"]) {
        setPersonalAuthForTests(createPersonalAuth({ env: { PERSONAL_LOGIN_PASSPHRASE: value } }));
        const response = await login({ passphrase: value || "anything" });
        assert.strictEqual(response.statusCode, 503);
        assert.strictEqual(response.data.code, "LOGIN_NOT_CONFIGURED");
      }

      let nowMs = 1_700_000_000_000;
      setPersonalAuthForTests(createPersonalAuth({ env: { PERSONAL_LOGIN_PASSPHRASE: secret }, now: () => nowMs }));
      assert.strictEqual((await login({})).statusCode, 400);
      assert.strictEqual((await login({ passphrase: { length: 1 } })).statusCode, 400);
      for (let i = 0; i < MAX_FAILURES; i++) {
        const wrong = await login({ passphrase: `${secret}${i}` });
        assert.strictEqual(wrong.statusCode, 401);
        assert.strictEqual(wrong.data.code, "PASSPHRASE_INVALID");
      }
      assert.strictEqual(fake.tables.users.length, 0);

      // 连续输错后，同一来源即使口令正确也要等；伪造 X-Forwarded-For 前半段绕不过去；其他来源不受影响
      const limited = await login({ passphrase: secret });
      assert.strictEqual(limited.statusCode, 429);
      assert.strictEqual(limited.data.code, "LOGIN_RATE_LIMITED");
      assert.strictEqual((await login({ passphrase: secret }, "9.9.9.9, 1.1.1.1")).statusCode, 429);
      const ok = await login({ passphrase: ` ${secret} ` }, "2.2.2.2");
      assert.strictEqual(ok.statusCode, 200);
      const payload = decodeToken(ok.data.token);
      assert.strictEqual(payload.openid, PERSONAL_OPENID);
      assert.strictEqual(payload.exp - payload.iat, 30 * 24 * 60 * 60);
      assert.strictEqual(fake.tables.users.length, 1);

      nowMs += 16 * 60 * 1000;
      assert.strictEqual((await login({ passphrase: secret })).statusCode, 200);
      assert.strictEqual(fake.tables.users.length, 1);
    });
    assert.strictEqual(clientAddress({ headers: {}, socket: { remoteAddress: "10.0.0.1" } }), "10.0.0.1");
  } finally {
    setPersonalAuthForTests(null);
    db.resetSupabaseForTests();
  }
}

function createFakeSupabase(tables) {
  const log = [];
  class Query {
    constructor(table) {
      this.table = table;
      this.op = "select";
      this.filters = [];
    }
    select() { return this; }
    eq(key, value) { this.filters.push([key, value]); return this; }
    is(key, value) { this.filters.push([key, value, "is"]); return this; }
    delete() { this.op = "delete"; return this; }
    insert(row) { this.op = "insert"; this.payload = row; return this; }
    update(patch) { this.op = "update"; this.payload = patch; return this; }
    matches(row) {
      return this.filters.every(([key, value, mode]) => (mode === "is" ? (row[key] == null) === (value == null) : row[key] === value));
    }
    exec() {
      const rows = tables[this.table];
      if (!rows) {
        return { data: null, error: { message: `Could not find the table 'public.${this.table}' in the schema cache` } };
      }
      log.push({ op: this.op, table: this.table, payload: this.payload, filters: this.filters.slice() });
      if (this.op === "delete") {
        tables[this.table] = rows.filter((row) => !this.matches(row));
        return { data: null, error: null };
      }
      if (this.op === "insert") {
        rows.push({ ...this.payload });
        return { data: [{ ...this.payload }], error: null };
      }
      const matched = rows.filter((row) => this.matches(row));
      if (this.op === "update") {
        matched.forEach((row) => Object.assign(row, this.payload));
      }
      return { data: matched.map((row) => ({ ...row })), error: null };
    }
    maybeSingle() { const result = this.exec(); return Promise.resolve({ data: (result.data || [])[0] || null, error: result.error }); }
    single() { const result = this.exec(); return Promise.resolve({ data: (result.data || [])[0] || null, error: result.error }); }
    then(resolve, reject) { return Promise.resolve(this.exec()).then(resolve, reject); }
  }
  return { client: { from: (table) => new Query(table) }, log, tables };
}

async function testLotUpdateAndVoteCredibility() {
  const fake = createFakeSupabase({
    users: [{ openid: "owner" }, { openid: "voter" }],
    parking_lots: [
      {
        id: "lot-1",
        name: "测试停车场",
        latitude: 31,
        longitude: 121,
        owner_openid: "owner",
        source: "user",
        pricing: { unitPrice: 5, billingUnitMinutes: 60 },
        upvotes: 3,
        downvotes: 1,
        credibility: 64,
        updated_at: "2026-01-01T00:00:00.000Z"
      },
      { id: "lot-2", name: "别的停车场", latitude: 31, longitude: 121, owner_openid: "voter", pricing: {}, updated_at: "2026-01-01T00:00:00.000Z" }
    ],
    votes: [
      { user_openid: "voter", lot_id: "lot-1", type: "up" },
      { user_openid: "owner", lot_id: "lot-2", type: "up" }
    ]
  });
  db.resetSupabaseForTests(fake.client);
  try {
    // 只改名称、收费规则只是 key 顺序不同：评价保留
    await db.updateParkingLot("lot-1", "owner", {
      name: "改名停车场",
      source: "official",
      pricing: { billingUnitMinutes: 60, unitPrice: 5 }
    });
    let lot = fake.tables.parking_lots[0];
    assert.strictEqual(lot.name, "改名停车场");
    assert.strictEqual(lot.source, "user");
    assert.strictEqual(lot.upvotes, 3);
    assert.strictEqual(fake.tables.votes.length, 2);

    // 改了价格：本停车场的评价清空，可信度回到初始值；其他停车场不受影响
    await db.updateParkingLot("lot-1", "owner", { pricing: { billingUnitMinutes: 60, unitPrice: 8 } });
    lot = fake.tables.parking_lots[0];
    assert.strictEqual(lot.upvotes, 0);
    assert.strictEqual(lot.downvotes, 0);
    assert.strictEqual(lot.credibility, 60);
    assert.deepStrictEqual(fake.tables.votes.map((vote) => vote.lot_id), ["lot-2"]);

    // 投票不刷新 updated_at
    const updatedAtBeforeVote = lot.updated_at;
    const result = await db.voteParkingLot("voter", "lot-1", "up");
    assert.deepStrictEqual(result, { upvotes: 1, downvotes: 0, credibility: 63 });
    assert.strictEqual(fake.tables.parking_lots[0].updated_at, updatedAtBeforeVote);

    // 上报人不能给自己投票；停车场不存在返回 null
    await assert.rejects(() => db.voteParkingLot("owner", "lot-1", "up"), /not authorized/);
    assert.strictEqual(await db.voteParkingLot("voter", "missing", "up"), null);
  } finally {
    db.resetSupabaseForTests();
  }
}

async function testReportsDeleteAndProfileSync() {
  const fake = createFakeSupabase({
    users: [{ openid: "owner", nickname: "老张" }, { openid: "driver" }, { openid: "driver2" }],
    parking_lots: [
      { id: "lot-1", name: "A", latitude: 31, longitude: 121, owner_openid: "owner", owner_nickname: "微信用户", pricing: { unitPrice: 5 }, open_reports: 0, updated_at: "2026-01-01" },
      { id: "lot-2", name: "B", latitude: 31, longitude: 121, owner_openid: "driver", pricing: {}, open_reports: 0, updated_at: "2026-01-01" }
    ],
    votes: [{ user_openid: "driver", lot_id: "lot-1", type: "up" }],
    lot_reports: []
  });
  db.resetSupabaseForTests(fake.client);
  try {
    // 反馈：同一用户重复反馈只保留最新一条；上报人不能反馈自己的停车场
    await db.reportParkingLot("driver", "lot-1", "price_wrong", "现在每小时 8 元");
    await db.reportParkingLot("driver", "lot-1", "closed", "");
    const result = await db.reportParkingLot("driver2", "lot-1", "price_wrong", "涨价了");
    assert.deepStrictEqual(result, { openReports: 2 });
    assert.strictEqual(fake.tables.parking_lots[0].open_reports, 2);
    await assert.rejects(() => db.reportParkingLot("owner", "lot-1", "other", ""), /not authorized/);
    await assert.rejects(() => db.reportParkingLot("driver", "lot-1", "spam", ""), /invalid report type/);
    assert.strictEqual(await db.reportParkingLot("driver", "missing", "other", ""), null);

    const summary = await db.getOpenReportSummary("lot-1");
    assert.strictEqual(summary.total, 2);
    assert.deepStrictEqual(summary.byType, { closed: 1, price_wrong: 1 });
    assert.deepStrictEqual(summary.latest.map((item) => item.note), ["涨价了"]);

    // 上报人编辑后，反馈标记为已处理
    await db.updateParkingLot("lot-1", "owner", { entrance_tip: "东门进", parking_type: "street" });
    assert.strictEqual(fake.tables.parking_lots[0].open_reports, 0);
    assert.strictEqual(fake.tables.parking_lots[0].parking_type, "street");
    assert.strictEqual((await db.getOpenReportSummary("lot-1")).total, 0);
    assert.ok(fake.tables.lot_reports.every((report) => report.resolved_at));

    // 改资料后同步到自己上报的停车场
    await db.syncOwnerProfile("owner", { nickname: "张师傅", avatarUrl: "https://example.com/a.jpg" });
    assert.strictEqual(fake.tables.parking_lots[0].owner_nickname, "张师傅");
    assert.strictEqual(fake.tables.parking_lots[0].owner_avatar, "https://example.com/a.jpg");
    assert.strictEqual(fake.tables.parking_lots[1].owner_nickname, undefined);

    // 只有上报人能删除；删除连带清掉评价和反馈
    await assert.rejects(() => db.deleteParkingLot("lot-1", "driver"), /not authorized/);
    assert.strictEqual(await db.deleteParkingLot("missing", "owner"), null);
    assert.strictEqual(await db.deleteParkingLot("lot-1", "owner"), true);
    assert.deepStrictEqual(fake.tables.parking_lots.map((lot) => lot.id), ["lot-2"]);
    assert.strictEqual(fake.tables.votes.length, 0);
    assert.strictEqual(fake.tables.lot_reports.length, 0);

    assert.strictEqual(db.normalizeParkingType("street"), "street");
    assert.strictEqual(db.normalizeParkingType("garage"), "unknown");
  } finally {
    db.resetSupabaseForTests();
  }

  // 反馈表还没建（迁移未执行）时，详情页的反馈摘要退化为空
  db.resetSupabaseForTests({
    from: () => ({
      select() { return this; },
      eq() { return this; },
      is() { return Promise.resolve({ data: null, error: { message: "Could not find the table 'public.lot_reports' in the schema cache" } }); }
    })
  });
  try {
    assert.deepStrictEqual(await db.getOpenReportSummary("lot-1"), { total: 0, byType: {}, latest: [] });
  } finally {
    db.resetSupabaseForTests();
  }
}

function testReportedLotsAreTaggedAndRankedLower() {
  const now = new Date().toISOString();
  const base = { pricing: { unitPrice: 5, billingUnitMinutes: 60 }, confidence: 60, updatedAt: now };
  const recommendations = recommendParkingLots({
    lots: [
      { ...base, id: "reported", name: "reported", location: { latitude: 31, longitude: 121 }, openReports: 2 },
      { ...base, id: "clean", name: "clean", location: { latitude: 31.0005, longitude: 121 }, openReports: 0 }
    ],
    durationMinutes: 60,
    destination: { latitude: 31, longitude: 121 }
  });
  assert.deepStrictEqual(recommendations.map((item) => item.id), ["clean", "reported"]);
  assert.ok(recommendations[1].tags.includes("有车主反馈"));
  assert.ok(!recommendations[0].tags.includes("有车主反馈"));
}

async function testParkingLotEntrances() {
  const entrances = require("../utils/entrances");
  const { buildNavigationLabels } = require("../utils/location");
  const { recommendParkingLots } = require("../utils/recommendation");

  // 规范化：坐标无效的丢掉，类型兜底为出入口，文字截断，最多 8 个
  const normalized = entrances.normalizeEntrances(JSON.stringify([
    { kind: "entrance", name: " 北门入口 ", latitude: "31.1", longitude: "121.1", note: "限高2.1米" },
    { kind: "weird", latitude: 31.2, longitude: 121.2 },
    { kind: "exit", latitude: "", longitude: 121.3 },
    { kind: "exit", latitude: 95, longitude: 121.3 },
    { kind: "exit", name: "x".repeat(50), latitude: 31.3, longitude: 121.3 }
  ]));
  assert.deepStrictEqual(normalized.map((item) => item.kind), ["entrance", "both", "exit"]);
  assert.strictEqual(normalized[0].name, "北门入口");
  assert.strictEqual(normalized[0].latitude, 31.1);
  assert.strictEqual(normalized[2].name.length, 20);
  assert.deepStrictEqual(entrances.normalizeEntrances("not json"), []);
  assert.strictEqual(entrances.normalizeEntrances(Array.from({ length: 12 }, () => ({ latitude: 1, longitude: 1 }))).length, 8);

  // 距离取中心点和出入口中最近的那个
  const destination = { latitude: 31.2000, longitude: 121.4000 };
  const farCenterLot = {
    id: "big", name: "大停车场", location: { latitude: 31.2100, longitude: 121.4000 },
    pricing: { unitPrice: 5, billingUnitMinutes: 60 }, confidence: 80, updatedAt: new Date().toISOString(),
    entrances: [{ kind: "exit", latitude: 31.2005, longitude: 121.4000 }]
  };
  const [ranked] = recommendParkingLots({ lots: [farCenterLot], durationMinutes: 60, destination, searchRadiusMeters: 500 });
  assert.ok(ranked, "出入口在半径内时也应被推荐");
  assert.ok(ranked.distanceMeters < 100, `distance should use nearest entrance, got ${ranked.distanceMeters}`);
  const [noEntrance] = recommendParkingLots({ lots: [{ ...farCenterLot, entrances: [] }], durationMinutes: 60, destination });
  assert.ok(noEntrance.distanceMeters > 1000);

  // 导航：每个能进车的口一项（出口不算），没有出入口时回退到中心点
  const lotWithGates = {
    name: "大停车场", location: farCenterLot.location,
    entrances: [
      { kind: "entrance", name: "北门入口", latitude: 31.1, longitude: 121.1 },
      { kind: "exit", latitude: 31.2, longitude: 121.2 },
      { kind: "both", latitude: 31.3, longitude: 121.3 }
    ]
  };
  assert.deepStrictEqual(buildNavigationLabels(lotWithGates), ["导航到北门入口", "导航到出入口3", "复制坐标"]);
  assert.deepStrictEqual(buildNavigationLabels({ ...lotWithGates, entrances: [] }), ["微信位置页", "复制坐标"]);

  // 存储：新建时写入，编辑时整组替换，改出入口不重置评价
  const fake = createFakeSupabase({
    users: [{ openid: "owner" }],
    parking_lots: [
      { id: "lot-1", name: "A", latitude: 31, longitude: 121, owner_openid: "owner", pricing: { unitPrice: 5 }, entrances: [], upvotes: 3, downvotes: 0, credibility: 69, open_reports: 0 },
      { id: "old", name: "老库", latitude: 31, longitude: 121, owner_openid: "owner", pricing: {} }
    ],
    votes: [{ user_openid: "x", lot_id: "lot-1", type: "up" }],
    lot_reports: []
  });
  db.resetSupabaseForTests(fake.client);
  try {
    const created = await db.createParkingLot({
      id: "new", name: "B", latitude: 31, longitude: 121, owner_openid: "owner", pricing: {},
      entrances: [{ kind: "entrance", latitude: 31.001, longitude: 121.001 }, { latitude: "bad" }]
    });
    assert.strictEqual(created.entrances.length, 1);
    assert.strictEqual(fake.tables.parking_lots[2].entrances.length, 1);
    await db.createParkingLot({ id: "plain", name: "C", latitude: 31, longitude: 121, owner_openid: "owner", pricing: {} });
    assert.ok(!("entrances" in fake.tables.parking_lots[3]), "没有出入口时不写 entrances 列");

    const updated = await db.updateParkingLot("lot-1", "owner", {
      entrances: [{ kind: "exit", name: "南门出口", latitude: 31.002, longitude: 121.002 }]
    });
    assert.deepStrictEqual(updated.entrances.map((item) => item.name), ["南门出口"]);
    assert.strictEqual(fake.tables.parking_lots[0].upvotes, 3);
    assert.strictEqual(fake.tables.votes.length, 1);

    await db.updateParkingLot("lot-1", "owner", { entrances: [] });
    assert.deepStrictEqual(fake.tables.parking_lots[0].entrances, []);

    // 迁移前的老库没有 entrances 列：跳过，不影响其他字段
    await db.updateParkingLot("old", "owner", { name: "老库新名", entrances: [{ latitude: 31, longitude: 121 }] });
    assert.strictEqual(fake.tables.parking_lots[1].name, "老库新名");
    assert.ok(!("entrances" in fake.tables.parking_lots[1]));

    assert.ok(db.REPORT_TYPES.includes("entrance_wrong"));
  } finally {
    db.resetSupabaseForTests();
  }
}

// 腾讯距离矩阵的假实现：按 mode 返回预设的距离；记录每次请求的 URL。
function createFakeMatrixFetch(handler) {
  const calls = [];
  const fakeFetch = async (url, init) => {
    const parsed = new URL(url);
    const call = {
      url,
      mode: parsed.searchParams.get("mode"),
      from: parsed.searchParams.get("from"),
      to: parsed.searchParams.get("to").split(";"),
      sig: parsed.searchParams.get("sig"),
      signal: init && init.signal
    };
    calls.push(call);
    const body = await handler(call);
    return { json: async () => body };
  };
  return { fakeFetch, calls };
}

const silentLogger = { warn() {} };

async function testRouteDistanceService() {
  const crypto = require("crypto");
  const { createRouteDistanceService, MAX_TARGETS_PER_REQUEST } = require("../server/routeDistance");

  const destination = { latitude: 31.230412, longitude: 121.473701 };
  const origin = { latitude: 31.2, longitude: 121.45 };
  const buildLots = () => ([
    {
      id: "gated",
      location: { latitude: 31.231, longitude: 121.474 },
      entrances: [
        { kind: "entrance", name: "北门入口", latitude: 31.2321, longitude: 121.4741 },
        { kind: "exit", name: "南门出口", latitude: 31.2301, longitude: 121.4739 }
      ]
    },
    { id: "plain", location: { latitude: 31.228, longitude: 121.47 }, entrances: [] }
  ]);

  // 未配置 key：不请求，不附路线
  const disabledFetch = createFakeMatrixFetch(() => { throw new Error("should not be called"); });
  const disabled = createRouteDistanceService({ key: "", fetch: disabledFetch.fakeFetch, logger: silentLogger });
  const untouched = await disabled.annotateLots(buildLots(), { destination, origin });
  assert.strictEqual(disabled.enabled, false);
  assert.ok(untouched.every((lot) => lot.routes === undefined));
  assert.strictEqual(disabledFetch.calls.length, 0);

  // 正常：步行按目的地 → 全部出入口（无出入口用中心点）；驾车按当前位置 → 能进车的口
  const walkingByTarget = {
    "31.232100,121.474100": { distance: 420, duration: 330 },
    "31.230100,121.473900": { distance: 0, status: 4 }, // 附近没有路：不能当路线用
    "31.228000,121.470000": { distance: 610 }
  };
  const ok = createFakeMatrixFetch((call) => ({
    status: 0,
    message: "Success",
    result: {
      rows: [{
        elements: call.to.map((to) => (call.mode === "walking"
          ? walkingByTarget[to]
          : { distance: 3200, duration: 540 }))
      }]
    }
  }));
  const service = createRouteDistanceService({
    key: "test-key",
    secretKey: "test-sk",
    fetch: ok.fakeFetch,
    logger: silentLogger
  });
  const lots = await service.annotateLots(buildLots(), { destination, origin });

  const walkingCall = ok.calls.find((call) => call.mode === "walking");
  const drivingCall = ok.calls.find((call) => call.mode === "driving");
  assert.strictEqual(walkingCall.from, "31.2304,121.4737", "起点保留 4 位小数，便于缓存");
  assert.deepStrictEqual(walkingCall.to, ["31.232100,121.474100", "31.230100,121.473900", "31.228000,121.470000"]);
  assert.deepStrictEqual(drivingCall.to, ["31.232100,121.474100", "31.228000,121.470000"], "出口不作为驾车目标");
  const expectedSig = crypto.createHash("md5")
    .update(`/ws/distance/v1/matrix?from=${walkingCall.from}&key=test-key&mode=walking&to=${walkingCall.to.join(";")}test-sk`)
    .digest("hex");
  assert.strictEqual(walkingCall.sig, expectedSig);

  assert.deepStrictEqual(lots[0].routes.walking, [{ entranceIndex: 0, meters: 420, seconds: 330 }]);
  assert.deepStrictEqual(lots[0].routes.driving, [{ entranceIndex: 0, meters: 3200, seconds: 540 }]);
  assert.deepStrictEqual(lots[1].routes.walking, [{ entranceIndex: -1, meters: 610, seconds: null }]);

  // 缓存：同一目的地/位置再查不再计费
  const callsBefore = ok.calls.length;
  const cachedLots = await service.annotateLots(buildLots(), { destination, origin });
  assert.strictEqual(ok.calls.length, callsBefore);
  assert.deepStrictEqual(cachedLots[0].routes, lots[0].routes);

  // 没有当前位置：只算步行
  service.clearCache();
  const walkOnly = createFakeMatrixFetch(() => ({ status: 0, result: { rows: [{ elements: [{ distance: 100 }, { distance: 200 }, { distance: 300 }] }] } }));
  const walkOnlyService = createRouteDistanceService({ key: "k", fetch: walkOnly.fakeFetch, logger: silentLogger });
  const walkOnlyLots = await walkOnlyService.annotateLots(buildLots(), { destination });
  assert.deepStrictEqual(walkOnly.calls.map((call) => call.mode), ["walking"]);
  assert.strictEqual(walkOnly.calls[0].sig, null, "没配 SK 时不签名");
  assert.deepStrictEqual(walkOnlyLots[0].routes.driving, []);

  // 一对多最多 200 个终点：超出时分批
  const manyTargets = Array.from({ length: MAX_TARGETS_PER_REQUEST + 50 }, (_, index) => ({
    latitude: 31 + index * 0.0001,
    longitude: 121
  }));
  const chunked = createFakeMatrixFetch((call) => ({
    status: 0,
    result: { rows: [{ elements: call.to.map(() => ({ distance: 50 })) }] }
  }));
  const chunkService = createRouteDistanceService({ key: "k", fetch: chunked.fakeFetch, logger: silentLogger });
  const chunkResults = await chunkService.getDistances("walking", destination, manyTargets);
  assert.deepStrictEqual(chunked.calls.map((call) => call.to.length), [MAX_TARGETS_PER_REQUEST, 50]);
  assert.ok(chunkResults.every((leg) => leg && leg.meters === 50));

  // 配额用完：不附路线，并暂停一段时间不再请求
  let clock = 1000;
  const quota = createFakeMatrixFetch(() => ({ status: 121, message: "此key每日调用量已达到上限" }));
  const quotaService = createRouteDistanceService({ key: "k", fetch: quota.fakeFetch, logger: silentLogger, now: () => clock });
  const quotaLots = await quotaService.annotateLots(buildLots(), { destination });
  assert.ok(quotaLots.every((lot) => lot.routes === undefined));
  await quotaService.annotateLots(buildLots(), { destination });
  assert.strictEqual(quota.calls.length, 1, "冷却期内不再请求");
  clock += 11 * 60 * 1000;
  await quotaService.annotateLots(buildLots(), { destination });
  assert.strictEqual(quota.calls.length, 2, "冷却结束后恢复请求");

  // 超时：放弃路线，不拖慢列表
  const slow = createFakeMatrixFetch((call) => new Promise((resolve, reject) => {
    call.signal.addEventListener("abort", () => {
      const error = new Error("aborted");
      error.name = "AbortError";
      reject(error);
    });
  }));
  const slowService = createRouteDistanceService({ key: "k", fetch: slow.fakeFetch, logger: silentLogger, timeoutMs: 20 });
  const slowResults = await slowService.getDistances("walking", destination, [destination]);
  assert.deepStrictEqual(slowResults, [null]);
}

function testRouteBasedRecommendation() {
  const { buildCopiedLocationText, buildNavigationLabels, MAX_NAVIGATION_ENTRANCES } = require("../utils/location");
  const { summarizeLotRoutes } = require("../utils/routes");
  const destination = { latitude: 31.2, longitude: 121.4 };
  const base = {
    pricing: { unitPrice: 5, billingUnitMinutes: 60 },
    confidence: 80,
    updatedAt: new Date().toISOString()
  };

  // 隔着河：直线 111 m，实际步行 1.5 km；另一个直线 445 m，步行 480 m
  const acrossRiver = {
    ...base, id: "across-river", name: "河对岸停车场",
    location: { latitude: 31.201, longitude: 121.4 },
    routes: { provider: "tencent", walking: [{ entranceIndex: -1, meters: 1500, seconds: 1200 }], driving: [] }
  };
  const sameSide = {
    ...base, id: "same-side", name: "同侧停车场",
    location: { latitude: 31.204, longitude: 121.4 },
    routes: { provider: "tencent", walking: [{ entranceIndex: -1, meters: 480, seconds: 360 }], driving: [] }
  };
  const byDistance = sortRecommendationsByMode(
    recommendParkingLots({ lots: [acrossRiver, sameSide], durationMinutes: 60, destination, searchRadiusMeters: 3000 }),
    "distance"
  );
  assert.deepStrictEqual(byDistance.map((item) => item.id), ["same-side", "across-river"], "按路线距离排序，而不是直线");
  const river = byDistance.find((item) => item.id === "across-river");
  assert.strictEqual(river.distanceMeters, 1500);
  assert.strictEqual(river.distanceSource, "route");
  assert.strictEqual(river.walkingMinutes, 20);
  assert.strictEqual(river.walkSummaryText, "步行 1.5 km · 约20分钟");

  // 没有路线数据：退回直线，并明确标为直线
  const [fallback] = recommendParkingLots({ lots: [{ ...acrossRiver, routes: undefined }], durationMinutes: 60, destination });
  assert.strictEqual(fallback.distanceSource, "straight");
  assert.match(fallback.walkSummaryText, /^直线 111 m/);

  // 搜索范围仍按直线判断：直线 2.9 km、步行 3.5 km 的停车场留在 3 公里结果里，展示步行距离
  const edgeLot = {
    ...base, id: "edge", location: { latitude: 31.2261, longitude: 121.4 },
    routes: { walking: [{ entranceIndex: -1, meters: 3500, seconds: 2700 }], driving: [] }
  };
  const [edge] = recommendParkingLots({ lots: [edgeLot], durationMinutes: 60, destination, searchRadiusMeters: 3000 });
  assert.ok(edge, "直线在范围内的停车场不应被路线距离过滤掉");
  assert.strictEqual(edge.distanceMeters, 3500);

  // 推荐入口：开到口 + 走到目的地总耗时最短。北门步行近但要绕路开 10 分钟，东门更快
  const gatedLot = {
    ...base, id: "gated", name: "大停车场",
    location: { latitude: 31.201, longitude: 121.401 },
    entrances: [
      { kind: "entrance", name: "北门入口", latitude: 31.2002, longitude: 121.4 },
      { kind: "both", name: "东门", latitude: 31.201, longitude: 121.402 },
      { kind: "exit", name: "南门出口", latitude: 31.2001, longitude: 121.4001 }
    ],
    routes: {
      provider: "tencent",
      walking: [
        { entranceIndex: 0, meters: 60, seconds: 45 },
        { entranceIndex: 1, meters: 300, seconds: 225 },
        { entranceIndex: 2, meters: 20, seconds: 15 }
      ],
      driving: [
        { entranceIndex: 0, meters: 5200, seconds: 900 },
        { entranceIndex: 1, meters: 2100, seconds: 300 }
      ]
    }
  };
  const summary = summarizeLotRoutes(gatedLot, destination);
  assert.strictEqual(summary.walking.meters, 20, "步行距离取最近的口（出口也能走人）");
  assert.strictEqual(summary.recommendedEntrance.label, "东门");
  assert.strictEqual(summary.driving.meters, 2100, "驾车距离对应推荐的入口");
  const [gated] = recommendParkingLots({ lots: [gatedLot], durationMinutes: 60, destination });
  assert.strictEqual(gated.routeHintText, "驾车 2.1 km · 5分钟 · 建议从东门进");
  assert.deepStrictEqual(
    buildNavigationLabels(gatedLot, { destination }),
    ["导航到东门（推荐）", "导航到北门入口", "复制坐标"]
  );
  assert.strictEqual(gated.recommendedEntranceIndex, 1);

  // 没有驾车数据时只比步行：北门更近
  const walkOnlyLot = { ...gatedLot, routes: { walking: gatedLot.routes.walking, driving: [] } };
  assert.strictEqual(buildNavigationLabels(walkOnlyLot, { destination })[0], "导航到北门入口（推荐）");

  // 出入口再多也只列 5 个 + 复制坐标
  const manyGates = {
    ...base, name: "超大停车场", location: { latitude: 31.2, longitude: 121.4 },
    entrances: Array.from({ length: 8 }, (_, index) => ({ kind: "entrance", latitude: 31.2 + index * 0.0005, longitude: 121.4 }))
  };
  const manyLabels = buildNavigationLabels(manyGates, { destination });
  assert.strictEqual(MAX_NAVIGATION_ENTRANCES, 5);
  assert.strictEqual(manyLabels.length, 6);
  assert.strictEqual(manyLabels[5], "复制坐标");

  // 复制坐标带上能进车的口
  const copied = buildCopiedLocationText({ ...gatedLot, address: "某路 1 号" });
  assert.match(copied, /停车场坐标：31\.201,121\.401/);
  assert.match(copied, /北门入口：31\.2002,121\.4/);
  assert.match(copied, /东门：31\.201,121\.402/);
  assert.doesNotMatch(copied, /南门出口/);
}

async function testEntrancesMustBeNearLot() {
  const { findFarEntrances } = require("../utils/entrances");
  const center = { latitude: 31.2, longitude: 121.4 };
  assert.deepStrictEqual(findFarEntrances(center, [{ latitude: 31.205, longitude: 121.4 }]), []);
  const far = findFarEntrances(center, [
    { kind: "entrance", latitude: 31.205, longitude: 121.4 },
    { kind: "exit", name: "错的口", latitude: 31.23, longitude: 121.4 }
  ]);
  assert.deepStrictEqual(far.map((item) => item.label), ["错的口"]);
  assert.ok(far[0].distanceMeters > 3000);

  const fake = createFakeSupabase({
    users: [{ openid: "owner" }],
    parking_lots: [
      { id: "lot-1", name: "A", latitude: 31.2, longitude: 121.4, owner_openid: "owner", pricing: {},
        entrances: [{ kind: "entrance", latitude: 31.201, longitude: 121.4 }], open_reports: 0 }
    ],
    votes: [],
    lot_reports: []
  });
  db.resetSupabaseForTests(fake.client);
  try {
    await assert.rejects(
      db.createParkingLot({ id: "far", name: "B", latitude: 31.2, longitude: 121.4, owner_openid: "owner", pricing: {},
        entrances: [{ kind: "entrance", latitude: 31.25, longitude: 121.4 }] }),
      (error) => error.code === "ENTRANCE_TOO_FAR"
    );
    assert.ok(!fake.tables.parking_lots.some((row) => row.id === "far"));

    // 只挪中心点、不改出入口：原来的口离新位置太远也要拦下
    await assert.rejects(
      db.updateParkingLot("lot-1", "owner", { latitude: 31.3, longitude: 121.4 }),
      (error) => error.code === "ENTRANCE_TOO_FAR"
    );
    assert.strictEqual(fake.tables.parking_lots[0].latitude, 31.2);

    const moved = await db.updateParkingLot("lot-1", "owner", {
      latitude: 31.3,
      longitude: 121.4,
      entrances: [{ kind: "entrance", latitude: 31.3005, longitude: 121.4 }]
    });
    assert.strictEqual(moved.location.latitude, 31.3);
  } finally {
    db.resetSupabaseForTests();
  }
}

async function testParkingLotListAttachesRouteDistances() {
  const { createAppServer, setRouteDistanceServiceForTests } = require("../server/index");
  const fake = createFakeSupabase({
    parking_lots: [{ id: "lot-1", name: "A", latitude: 31.2, longitude: 121.4, pricing: {}, entrances: [] }]
  });
  fake.client.rpc = async () => ({ data: fake.tables.parking_lots.map((row) => ({ ...row })), error: null });
  const contexts = [];
  setRouteDistanceServiceForTests({
    async annotateLots(lots, context) {
      contexts.push(context);
      lots.forEach((lot) => {
        lot.routes = { provider: "tencent", walking: [{ entranceIndex: -1, meters: 777, seconds: 600 }], driving: [] };
      });
      return lots;
    }
  });
  db.resetSupabaseForTests(fake.client);
  try {
    const response = await requestNodeServer(createAppServer(), {
      path: "/api/parking-lots?latitude=31.2&longitude=121.4&radius=3000&from_latitude=31.1&from_longitude=121.3",
      method: "GET"
    });
    assert.strictEqual(response.statusCode, 200);
    assert.strictEqual(response.data.data[0].routes.walking[0].meters, 777);
    assert.deepStrictEqual(contexts[0], {
      destination: { latitude: 31.2, longitude: 121.4 },
      origin: { latitude: 31.1, longitude: 121.3 }
    });

    const badOrigin = await requestNodeServer(createAppServer(), {
      path: "/api/parking-lots?latitude=31.2&longitude=121.4&from_latitude=abc&from_longitude=121.3",
      method: "GET"
    });
    assert.strictEqual(badOrigin.statusCode, 200);
    assert.strictEqual(contexts[1].origin, null, "无效的当前位置不参与驾车路线");
  } finally {
    setRouteDistanceServiceForTests(null);
    db.resetSupabaseForTests();
  }
}

function testLadderSegmentPricing() {
  const { describePricing } = require("../utils/pricing");
  // 收费牌：前6小时5元，后每小时2元，24小时连续停放最高30元，所有车辆免费停放60分钟。
  const signRule = {
    chargeType: "ladder",
    freeMinutes: 60,
    maxDailyPrice: 30,
    minCharge: 5,
    notes: "前6小时5元，后每小时2元，24小时连续停放最高30元。所有车辆免费停放60分钟。",
    ladder: [
      { untilMinutes: 360, billingUnitMinutes: 360, unitPrice: 5 },
      { untilMinutes: 1440, billingUnitMinutes: 60, unitPrice: 2 }
    ]
  };
  assert.strictEqual(calculateParkingFee(60, signRule), 0, "60 分钟内免费");
  assert.strictEqual(calculateParkingFee(240, signRule), 5, "4 小时在前 6 小时一口价内");
  assert.strictEqual(calculateParkingFee(360, signRule), 5);
  assert.strictEqual(calculateParkingFee(420, signRule), 7, "「前6小时」从入场算起，第 7 小时按 2 元/小时");
  assert.strictEqual(calculateParkingFee(600, signRule), 13);
  assert.strictEqual(calculateParkingFee(1440, signRule), 30, "24 小时封顶 30 元");
  assert.strictEqual(describePricing(signRule), "首1小时免费；前6小时共5元；6小时到1天每小时2元");

  // 线上那条错误数据（把「前6小时5元」识别成了每小时5元）：描述会暴露出和收费牌原文不一致
  const misread = { ...signRule, ladder: [{ ...signRule.ladder[0], billingUnitMinutes: 60 }, signRule.ladder[1]] };
  assert.strictEqual(calculateParkingFee(240, misread), 15);
  assert.strictEqual(describePricing(misread), "首1小时免费；前6小时每小时5元；6小时到1天每小时2元");

  const modelClient = readProjectFile("server/modelClient.js");
  assert.match(modelClient, /「前N小时X元」表示这一段一共 X 元/);
  assert.match(modelClient, /untilMinutes:360,billingUnitMinutes:360,unitPrice:5/);
}

function testRecognitionWarnsAboutVehicleRules() {
  // 识别出车型单独规则时提醒人工核对
  const recognized = normalizeRecognition({
    pricing: { chargeType: "flat", flatPrice: 5, freeMinutes: 60, pricingByVehicle: { new_energy: { freeMinutes: 120 } } }
  });
  assert.ok(recognized.warnings.some((item) => /新能源\/燃油车单独的收费规则/.test(item)));
  assert.deepStrictEqual(normalizeRecognition({ pricing: { chargeType: "flat", flatPrice: 5 } }).warnings, []);

  const modelClient = readProjectFile("server/modelClient.js");
  assert.match(modelClient, /「所有车辆」「全部车辆」免费停放多久属于默认规则的 freeMinutes/);
}

// 约 100 m × 110 m 的小区范围（中心 31.2, 121.4）
const SQUARE_AREA = [
  { latitude: 31.2005, longitude: 121.3995 },
  { latitude: 31.2005, longitude: 121.4005 },
  { latitude: 31.1995, longitude: 121.4005 },
  { latitude: 31.1995, longitude: 121.3995 }
];
const BOWTIE_AREA = [SQUARE_AREA[0], SQUARE_AREA[2], SQUARE_AREA[1], SQUARE_AREA[3]];

function testParkingAreaGeometry() {
  const areaUtils = require("../utils/area");
  const center = { latitude: 31.2, longitude: 121.4 };

  // 规范化：JSON 字符串、相邻重复点、首尾闭合点、无效点；不足 3 个点算没圈
  assert.strictEqual(areaUtils.normalizeArea(JSON.stringify([...SQUARE_AREA, SQUARE_AREA[0]])).length, 4);
  assert.strictEqual(areaUtils.normalizeArea([SQUARE_AREA[0], SQUARE_AREA[0], SQUARE_AREA[1], { latitude: "x" }, SQUARE_AREA[2]]).length, 3);
  assert.deepStrictEqual(areaUtils.normalizeArea([SQUARE_AREA[0], SQUARE_AREA[1]]), []);
  assert.deepStrictEqual(areaUtils.normalizeArea("not json"), []);
  const many = Array.from({ length: 40 }, (_, index) => ({
    latitude: 31.2 + Math.sin(index / 40 * 2 * Math.PI) * 0.001,
    longitude: 121.4 + Math.cos(index / 40 * 2 * Math.PI) * 0.001
  }));
  assert.strictEqual(areaUtils.normalizeArea(many).length, areaUtils.MAX_AREA_POINTS);

  // 面积：111 m × 95 m ≈ 1.06 万平方米
  const size = areaUtils.areaSquareMeters(SQUARE_AREA);
  assert.ok(size > 10000 && size < 11000, `area size ${size}`);
  assert.strictEqual(areaUtils.formatAreaSize(size), "约 1.1 万平方米");
  assert.strictEqual(areaUtils.formatAreaSize(2345), "约 2350 平方米");

  // 边交叉（点的顺序乱了）
  assert.strictEqual(areaUtils.isSelfIntersecting(SQUARE_AREA), false);
  assert.strictEqual(areaUtils.isSelfIntersecting(BOWTIE_AREA), true);

  assert.strictEqual(areaUtils.validateArea(center, []), "");
  assert.strictEqual(areaUtils.validateArea(center, SQUARE_AREA), "");
  assert.match(areaUtils.validateArea(center, SQUARE_AREA.slice(0, 2)), /至少需要 3 个点/);
  assert.match(areaUtils.validateArea(center, BOWTIE_AREA), /交叉/);
  assert.match(areaUtils.validateArea({ latitude: 31.23, longitude: 121.4 }, SQUARE_AREA), /超过 1 公里/);


  // 聚焦：中心点 + 范围 + 出入口；只有一个点时补出最小视野
  const lot = { location: center, area: SQUARE_AREA };
  const focus = areaUtils.buildFocusPoints(lot, [{ latitude: 31.2008, longitude: 121.4 }]);
  assert.strictEqual(focus.length, 1 + 4 + 1);
  const single = areaUtils.buildFocusPoints({ location: center }, []);
  assert.strictEqual(single.length, 3);
  assert.ok(single[1].latitude > center.latitude && single[2].latitude < center.latitude);
}

async function testParkingAreaStorage() {
  const fake = createFakeSupabase({
    users: [{ openid: "owner" }],
    parking_lots: [
      { id: "lot-1", name: "A", latitude: 31.2, longitude: 121.4, owner_openid: "owner", pricing: {}, entrances: [], area: [], open_reports: 0 },
      { id: "old", name: "老库", latitude: 31.2, longitude: 121.4, owner_openid: "owner", pricing: {} }
    ],
    votes: [],
    lot_reports: []
  });
  db.resetSupabaseForTests(fake.client);
  try {
    const base = { name: "B", latitude: 31.2, longitude: 121.4, owner_openid: "owner", pricing: {} };
    const created = await db.createParkingLot({ ...base, id: "new", area: [...SQUARE_AREA, SQUARE_AREA[0]] });
    assert.strictEqual(created.area.length, 4, "首尾闭合点去掉");
    assert.strictEqual(fake.tables.parking_lots.find((row) => row.id === "new").area.length, 4);

    await db.createParkingLot({ ...base, id: "two-points", area: SQUARE_AREA.slice(0, 2) });
    assert.ok(!("area" in fake.tables.parking_lots.find((row) => row.id === "two-points")), "不成形的范围不写入");

    await assert.rejects(db.createParkingLot({ ...base, id: "bowtie", area: BOWTIE_AREA }), (error) => error.code === "AREA_INVALID");
    await assert.rejects(
      db.createParkingLot({ ...base, id: "far", latitude: 31.23, area: SQUARE_AREA }),
      (error) => error.code === "AREA_INVALID"
    );

    const updated = await db.updateParkingLot("lot-1", "owner", { area: SQUARE_AREA });
    assert.strictEqual(updated.area.length, 4);
    // 只挪停车场位置：已有范围离太远也要拦下
    await assert.rejects(db.updateParkingLot("lot-1", "owner", { latitude: 31.23 }), (error) => error.code === "AREA_INVALID");
    await db.updateParkingLot("lot-1", "owner", { area: [] });
    assert.deepStrictEqual(fake.tables.parking_lots[0].area, []);

    // 迁移前的老库没有 area 列：跳过
    await db.updateParkingLot("old", "owner", { name: "老库新名", area: SQUARE_AREA });
    assert.ok(!("area" in fake.tables.parking_lots[1]));
  } finally {
    db.resetSupabaseForTests();
  }

  assert.strictEqual(normalizeParkingLot({ id: "x", latitude: 31.2, longitude: 121.4, area: SQUARE_AREA }).area.length, 4);
}

async function testSenseNovaClient() {
  const calls = [];
  const originalFetch = global.fetch;
  global.fetch = async (url, options) => {
    calls.push({
      url,
      options,
      body: JSON.parse(options.body)
    });
    return {
      ok: true,
      status: 200,
      async text() {
        return JSON.stringify({
          choices: [{
            message: {
              content: "{\"name\":\"模型停车场\",\"pricing\":{\"freeMinutes\":60,\"billingUnitMinutes\":60,\"unitPrice\":5}}"
            }
          }]
        });
      }
    };
  };

  try {
    const result = await recognizeWithSenseNovaApi({
      form: {
        name: "模型停车场"
      },
      photos: [{
        base64: "abc123",
        mediaType: "image/jpeg"
      }],
      textHint: "1 小时免费，之后每小时 5 元"
    }, {
      SENSENOVA_BASE_URL: "https://token.sensenova.cn",
      SENSENOVA_API_KEY: "sk-test",
      SENSENOVA_MODEL: "sensenova-6.7-flash-lite"
    });

    assert.strictEqual(result.name, "模型停车场");
    assert.strictEqual(result.pricing.freeMinutes, 60);
    assert.strictEqual(calls[0].url, "https://token.sensenova.cn/v1/chat/completions");
    assert.strictEqual(calls[0].options.headers.authorization, "Bearer sk-test");
    assert.strictEqual(calls[0].body.model, "sensenova-6.7-flash-lite");
    assert.deepStrictEqual(calls[0].body.response_format, { type: "json_object" });
    assert.strictEqual(calls[0].body.reasoning_effort, "none");
    assert.strictEqual(calls[0].body.messages[1].content[0].type, "text");
    assert.ok(!calls[0].body.messages[1].content[0].text.includes(LEGACY_POI_KEY));
    assert.strictEqual(calls[0].body.messages[1].content[1].type, "image_url");
    assert.strictEqual(calls[0].body.messages[1].content[1].image_url.url, "data:image/jpeg;base64,abc123");
  } finally {
    global.fetch = originalFetch;
  }
}

// ---------------------------------------------------------------------------
// 通过 Apple 登录（iOS App）和注销账号
// ---------------------------------------------------------------------------

function createAppleTestKeys() {
  const crypto = require("crypto");
  const { privateKey, publicKey } = crypto.generateKeyPairSync("rsa", { modulusLength: 2048 });
  return { privateKey, jwk: { ...publicKey.export({ format: "jwk" }), kid: "test-kid", alg: "RS256", use: "sig" } };
}

function signAppleToken(privateKey, claims, kid) {
  const crypto = require("crypto");
  const encode = (value) => Buffer.from(JSON.stringify(value)).toString("base64url");
  const signingInput = `${encode({ alg: "RS256", kid: kid || "test-kid" })}.${encode(claims)}`;
  return `${signingInput}.${crypto.sign("RSA-SHA256", Buffer.from(signingInput), privateKey).toString("base64url")}`;
}

async function testAppleIdentityTokenVerification() {
  const { createAppleAuth, sha256Hex } = require("../server/appleAuth");
  const { privateKey, jwk } = createAppleTestKeys();
  const nowMs = 1_800_000_000_000;
  let keyFetches = 0;
  const fetchImpl = async (url) => {
    keyFetches += 1;
    assert.strictEqual(url, "https://appleid.apple.com/auth/keys");
    return { ok: true, json: async () => ({ keys: [jwk] }) };
  };
  const auth = createAppleAuth({
    env: { APPLE_BUNDLE_ID: "com.example.parking, com.example.other" },
    fetch: fetchImpl,
    now: () => nowMs
  });
  const claims = (extra) => ({
    iss: "https://appleid.apple.com",
    aud: "com.example.parking",
    sub: "001234.abcd",
    iat: nowMs / 1000 - 10,
    exp: nowMs / 1000 + 600,
    nonce: sha256Hex("raw-nonce"),
    ...extra
  });

  const verified = await auth.verifyIdentityToken(signAppleToken(privateKey, claims()), { nonce: "raw-nonce" });
  assert.strictEqual(verified.sub, "001234.abcd");
  await auth.verifyIdentityToken(signAppleToken(privateKey, claims({ aud: "com.example.other" })), { nonce: "raw-nonce" });
  assert.strictEqual(keyFetches, 1, "Apple 公钥应缓存");

  const expectInvalid = (token, nonce, pattern) => assert.rejects(
    () => auth.verifyIdentityToken(token, { nonce }),
    (error) => error.code === "APPLE_TOKEN_INVALID" && pattern.test(error.message)
  );
  await expectInvalid(signAppleToken(privateKey, claims({ aud: "com.attacker.app" })), "raw-nonce", /audience/);
  await expectInvalid(signAppleToken(privateKey, claims({ exp: nowMs / 1000 - 1 })), "raw-nonce", /expired/);
  await expectInvalid(signAppleToken(privateKey, claims({ iss: "https://evil.example" })), "raw-nonce", /issuer/);
  await expectInvalid(signAppleToken(privateKey, claims()), "other-nonce", /nonce/);
  await expectInvalid(signAppleToken(privateKey, claims()), undefined, /nonce/);
  await expectInvalid("not-a-jwt", "raw-nonce", /malformed/);

  // 换了 payload（冒充别人）但沿用原签名：验签失败
  const genuine = signAppleToken(privateKey, claims()).split(".");
  const forgedPayload = Buffer.from(JSON.stringify(claims({ sub: "someone-else" }))).toString("base64url");
  await expectInvalid(`${genuine[0]}.${forgedPayload}.${genuine[2]}`, "raw-nonce", /signature/);

  // 不认识的 kid：强制刷新一次公钥，仍找不到就拒绝
  const fetchesBefore = keyFetches;
  await expectInvalid(signAppleToken(privateKey, claims(), "rotated-kid"), "raw-nonce", /unknown/);
  assert.strictEqual(keyFetches, fetchesBefore + 1);

  const unconfigured = createAppleAuth({ env: {}, fetch: fetchImpl });
  await assert.rejects(
    () => unconfigured.verifyIdentityToken(signAppleToken(privateKey, claims()), { nonce: "raw-nonce" }),
    (error) => error.code === "LOGIN_NOT_CONFIGURED"
  );
}

async function testAppleRevokeUsesSignedClientSecret() {
  const crypto = require("crypto");
  const { createAppleAuth } = require("../server/appleAuth");
  const { privateKey, publicKey } = crypto.generateKeyPairSync("ec", { namedCurve: "P-256" });
  const calls = [];
  const fetchImpl = async (url, options) => {
    calls.push({ url, body: Object.fromEntries(new URLSearchParams(options.body)) });
    if (url.endsWith("/auth/token")) {
      return { ok: true, json: async () => ({ refresh_token: "r-token", access_token: "a-token" }) };
    }
    return { ok: true, json: async () => ({}) };
  };
  const auth = createAppleAuth({
    env: {
      APPLE_BUNDLE_ID: "com.example.parking",
      APPLE_TEAM_ID: "TEAM123",
      APPLE_KEY_ID: "KEY123",
      // .env 里常把私钥写成一行
      APPLE_PRIVATE_KEY: privateKey.export({ format: "pem", type: "pkcs8" }).replace(/\n/g, "\\n")
    },
    fetch: fetchImpl,
    now: () => 1_800_000_000_000
  });
  assert.strictEqual(await auth.revokeAuthorization("auth-code"), true);
  assert.deepStrictEqual(calls.map((call) => call.url), [
    "https://appleid.apple.com/auth/token",
    "https://appleid.apple.com/auth/revoke"
  ]);
  assert.strictEqual(calls[0].body.code, "auth-code");
  assert.strictEqual(calls[0].body.grant_type, "authorization_code");
  assert.strictEqual(calls[1].body.token, "r-token");
  assert.strictEqual(calls[1].body.token_type_hint, "refresh_token");

  const [header, claims, signature] = calls[0].body.client_secret.split(".");
  assert.ok(crypto.verify("sha256", Buffer.from(`${header}.${claims}`), { key: publicKey, dsaEncoding: "ieee-p1363" }, Buffer.from(signature, "base64url")));
  assert.deepStrictEqual(JSON.parse(Buffer.from(header, "base64url")), { alg: "ES256", kid: "KEY123" });
  const decodedClaims = JSON.parse(Buffer.from(claims, "base64url"));
  assert.strictEqual(decodedClaims.iss, "TEAM123");
  assert.strictEqual(decodedClaims.sub, "com.example.parking");
  assert.strictEqual(decodedClaims.aud, "https://appleid.apple.com");

  const withoutKey = createAppleAuth({ env: { APPLE_BUNDLE_ID: "com.example.parking" }, fetch: fetchImpl });
  assert.strictEqual(await withoutKey.revokeAuthorization("auth-code"), false);
}

async function testAppleLoginAndAccountDeletionRoutes() {
  const { createAppServer, setAppleAuthForTests } = require("../server/index");
  const fake = createFakeSupabase({
    users: [
      { openid: "apple:owner", nickname: "", avatar_url: "" },
      { openid: "apple:driver", nickname: "老李", avatar_url: "" },
      { openid: "wx-other", nickname: "微信老用户", avatar_url: "" }
    ],
    parking_lots: [
      { id: "lot-1", name: "A", owner_openid: "apple:owner", owner_nickname: "王", owner_avatar: "https://x/a.jpg", upvotes: 1, downvotes: 1, credibility: 58, open_reports: 1 },
      { id: "lot-2", name: "B", owner_openid: "wx-other", owner_nickname: "微信老用户", upvotes: 1, downvotes: 0, credibility: 63, open_reports: 1 }
    ],
    votes: [
      { user_openid: "apple:driver", lot_id: "lot-1", type: "down" },
      { user_openid: "wx-other", lot_id: "lot-1", type: "up" },
      { user_openid: "apple:owner", lot_id: "lot-2", type: "up" }
    ],
    lot_reports: [
      { lot_id: "lot-2", user_openid: "apple:owner", type: "closed", note: "关门了", resolved_at: null },
      { lot_id: "lot-1", user_openid: "wx-other", type: "other", note: "", resolved_at: null }
    ],
    vehicles: [
      { id: 1, user_openid: "apple:owner", plate: "苏A12345", type: "fuel" },
      { id: 2, user_openid: "wx-other", plate: "苏B12345", type: "fuel" }
    ]
  });
  db.resetSupabaseForTests(fake.client);
  const revoked = [];
  setAppleAuthForTests({
    verifyIdentityToken: async (identityToken, options) => {
      if (identityToken !== "valid-token" || options.nonce !== "n1") {
        const error = new Error("identity token signature mismatch");
        error.code = "APPLE_TOKEN_INVALID";
        throw error;
      }
      return { sub: "owner" };
    },
    revokeAuthorization: async (code) => {
      revoked.push(code);
      return true;
    }
  });

  try {
    await withAuthEnv({ AUTH_TOKEN_SECRET: "test-secret-for-hmac", APP_AUTH_TOKEN_TTL_SECONDS: undefined }, async () => {
      const login = (body) => requestNodeServer(
        createAppServer(),
        { path: "/api/auth/apple", method: "POST", headers: { "content-type": "application/json" } },
        JSON.stringify(body)
      );
      const deleteAccount = (token, body) => requestNodeServer(
        createAppServer(),
        { path: "/api/account", method: "DELETE", headers: token ? { authorization: `Bearer ${token}`, "content-type": "application/json" } : {} },
        body ? JSON.stringify(body) : undefined
      );

      assert.strictEqual((await login({ identityToken: "valid-token" })).statusCode, 400);
      const forged = await login({ identityToken: "forged", nonce: "n1" });
      assert.strictEqual(forged.statusCode, 401);
      assert.strictEqual(forged.data.code, "APPLE_LOGIN_FAILED");

      const first = await login({ identityToken: "valid-token", nonce: "n1", nickname: " 王师傅 " });
      assert.strictEqual(first.statusCode, 200);
      const payload = decodeToken(first.data.token);
      assert.strictEqual(payload.openid, "apple:owner");
      assert.strictEqual(payload.exp - payload.iat, 30 * 24 * 60 * 60, "App 登录默认 30 天有效");
      assert.strictEqual(first.data.user.nickname, "王师傅");
      // Apple 只在首次授权给姓名；之后再登录不覆盖已有昵称
      const second = await login({ identityToken: "valid-token", nonce: "n1", nickname: "别的名字" });
      assert.strictEqual(second.data.user.nickname, "王师傅");

      assert.strictEqual((await deleteAccount(null)).statusCode, 401);

      const deleted = await deleteAccount(first.data.token, { authorizationCode: "fresh-code" });
      assert.strictEqual(deleted.statusCode, 200);
      assert.strictEqual(deleted.data.appleRevoked, true);
      assert.deepStrictEqual(revoked, ["fresh-code"]);
      assert.strictEqual(deleted.data.anonymizedLots, 1);
      assert.strictEqual(deleted.data.deletedVotes, 1);
      assert.strictEqual(deleted.data.deletedReports, 1);

      const { tables } = fake;
      assert.ok(!tables.users.some((user) => user.openid === "apple:owner"));
      assert.ok(tables.users.some((user) => user.openid === db.DELETED_USER_OPENID));
      assert.deepStrictEqual(tables.vehicles.map((vehicle) => vehicle.id), [2]);
      assert.ok(!tables.votes.some((vote) => vote.user_openid === "apple:owner"));
      assert.ok(!tables.lot_reports.some((report) => report.user_openid === "apple:owner"));

      // 上报的停车场保留，但去掉上报人身份
      const ownLot = tables.parking_lots.find((lot) => lot.id === "lot-1");
      assert.strictEqual(ownLot.owner_openid, db.DELETED_USER_OPENID);
      assert.strictEqual(ownLot.owner_nickname, "");
      assert.strictEqual(ownLot.owner_avatar, "");
      // 他评价/反馈过的停车场重算计数
      const otherLot = tables.parking_lots.find((lot) => lot.id === "lot-2");
      assert.strictEqual(otherLot.upvotes, 0);
      assert.strictEqual(otherLot.credibility, 60);
      assert.strictEqual(otherLot.open_reports, 0);
      assert.strictEqual(otherLot.owner_openid, "wx-other");

      // 已注销：再删一次是 404
      assert.strictEqual((await deleteAccount(first.data.token)).statusCode, 404);
    });
  } finally {
    setAppleAuthForTests(null);
    db.resetSupabaseForTests();
  }
}

async function run() {
  testPricing();
  testRecommendation();
  testRecommendationSortingAndPaging();
  testRecognitionParsing();
  testServerAuthHelpers();
  await testServerRoutesRequireAuthAndLimitMultipart();
  await testSupabaseStorageUpload();
  await testSenseNovaClient();
  testUnknownPricingIsNotFree();
  testMockLoginOnlyOutsideProduction();
  await testDevelopmentLoginRoute();
  await testPersonalPassphraseLoginRoute();
  await testLotUpdateAndVoteCredibility();
  await testReportsDeleteAndProfileSync();
  testReportedLotsAreTaggedAndRankedLower();
  await testParkingLotEntrances();
  await testRouteDistanceService();
  testRouteBasedRecommendation();
  await testEntrancesMustBeNearLot();
  await testParkingLotListAttachesRouteDistances();
  testLadderSegmentPricing();
  testRecognitionWarnsAboutVehicleRules();
  testParkingAreaGeometry();
  await testParkingAreaStorage();
  await testAppleIdentityTokenVerification();
  await testAppleRevokeUsesSignedClientSecret();
  await testAppleLoginAndAccountDeletionRoutes();
  console.log("all tests passed");
}

run().catch((error) => {
  console.error(error);
  process.exit(1);
});
