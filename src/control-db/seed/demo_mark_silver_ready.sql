/*
  DEMO / RECOVERY helper: marks every Fuel Silver source as ready "now".
  In production the Bronze->Silver framework calls ctl.usp_set_silver_readiness itself.
*/
DECLARE @now datetime2(6) = SYSUTCDATETIME();
EXEC ctl.usp_set_silver_readiness N'lh_silver.dbo.client',           @now, N'demo';
EXEC ctl.usp_set_silver_readiness N'lh_silver.dbo.driver',           @now, N'demo';
EXEC ctl.usp_set_silver_readiness N'lh_silver.dbo.merchant',         @now, N'demo';
EXEC ctl.usp_set_silver_readiness N'lh_silver.dbo.vehicle',          @now, N'demo';
EXEC ctl.usp_set_silver_readiness N'lh_silver.dbo.fuel_transaction', @now, N'demo';
EXEC ctl.usp_set_silver_readiness N'lh_silver.dbo.odometer_reading', @now, N'demo';
SELECT * FROM ctl.silver_readiness ORDER BY source_object;
