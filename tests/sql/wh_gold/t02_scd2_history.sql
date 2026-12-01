-- SCD2: changed vehicles keep their history; versions are contiguous (expired.effective_to = next.effective_from).
DECLARE @multi bigint, @gaps bigint, @no_current bigint, @msg varchar(2048);

SELECT @multi = COUNT(*) FROM (SELECT vehicle_bk FROM masterdata.dim_vehicle WHERE vehicle_sk <> -1
                               GROUP BY vehicle_bk HAVING COUNT(*) > 1) AS x;

SELECT @gaps = COUNT(*)
FROM (SELECT v.vehicle_bk, v.effective_to,
             LEAD(v.effective_from) OVER (PARTITION BY v.vehicle_bk ORDER BY v.effective_from, v.vehicle_sk) AS next_from
      FROM masterdata.dim_vehicle AS v
      WHERE v.vehicle_sk <> -1) AS x
WHERE x.next_from IS NOT NULL AND x.effective_to <> x.next_from;

SELECT @no_current = COUNT(*)
FROM (SELECT vehicle_bk FROM masterdata.dim_vehicle WHERE vehicle_sk <> -1
      GROUP BY vehicle_bk
      HAVING SUM(CASE WHEN is_current = 1 THEN 1 ELSE 0 END) = 0
         AND SUM(CASE WHEN is_deleted = 1 THEN 1 ELSE 0 END) = 0) AS x;

IF @gaps > 0 BEGIN SET @msg = CONCAT('dim_vehicle: ', @gaps, ' non-contiguous SCD2 versions'); THROW 52011, @msg, 1; END
IF @no_current > 0 BEGIN SET @msg = CONCAT('dim_vehicle: ', @no_current, ' live vehicles without a current row'); THROW 52012, @msg, 1; END

IF @multi = 0
    SELECT 'SKIP' AS status, 'No SCD2 history yet - load Silver batch 2 and run the pipeline' AS detail;
ELSE
    SELECT 'PASS' AS status, CONCAT(@multi, ' vehicles with history; versions contiguous') AS detail;
