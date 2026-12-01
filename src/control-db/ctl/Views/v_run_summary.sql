CREATE VIEW [ctl].[v_run_summary]
AS
SELECT r.run_id,
       r.cadence_group,
       r.run_mode,
       r.status,
       r.started_at,
       r.ended_at,
       DATEDIFF(SECOND, r.started_at, ISNULL(r.ended_at, SYSUTCDATETIME())) AS duration_s,
       SUM(CASE WHEN s.status = N'Succeeded' THEN 1 ELSE 0 END) AS succeeded,
       SUM(CASE WHEN s.status = N'Failed'    THEN 1 ELSE 0 END) AS failed,
       SUM(CASE WHEN s.status = N'Blocked'   THEN 1 ELSE 0 END) AS blocked,
       SUM(CASE WHEN s.status = N'Skipped'   THEN 1 ELSE 0 END) AS skipped,
       SUM(CASE WHEN s.status IN (N'Pending', N'Running') THEN 1 ELSE 0 END) AS open_steps,
       SUM(ISNULL(s.rows_affected, 0)) AS rows_affected
FROM ctl.run AS r
LEFT JOIN ctl.run_step AS s ON s.run_id = r.run_id
GROUP BY r.run_id, r.cadence_group, r.run_mode, r.status, r.started_at, r.ended_at;
GO
