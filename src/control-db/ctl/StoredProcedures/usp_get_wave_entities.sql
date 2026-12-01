-- Entities of one wave that are still Pending. In run_mode 'test', an active
-- ctl.fault_injection row swaps the proc for etl.usp_inject_failure.
CREATE PROCEDURE [ctl].[usp_get_wave_entities]
    @run_id varchar(64),
    @wave   int
AS
BEGIN
    SET NOCOUNT ON;

    SELECT s.entity_id,
           e.entity_name,
           e.target_warehouse,
           CASE WHEN r.run_mode = N'test' AND fi.is_active = 1
                THEN N'etl.usp_inject_failure'
                ELSE e.target_proc END AS target_proc,
           s.wave
    FROM ctl.run_step AS s
    JOIN ctl.run      AS r ON r.run_id = s.run_id
    JOIN ctl.entity   AS e ON e.entity_id = s.entity_id
    LEFT JOIN ctl.fault_injection AS fi ON fi.entity_id = s.entity_id
    WHERE s.run_id = @run_id
      AND s.wave   = @wave
      AND s.status = N'Pending'
    ORDER BY e.entity_name;
END
GO
