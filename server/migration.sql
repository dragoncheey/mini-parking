-- =============================================================================
-- Mini Parking – Supabase (PostgreSQL) Migration
-- Execute this in the Supabase Dashboard → SQL Editor
-- =============================================================================

-- 用户表
CREATE TABLE IF NOT EXISTS users (
  id BIGSERIAL PRIMARY KEY,
  openid TEXT UNIQUE NOT NULL,
  nickname TEXT DEFAULT '',
  avatar_url TEXT DEFAULT '',
  created_at TIMESTAMPTZ DEFAULT NOW()
);

-- 停车场表
CREATE TABLE IF NOT EXISTS parking_lots (
  id TEXT PRIMARY KEY,  -- UUID string
  name TEXT NOT NULL,
  address TEXT DEFAULT '',
  latitude DOUBLE PRECISION NOT NULL,
  longitude DOUBLE PRECISION NOT NULL,
  entrance_tip TEXT DEFAULT '',
  availability TEXT DEFAULT 'unknown' CHECK (availability IN ('unknown','plenty','few','full')),
  walk_extra_minutes INTEGER DEFAULT 0,
  pricing JSONB NOT NULL,  -- {default: {free_minutes, unit_minutes, unit_price, daily_cap}, new_energy: {...}, tiers: [...]}
  evidence_photos JSONB DEFAULT '[]'::jsonb,
  owner_openid TEXT NOT NULL REFERENCES users(openid),
  owner_nickname TEXT DEFAULT '',
  owner_avatar TEXT DEFAULT '',
  source TEXT DEFAULT 'user',
  parking_type TEXT NOT NULL DEFAULT 'unknown' CHECK (parking_type IN ('unknown','offstreet','street')),
  open_reports INTEGER NOT NULL DEFAULT 0,
  entrances JSONB NOT NULL DEFAULT '[]'::jsonb CONSTRAINT parking_lots_entrances_is_array CHECK (jsonb_typeof(entrances) = 'array'),  -- 出入口 [{kind, name, latitude, longitude, note}]
  area JSONB NOT NULL DEFAULT '[]'::jsonb CONSTRAINT parking_lots_area_is_array CHECK (jsonb_typeof(area) = 'array'),  -- 范围顶点 [{latitude, longitude}]，空数组 = 没圈范围
  upvotes INTEGER DEFAULT 0,
  downvotes INTEGER DEFAULT 0,
  credibility DOUBLE PRECISION DEFAULT 60,
  created_at TIMESTAMPTZ DEFAULT NOW(),
  updated_at TIMESTAMPTZ DEFAULT NOW()
);

-- 投票表
CREATE TABLE IF NOT EXISTS votes (
  id BIGSERIAL PRIMARY KEY,
  user_openid TEXT NOT NULL REFERENCES users(openid),
  lot_id TEXT NOT NULL REFERENCES parking_lots(id),
  type TEXT NOT NULL CHECK (type IN ('up', 'down')),
  created_at TIMESTAMPTZ DEFAULT NOW(),
  UNIQUE(user_openid, lot_id)
);

-- 车主反馈表
CREATE TABLE IF NOT EXISTS lot_reports (
  id BIGSERIAL PRIMARY KEY,
  lot_id TEXT NOT NULL REFERENCES parking_lots(id) ON DELETE CASCADE,
  user_openid TEXT NOT NULL REFERENCES users(openid),
  type TEXT NOT NULL CONSTRAINT lot_reports_type_check CHECK (type IN ('price_wrong', 'closed', 'location_wrong', 'entrance_wrong', 'other')),
  note TEXT NOT NULL DEFAULT '',
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  resolved_at TIMESTAMPTZ
);

-- 车辆表
CREATE TABLE IF NOT EXISTS vehicles (
  id BIGSERIAL PRIMARY KEY,
  user_openid TEXT NOT NULL REFERENCES users(openid),
  plate TEXT NOT NULL,
  type TEXT NOT NULL CHECK (type IN ('fuel', 'new_energy')),
  created_at TIMESTAMPTZ DEFAULT NOW(),
  UNIQUE(user_openid, plate)
);

-- 地理位置查询函数（中心点或任意出入口在半径内）
-- 两点距离（米）。acos 的参数夹在 [-1, 1]，避免同一个点因浮点误差报错。
CREATE OR REPLACE FUNCTION parking_distance_m(
  lat1 DOUBLE PRECISION, lng1 DOUBLE PRECISION,
  lat2 DOUBLE PRECISION, lng2 DOUBLE PRECISION
) RETURNS DOUBLE PRECISION AS $$
  SELECT 6371000 * acos(LEAST(1, GREATEST(-1,
    cos(radians(lat1)) * cos(radians(lat2)) *
    cos(radians(lng2) - radians(lng1)) +
    sin(radians(lat1)) * sin(radians(lat2))
  )));
$$ LANGUAGE sql IMMUTABLE;

-- 附近停车场：中心点或任意一个出入口在半径内都算。
CREATE OR REPLACE FUNCTION nearby_parking_lots(lat DOUBLE PRECISION, lng DOUBLE PRECISION, radius_meters DOUBLE PRECISION)
RETURNS SETOF parking_lots AS $$
  SELECT p.*
  FROM parking_lots p
  WHERE parking_distance_m(lat, lng, p.latitude, p.longitude) <= radius_meters
     OR EXISTS (
       SELECT 1
       FROM jsonb_array_elements(p.entrances) AS e
       WHERE (e->>'latitude') IS NOT NULL
         AND (e->>'longitude') IS NOT NULL
         AND parking_distance_m(lat, lng, (e->>'latitude')::double precision, (e->>'longitude')::double precision) <= radius_meters
     );
$$ LANGUAGE sql STABLE;

-- 索引
CREATE INDEX IF NOT EXISTS idx_parking_lots_location ON parking_lots(latitude, longitude);
CREATE INDEX IF NOT EXISTS idx_votes_lot ON votes(lot_id);
CREATE INDEX IF NOT EXISTS idx_vehicles_user ON vehicles(user_openid);
CREATE INDEX IF NOT EXISTS idx_lot_reports_open ON lot_reports(lot_id) WHERE resolved_at IS NULL;
