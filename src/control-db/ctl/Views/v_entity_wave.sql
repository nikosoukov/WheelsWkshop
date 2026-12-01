-- Topological "wave" of every ACTIVE entity: wave 1 = no active upstream;
-- otherwise 1 + the longest upstream path. Entities on (or downstream of) a cycle
-- are not reachable from wave 1 and therefore do not appear here - see
-- ctl.v_entity_cycle; ctl.usp_run_start refuses to start while a cycle exists.
CREATE VIEW [ctl].[v_entity_wave]
AS
WITH active_dep AS (
    SELECT d.entity_id, d.depends_on_entity_id
    FROM ctl.entity_dependency AS d
    JOIN ctl.entity AS e ON e.entity_id = d.entity_id            AND e.is_active = 1
    JOIN ctl.entity AS u ON u.entity_id = d.depends_on_entity_id AND u.is_active = 1
),
walk AS (
    SELECT e.entity_id,
           1 AS lvl,
           CAST(CONCAT(N'/', e.entity_id, N'/') AS nvarchar(4000)) AS path
    FROM ctl.entity AS e
    WHERE e.is_active = 1
      AND NOT EXISTS (SELECT 1 FROM active_dep AS a WHERE a.entity_id = e.entity_id)
    UNION ALL
    SELECT a.entity_id,
           w.lvl + 1,
           CAST(CONCAT(w.path, a.entity_id, N'/') AS nvarchar(4000))
    FROM walk AS w
    JOIN active_dep AS a ON a.depends_on_entity_id = w.entity_id
    WHERE CHARINDEX(CONCAT(N'/', a.entity_id, N'/'), w.path) = 0   -- cycle guard
      AND w.lvl < 90
)
SELECT e.entity_id,
       e.entity_name,
       e.domain,
       e.cadence_group,
       e.target_proc,
       MAX(w.lvl) AS wave
FROM ctl.entity AS e
JOIN walk AS w ON w.entity_id = e.entity_id
GROUP BY e.entity_id, e.entity_name, e.domain, e.cadence_group, e.target_proc;
GO
