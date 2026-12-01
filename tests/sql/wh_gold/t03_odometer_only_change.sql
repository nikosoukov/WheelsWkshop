-- The "Fact_Asset odometer" question: vehicles whose ONLY change is a new odometer reading
-- (source 'telematics' in demo batch 2; vehicle row untouched, no new transactions) must have
-- their snapshot updated through the changed-key set.
DECLARE @n bigint, @bad bigint, @single bigint, @msg varchar(2048);

SELECT @n      = COUNT(*),
       @bad    = SUM(CASE WHEN s.last_odometer = t.max_odo AND s.last_odometer_source = 'telematics' THEN 0 ELSE 1 END),
       @single = SUM(CASE WHEN vc.versions = 1 THEN 1 ELSE 0 END)
FROM (SELECT CAST(o.vehicle_bk AS varchar(20)) AS vehicle_bk, MAX(o.odometer) AS max_odo
      FROM lh_silver_sc.dbo.odometer_reading AS o
      WHERE o.source = 'telematics' AND o._change_type = 'insert'
      GROUP BY o.vehicle_bk) AS t
LEFT JOIN fuel.fact_asset_snapshot AS s ON s.vehicle_bk = t.vehicle_bk
LEFT JOIN (SELECT vehicle_bk, COUNT(*) AS versions FROM masterdata.dim_vehicle GROUP BY vehicle_bk) AS vc
       ON vc.vehicle_bk = t.vehicle_bk;

IF ISNULL(@n, 0) = 0
    SELECT 'SKIP' AS status, 'No odometer-only change in Silver yet - load batch 2' AS detail;
ELSE
BEGIN
    IF @bad > 0
    BEGIN
        SET @msg = CONCAT(@bad, ' of ', @n, ' odometer-only vehicles NOT updated in fuel.fact_asset_snapshot');
        THROW 52021, @msg, 1;
    END
    SELECT 'PASS' AS status,
           CONCAT(@n, ' odometer-only vehicles updated (', @single, ' with an unchanged single-version vehicle row)') AS detail;
END
