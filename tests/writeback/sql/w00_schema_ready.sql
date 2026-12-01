-- W00 (smoke, any state): writeback objects, entity configuration and watermark row exist.
SET NOCOUNT ON;
DECLARE @missing nvarchar(2000) = N'';
SELECT @missing = @missing + o.name + N' '
FROM (VALUES (N'wb.fuel_transaction'), (N'wb_stg.fuel_transaction'), (N'wb.writeback_entity'), (N'wb.writeback_watermark'),
             (N'wb.writeback_run'), (N'wb.usp_merge_fuel_transaction'), (N'wb.usp_log_writeback_run'),
             (N'wb.usp_record_source_totals'), (N'wb.v_writeback_status')) AS o(name)
WHERE OBJECT_ID(o.name) IS NULL;
IF @missing <> N''
BEGIN
    DECLARE @m1 nvarchar(2048) = CONCAT(N'W00: missing objects: ', @missing);
    THROW 54000, @m1, 1;
END
IF NOT EXISTS (SELECT 1 FROM wb.writeback_entity WHERE entity_name = 'fuel_transaction' AND is_active = 1)
    THROW 54001, 'W00: entity fuel_transaction not registered/active in wb.writeback_entity', 1;
IF NOT EXISTS (SELECT 1 FROM wb.writeback_watermark WHERE entity_name = 'fuel_transaction')
    THROW 54002, 'W00: no watermark row for fuel_transaction', 1;
SELECT 'PASS' AS status,
       CONCAT('objects present; watermark = ', (SELECT last_bronze_version FROM wb.writeback_watermark WHERE entity_name = 'fuel_transaction'),
              '; target rows = ', (SELECT COUNT_BIG(*) FROM wb.fuel_transaction)) AS detail;
