-- 2026-12-20：停车场范围（多边形）
-- 在 Supabase SQL Editor 中执行一次。可重复执行。
-- 在 2026-12-20-entrances.sql 之后执行，并且要在部署新版后端之前执行（新版会写入 area 列）。

-- 范围顶点：[{latitude, longitude}, ...]，至少 3 个点、首尾不重复；空数组表示没圈范围。
ALTER TABLE parking_lots
  ADD COLUMN IF NOT EXISTS area JSONB NOT NULL DEFAULT '[]'::jsonb;

DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint WHERE conname = 'parking_lots_area_is_array'
  ) THEN
    ALTER TABLE parking_lots
      ADD CONSTRAINT parking_lots_area_is_array
      CHECK (jsonb_typeof(area) = 'array');
  END IF;
END $$;

NOTIFY pgrst, 'reload schema';
