CREATE VIEW [etl].[v_watermark_current]
AS
SELECT w.entity_name,
       w.source_object,
       w.last_watermark,
       w.last_run_id,
       w.updated_at
FROM (
    SELECT wm.entity_name,
           wm.source_object,
           wm.last_watermark,
           wm.last_run_id,
           wm.updated_at,
           ROW_NUMBER() OVER (PARTITION BY wm.entity_name, wm.source_object
                              ORDER BY wm.last_watermark DESC, wm.updated_at DESC) AS rn
    FROM etl.watermark AS wm
) AS w
WHERE w.rn = 1;
GO
