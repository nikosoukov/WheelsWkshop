-- Same fuel spend in the SQL contract view and in the fact (the model measure uses the same
-- definition: SUM(amount) of non-deleted rows; compare with tests/dax/parity.dax).
DECLARE @from date = DATEADD(DAY, -30, CAST(SYSUTCDATETIME() AS date));
DECLARE @view_all decimal(38, 2), @fact_all decimal(38, 2), @view_c decimal(38, 2), @fact_c decimal(38, 2), @msg varchar(2048);

SELECT @view_all = SUM(fuel_spend) FROM rpt_fuel.v_fuel_spend_daily;
SELECT @fact_all = SUM(amount) FROM fuel.fact_fuel_txn WHERE is_deleted = 0;

SELECT @view_c = SUM(fuel_spend) FROM rpt_fuel.v_fuel_spend_daily WHERE client_bk = 'CL-0001' AND txn_date >= @from;
SELECT @fact_c = SUM(f.amount)
FROM fuel.fact_fuel_txn AS f
JOIN masterdata.dim_date AS d ON d.date_sk = f.date_sk
WHERE f.is_deleted = 0 AND f.client_bk = 'CL-0001' AND d.date_value >= @from;

IF ABS(ISNULL(@view_all, 0) - ISNULL(@fact_all, 0)) > 0.005
BEGIN SET @msg = CONCAT('Total mismatch: view=', @view_all, ' fact=', @fact_all); THROW 52081, @msg, 1; END
IF ABS(ISNULL(@view_c, 0) - ISNULL(@fact_c, 0)) > 0.005
BEGIN SET @msg = CONCAT('CL-0001 last 30 days mismatch: view=', @view_c, ' fact=', @fact_c); THROW 52082, @msg, 1; END

SELECT 'PASS' AS status, CONCAT('Fuel Spend total=', @fact_all, ' | CL-0001 since ', @from, '=', ISNULL(@fact_c, 0),
                              ' (compare with tests/dax/parity.dax)') AS detail;
