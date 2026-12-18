-- 2026-12-18：停车场类型、车主反馈
-- 在 Supabase SQL Editor 中执行一次。可重复执行。
-- 需要在部署新版后端之前执行（新版会写入 parking_type / open_reports 列）。

-- 1. 停车场类型：offstreet 停车场/车库，street 路边停车位，unknown 老数据
ALTER TABLE parking_lots
  ADD COLUMN IF NOT EXISTS parking_type TEXT NOT NULL DEFAULT 'unknown';

DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint WHERE conname = 'parking_lots_parking_type_check'
  ) THEN
    ALTER TABLE parking_lots
      ADD CONSTRAINT parking_lots_parking_type_check
      CHECK (parking_type IN ('unknown', 'offstreet', 'street'));
  END IF;
END $$;

-- 2. 未处理的车主反馈数（列表页显示「有车主反馈」并参与排序）
ALTER TABLE parking_lots
  ADD COLUMN IF NOT EXISTS open_reports INTEGER NOT NULL DEFAULT 0;

-- 3. 车主反馈表
CREATE TABLE IF NOT EXISTS lot_reports (
  id BIGSERIAL PRIMARY KEY,
  lot_id TEXT NOT NULL REFERENCES parking_lots(id) ON DELETE CASCADE,
  user_openid TEXT NOT NULL REFERENCES users(openid),
  type TEXT NOT NULL CHECK (type IN ('price_wrong', 'closed', 'location_wrong', 'other')),
  note TEXT NOT NULL DEFAULT '',
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  resolved_at TIMESTAMPTZ
);

CREATE INDEX IF NOT EXISTS idx_lot_reports_open ON lot_reports(lot_id) WHERE resolved_at IS NULL;

-- 4. nearby_parking_lots 返回 SETOF parking_lots，新增列会自动带上；
--    重新创建一次以确保函数签名与表结构同步。
CREATE OR REPLACE FUNCTION nearby_parking_lots(lat DOUBLE PRECISION, lng DOUBLE PRECISION, radius_meters DOUBLE PRECISION)
RETURNS SETOF parking_lots AS $$
  SELECT *
  FROM parking_lots
  WHERE (
    6371000 * acos(
      cos(radians(lat)) * cos(radians(latitude)) *
      cos(radians(longitude) - radians(lng)) +
      sin(radians(lat)) * sin(radians(latitude))
    )
  ) <= radius_meters;
$$ LANGUAGE sql STABLE;

-- 让 PostgREST 立即识别新列和新表
NOTIFY pgrst, 'reload schema';
