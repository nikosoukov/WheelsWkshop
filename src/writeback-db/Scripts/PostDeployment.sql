/*
  Post-deployment (runs on every dacpac publish, both targets). Idempotent: registers the demo entity and its
  watermark only when missing, so re-publishing never resets a running writeback or overwrites edited config.
*/
SET NOCOUNT ON;

IF NOT EXISTS (SELECT 1 FROM wb.writeback_entity WHERE entity_name = 'fuel_transaction')
    INSERT wb.writeback_entity (entity_name, source_table, key_columns, staging_table, target_table, merge_proc,
                                hash_columns, amount_column, is_active, notes)
    VALUES ('fuel_transaction',
            'lh_bronze.dbo.fuel_transaction',
            'transaction_id',
            'wb_stg.fuel_transaction',
            'wb.fuel_transaction',
            'wb.usp_merge_fuel_transaction',
            'transaction_id,card_number_masked,vehicle_id,driver_id,merchant_id,txn_ts,gallons,unit_price,amount,odometer,product',
            'amount',
            1,
            N'Demo writeback of the synthetic Bronze fuel transactions (illustrative).');

IF NOT EXISTS (SELECT 1 FROM wb.writeback_watermark WHERE entity_name = 'fuel_transaction')
    INSERT wb.writeback_watermark (entity_name, last_bronze_version, last_run_id)
    VALUES ('fuel_transaction', -1, NULL);
GO
