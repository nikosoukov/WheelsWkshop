-- Run log (sqldb_control): last 50 production runs with step counts and duration.
SELECT TOP (50) run_id, cadence_group, run_mode, status, started_at, ended_at, duration_s,
       succeeded, failed, blocked, skipped, open_steps, rows_affected
FROM ctl.v_run_summary
WHERE run_mode <> N'test'
ORDER BY started_at DESC;

-- Step detail of the latest run
SELECT s.wave, e.entity_name, s.status, s.started_at, s.ended_at,
       DATEDIFF(SECOND, s.started_at, s.ended_at) AS duration_s, s.rows_affected,
       be.entity_name AS blocked_by, LEFT(s.error_message, 300) AS error_message
FROM ctl.run_step AS s
JOIN ctl.entity AS e ON e.entity_id = s.entity_id
LEFT JOIN ctl.entity AS be ON be.entity_id = s.blocked_by_entity_id
WHERE s.run_id = (SELECT TOP (1) run_id FROM ctl.run WHERE run_mode <> N'test' ORDER BY started_at DESC)
ORDER BY s.wave, e.entity_name;
