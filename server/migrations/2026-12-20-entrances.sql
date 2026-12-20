-- 2026-12-20：停车场出入口
-- 在 Supabase SQL Editor 中执行一次。可重复执行。
-- 需要在部署新版后端之前执行（新版会写入 entrances 列、新的反馈类型）。

-- 1. 出入口列表：[{kind: entrance|exit|both, name, latitude, longitude, note}]
--    停车场原来的 latitude/longitude 保留为「中心点」。
ALTER TABLE parking_lots
  ADD COLUMN IF NOT EXISTS entrances JSONB NOT NULL DEFAULT '[]'::jsonb;

DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint WHERE conname = 'parking_lots_entrances_is_array'
  ) THEN
    ALTER TABLE parking_lots
      ADD CONSTRAINT parking_lots_entrances_is_array
      CHECK (jsonb_typeof(entrances) = 'array');
  END IF;
END $$;

-- 2. 反馈类型新增「出入口不对」
ALTER TABLE lot_reports DROP CONSTRAINT IF EXISTS lot_reports_type_check;
ALTER TABLE lot_reports
  ADD CONSTRAINT lot_reports_type_check
  CHECK (type IN ('price_wrong', 'closed', 'location_wrong', 'entrance_wrong', 'other'));

-- 3. 两点距离（米）。acos 的参数夹在 [-1, 1]，避免同一个点因浮点误差报错。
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

-- 4. 附近停车场：中心点或任意一个出入口在半径内都算。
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

NOTIFY pgrst, 'reload schema';
