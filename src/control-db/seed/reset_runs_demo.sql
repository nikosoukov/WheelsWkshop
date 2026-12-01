/*
  DEMO RESET of run history in sqldb_control (keeps entities, dependencies, sources, readiness).
  NEVER run outside a demo environment.
*/
SET NOCOUNT ON;
DELETE FROM ctl.run_step;
DELETE FROM ctl.run;
UPDATE ctl.fault_injection SET is_active = 0, updated_at = SYSUTCDATETIME();
SELECT N'sqldb_control run history reset' AS status;
