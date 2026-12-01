-- Calendar 2020-01-01 .. 2030-12-31 (inserts only missing dates).
EXEC masterdata.usp_load_dim_date @run_id = 'BOOTSTRAP', @start_date = '2020-01-01', @end_date = '2030-12-31';
GO
