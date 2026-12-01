-- Deleted fuel transactions are soft-deleted (is_deleted = 1), never physically removed.
DECLARE @deleted bigint, @present bigint, @not_flagged bigint, @msg varchar(2048);

SELECT @deleted = COUNT(*), @present = COUNT(f.fuel_txn_bk),
       @not_flagged = SUM(CASE WHEN f.fuel_txn_bk IS NOT NULL AND f.is_deleted = 0 THEN 1 ELSE 0 END)
FROM (SELECT x.fuel_txn_bk, x._change_type
      FROM (SELECT CAST(t.fuel_txn_bk AS varchar(40)) AS fuel_txn_bk, t._change_type,
                   ROW_NUMBER() OVER (PARTITION BY t.fuel_txn_bk ORDER BY t._commit_version DESC) AS rn
            FROM lh_silver_sc.dbo.fuel_transaction AS t
            WHERE t._change_type IN ('insert', 'update_postimage', 'delete') AND t.fuel_txn_bk IS NOT NULL) AS x
      WHERE x.rn = 1 AND x._change_type = 'delete') AS d
LEFT JOIN fuel.fact_fuel_txn AS f ON f.fuel_txn_bk = d.fuel_txn_bk;

IF ISNULL(@deleted, 0) = 0
    SELECT 'SKIP' AS status, 'No deleted transaction in Silver yet - load batch 2' AS detail;
ELSE
BEGIN
    IF @not_flagged > 0 BEGIN SET @msg = CONCAT(@not_flagged, ' deleted transactions not flagged is_deleted = 1'); THROW 52031, @msg, 1; END
    IF @present < @deleted BEGIN SET @msg = CONCAT(@deleted - @present, ' deleted transactions physically missing from the fact'); THROW 52032, @msg, 1; END
    SELECT 'PASS' AS status, CONCAT(@deleted, ' deleted transactions kept and flagged') AS detail;
END
