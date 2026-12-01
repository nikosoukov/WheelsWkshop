-- Blocked chains: for every failed step in the last 7 days, which downstream entities it blocked.
SELECT r.run_id, r.started_at, fe.entity_name AS failed_entity, LEFT(f.error_message, 300) AS failure,
       STRING_AGG(be.entity_name, N' -> ') WITHIN GROUP (ORDER BY b.wave) AS blocked_downstream,
       COUNT(b.entity_id) AS blocked_count
FROM ctl.run AS r
JOIN ctl.run_step AS f ON f.run_id = r.run_id AND f.status = N'Failed'
JOIN ctl.entity AS fe ON fe.entity_id = f.entity_id
LEFT JOIN ctl.run_step AS b ON b.run_id = r.run_id AND b.status = N'Blocked' AND b.blocked_by_entity_id = f.entity_id
LEFT JOIN ctl.entity AS be ON be.entity_id = b.entity_id
WHERE r.started_at > DATEADD(DAY, -7, SYSUTCDATETIME())
GROUP BY r.run_id, r.started_at, fe.entity_name, f.error_message
ORDER BY r.started_at DESC;
