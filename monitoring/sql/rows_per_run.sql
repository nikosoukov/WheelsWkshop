-- Rows affected per run and entity (last 14 days, production runs only) - pivot-friendly.
SELECT CAST(r.started_at AS date) AS run_date, r.run_id, e.entity_name, s.status, s.rows_affected,
       DATEDIFF(SECOND, s.started_at, s.ended_at) AS duration_s
FROM ctl.run AS r
JOIN ctl.run_step AS s ON s.run_id = r.run_id
JOIN ctl.entity AS e ON e.entity_id = s.entity_id
WHERE r.started_at > DATEADD(DAY, -14, SYSUTCDATETIME()) AND r.run_mode <> N'test'
ORDER BY r.started_at DESC, s.wave, e.entity_name;
