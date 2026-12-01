-- Detects dependency cycles among active entities (returns one row per entity on a cycle).
CREATE VIEW [ctl].[v_entity_cycle]
AS
WITH active_dep AS (
    SELECT d.entity_id, d.depends_on_entity_id
    FROM ctl.entity_dependency AS d
    JOIN ctl.entity AS e ON e.entity_id = d.entity_id            AND e.is_active = 1
    JOIN ctl.entity AS u ON u.entity_id = d.depends_on_entity_id AND u.is_active = 1
),
walk AS (
    SELECT d.entity_id AS start_id,
           d.depends_on_entity_id AS cur_id,
           CAST(CONCAT(N'/', d.entity_id, N'/', d.depends_on_entity_id, N'/') AS nvarchar(4000)) AS path,
           1 AS depth
    FROM active_dep AS d
    UNION ALL
    SELECT w.start_id,
           a.depends_on_entity_id,
           CAST(CONCAT(w.path, a.depends_on_entity_id, N'/') AS nvarchar(4000)),
           w.depth + 1
    FROM walk AS w
    JOIN active_dep AS a ON a.entity_id = w.cur_id
    WHERE w.cur_id <> w.start_id
      AND w.depth < 90
      AND (a.depends_on_entity_id = w.start_id
           OR CHARINDEX(CONCAT(N'/', a.depends_on_entity_id, N'/'), w.path) = 0)
)
SELECT DISTINCT w.start_id AS entity_id,
       e.entity_name,
       w.path AS cycle_path
FROM walk AS w
JOIN ctl.entity AS e ON e.entity_id = w.start_id
WHERE w.cur_id = w.start_id;
GO
