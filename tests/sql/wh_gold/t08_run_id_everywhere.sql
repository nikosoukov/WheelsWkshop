-- Lineage: every Gold row carries the run that inserted / last updated it.
DECLARE @missing bigint, @msg varchar(2048);
SELECT @missing =
      (SELECT COUNT_BIG(*) FROM fuel.fact_fuel_txn        WHERE ISNULL(inserted_run_id, '') = '' OR ISNULL(updated_run_id, '') = '')
    + (SELECT COUNT_BIG(*) FROM fuel.fact_asset_snapshot  WHERE ISNULL(inserted_run_id, '') = '' OR ISNULL(updated_run_id, '') = '')
    + (SELECT COUNT_BIG(*) FROM masterdata.dim_client     WHERE ISNULL(inserted_run_id, '') = '' OR ISNULL(updated_run_id, '') = '')
    + (SELECT COUNT_BIG(*) FROM masterdata.dim_driver     WHERE ISNULL(inserted_run_id, '') = '' OR ISNULL(updated_run_id, '') = '')
    + (SELECT COUNT_BIG(*) FROM masterdata.dim_merchant   WHERE ISNULL(inserted_run_id, '') = '' OR ISNULL(updated_run_id, '') = '')
    + (SELECT COUNT_BIG(*) FROM masterdata.dim_vehicle    WHERE ISNULL(inserted_run_id, '') = '' OR ISNULL(updated_run_id, '') = '')
    + (SELECT COUNT_BIG(*) FROM masterdata.dim_date       WHERE ISNULL(inserted_run_id, '') = '');
IF @missing > 0 BEGIN SET @msg = CONCAT(@missing, ' Gold rows without run id'); THROW 52071, @msg, 1; END
SELECT 'PASS' AS status, 'every Gold row has inserted/updated run ids' AS detail;
