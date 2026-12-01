/*
  DEMO RESET of the writeback target (keeps schema, configuration and grants). NEVER run outside a demo environment.
  Pair it with nb_seed_bronze_fuel batch=reset (Bronze restarts at Delta version 0, so the watermark goes back to -1).
*/
SET NOCOUNT ON;
TRUNCATE TABLE wb.fuel_transaction;
TRUNCATE TABLE wb_stg.fuel_transaction;
DELETE FROM wb.writeback_run;
UPDATE wb.writeback_watermark
   SET last_bronze_version = -1, last_run_id = NULL, updated_at_utc = SYSUTCDATETIME()
 WHERE entity_name = 'fuel_transaction';
SELECT 'writeback target reset: 0 rows, watermark -1' AS status;
GO
