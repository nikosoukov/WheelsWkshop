-- Dynamic data masking on driver_name (SQL surface). Re-applied on every publish so the
-- end state is always masked even if the schema compare touched the column.
IF NOT EXISTS (SELECT 1
               FROM sys.masked_columns
               WHERE object_id = OBJECT_ID('masterdata.dim_driver') AND name = 'driver_name')
    ALTER TABLE masterdata.dim_driver
        ALTER COLUMN driver_name ADD MASKED WITH (FUNCTION = 'partial(1,"XXXX",0)');
GO
