-- Test-only failure hooks (tests/sql/wh_gold/t07_watermark_only_on_success.sql).
-- A row with is_active = 1 makes the named proc THROW at the named point,
-- inside its transaction, to prove that nothing (data, watermark, stg) is committed.
CREATE TABLE [etl].[test_hook]
(
    [proc_name]  varchar(256) NOT NULL,
    [fail_point] varchar(50)  NOT NULL,
    [is_active]  bit          NOT NULL,
    [created_at] datetime2(6) NOT NULL
);
GO
