-- -1 "Unknown" members, inserted with IDENTITY_INSERT (one table per session at a time),
-- followed by DBCC CHECKIDENT RESEED so generated keys never collide.
IF NOT EXISTS (SELECT 1 FROM masterdata.dim_client WHERE client_sk = -1)
BEGIN
    SET IDENTITY_INSERT masterdata.dim_client ON;
    INSERT INTO masterdata.dim_client (client_sk, client_bk, client_name, industry, hq_state, account_tier, row_hash,
                                       is_deleted, source_commit_ts, inserted_run_id, updated_run_id, inserted_at, updated_at)
    VALUES (-1, 'UNKNOWN', 'Unknown client', 'Unknown', NULL, 'Unknown', NULL,
            0, NULL, 'BOOTSTRAP', 'BOOTSTRAP', SYSUTCDATETIME(), SYSUTCDATETIME());
    SET IDENTITY_INSERT masterdata.dim_client OFF;
    DBCC CHECKIDENT ('masterdata.dim_client', RESEED);
END
GO
IF NOT EXISTS (SELECT 1 FROM masterdata.dim_driver WHERE driver_sk = -1)
BEGIN
    SET IDENTITY_INSERT masterdata.dim_driver ON;
    INSERT INTO masterdata.dim_driver (driver_sk, driver_bk, client_bk, driver_name, license_state, row_hash,
                                       is_deleted, source_commit_ts, inserted_run_id, updated_run_id, inserted_at, updated_at)
    VALUES (-1, 'UNKNOWN', 'UNKNOWN', 'Unknown driver', NULL, NULL,
            0, NULL, 'BOOTSTRAP', 'BOOTSTRAP', SYSUTCDATETIME(), SYSUTCDATETIME());
    SET IDENTITY_INSERT masterdata.dim_driver OFF;
    DBCC CHECKIDENT ('masterdata.dim_driver', RESEED);
END
GO
IF NOT EXISTS (SELECT 1 FROM masterdata.dim_merchant WHERE merchant_sk = -1)
BEGIN
    SET IDENTITY_INSERT masterdata.dim_merchant ON;
    INSERT INTO masterdata.dim_merchant (merchant_sk, merchant_bk, merchant_name, brand, city, state, is_in_network, row_hash,
                                         is_deleted, source_commit_ts, inserted_run_id, updated_run_id, inserted_at, updated_at)
    VALUES (-1, 'UNKNOWN', 'Unknown merchant', 'Unknown', NULL, NULL, 0, NULL,
            0, NULL, 'BOOTSTRAP', 'BOOTSTRAP', SYSUTCDATETIME(), SYSUTCDATETIME());
    SET IDENTITY_INSERT masterdata.dim_merchant OFF;
    DBCC CHECKIDENT ('masterdata.dim_merchant', RESEED);
END
GO
IF NOT EXISTS (SELECT 1 FROM masterdata.dim_vehicle WHERE vehicle_sk = -1)
BEGIN
    SET IDENTITY_INSERT masterdata.dim_vehicle ON;
    INSERT INTO masterdata.dim_vehicle (vehicle_sk, vehicle_bk, client_bk, vin, make, model, model_year, fuel_type, status,
                                        row_hash, effective_from, effective_to, is_current, is_deleted,
                                        inserted_run_id, updated_run_id, inserted_at, updated_at)
    VALUES (-1, 'UNKNOWN', 'UNKNOWN', NULL, 'Unknown', 'Unknown', NULL, 'Unknown', 'Unknown',
            NULL, CAST('1900-01-01' AS datetime2(6)), CAST('9999-12-31' AS datetime2(6)), 1, 0,
            'BOOTSTRAP', 'BOOTSTRAP', SYSUTCDATETIME(), SYSUTCDATETIME());
    SET IDENTITY_INSERT masterdata.dim_vehicle OFF;
    DBCC CHECKIDENT ('masterdata.dim_vehicle', RESEED);
END
GO
IF NOT EXISTS (SELECT 1 FROM masterdata.dim_date WHERE date_sk = -1)
    INSERT INTO masterdata.dim_date (date_sk, date_value, year_num, quarter_num, month_num, month_name, year_month,
                                     day_of_month, day_of_week, day_name, week_of_year, is_weekend, inserted_run_id)
    VALUES (-1, '1900-01-01', 1900, 1, 1, 'Unknown', '1900-01', 1, 1, 'Unknown', 1, 0, 'BOOTSTRAP');
GO
