-- Generates calendar rows that do not exist yet (no recursive CTE: digit cross join).
CREATE PROCEDURE [masterdata].[usp_load_dim_date]
    @run_id     varchar(64),
    @start_date date = '2020-01-01',
    @end_date   date = '2030-12-31'
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @days int = DATEDIFF(DAY, @start_date, @end_date) + 1;
    DECLARE @rows bigint = 0;

    BEGIN TRY
        BEGIN TRANSACTION;

        INSERT INTO masterdata.dim_date (date_sk, date_value, year_num, quarter_num, month_num, month_name, year_month,
                                         day_of_month, day_of_week, day_name, week_of_year, is_weekend, inserted_run_id)
        SELECT YEAR(d.dt) * 10000 + MONTH(d.dt) * 100 + DAY(d.dt),
               d.dt,
               YEAR(d.dt),
               DATEPART(QUARTER, d.dt),
               MONTH(d.dt),
               DATENAME(MONTH, d.dt),
               CONCAT(YEAR(d.dt), '-', RIGHT(CONCAT('0', MONTH(d.dt)), 2)),
               DAY(d.dt),
               DATEPART(WEEKDAY, d.dt),
               DATENAME(WEEKDAY, d.dt),
               DATEPART(WEEK, d.dt),
               CASE WHEN DATENAME(WEEKDAY, d.dt) IN ('Saturday', 'Sunday') THEN 1 ELSE 0 END,
               @run_id
        FROM (
            SELECT DATEADD(DAY, n.n, @start_date) AS dt
            FROM (
                SELECT a.d + b.d * 10 + c.d * 100 + e.d * 1000 + f.d * 10000 AS n
                FROM       (VALUES (0),(1),(2),(3),(4),(5),(6),(7),(8),(9)) AS a(d)
                CROSS JOIN (VALUES (0),(1),(2),(3),(4),(5),(6),(7),(8),(9)) AS b(d)
                CROSS JOIN (VALUES (0),(1),(2),(3),(4),(5),(6),(7),(8),(9)) AS c(d)
                CROSS JOIN (VALUES (0),(1),(2),(3),(4),(5),(6),(7),(8),(9)) AS e(d)
                CROSS JOIN (VALUES (0),(1),(2),(3),(4),(5),(6),(7),(8),(9)) AS f(d)
            ) AS n
            WHERE n.n < @days
        ) AS d
        WHERE NOT EXISTS (SELECT 1 FROM masterdata.dim_date AS x WHERE x.date_value = d.dt);
        SET @rows = @@ROWCOUNT;

        COMMIT TRANSACTION;
        SELECT @rows AS rows_affected;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH;
END
GO
