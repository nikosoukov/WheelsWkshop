-- Freshness vs SLA: last successful load per entity compared with ctl.entity.sla_minutes,
-- plus the Silver readiness of its sources.
WITH last_ok AS (
    SELECT s.entity_id, MAX(s.ended_at) AS last_success
    FROM ctl.run_step AS s
    JOIN ctl.run AS r ON r.run_id = s.run_id
    WHERE s.status = N'Succeeded' AND r.run_mode <> N'test'
    GROUP BY s.entity_id
)
SELECT e.entity_name, e.cadence_group, e.sla_minutes, lo.last_success,
       DATEDIFF(MINUTE, lo.last_success, SYSUTCDATETIME()) AS minutes_since_success,
       CASE WHEN lo.last_success IS NULL THEN N'NEVER'
            WHEN DATEDIFF(MINUTE, lo.last_success, SYSUTCDATETIME()) > e.sla_minutes THEN N'BREACH'
            ELSE N'OK' END AS sla_status,
       (SELECT MIN(sr.ready_through_ts)
        FROM ctl.entity_source AS es
        LEFT JOIN ctl.silver_readiness AS sr ON sr.source_object = es.source_object
        WHERE es.entity_id = e.entity_id) AS oldest_source_ready_through
FROM ctl.entity AS e
LEFT JOIN last_ok AS lo ON lo.entity_id = e.entity_id
WHERE e.is_active = 1
ORDER BY sla_status DESC, e.entity_name;
