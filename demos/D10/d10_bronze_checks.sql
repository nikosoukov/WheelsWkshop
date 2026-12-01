-- =====================================================================================================================
-- D10 - Bronze checks (Spark SQL) for steps 1 and 4. Synthetic data.
-- Use in a Fabric notebook attached to lh_bronze (or the nb_seed_bronze_fuel notebook): one statement per cell,
-- each cell starting with the %%sql magic (or set the cell language to Spark SQL). Expected: demos/D10/expected_output.md.
-- Versions assume a fresh table: 0 = CREATE (batch=reset), 1 = batch 1, 2-4 = batch mutate (insert, update, delete).
-- =====================================================================================================================

-- STEP 1 (before run 1) ---------------------------------------------------------------------------------------------
-- CELL 1a: two versions - 0 CREATE TABLE, 1 WRITE (50,000 rows)
DESCRIBE HISTORY lh_bronze.dbo.fuel_transaction;

-- CELL 1b: change data feed is on
SHOW TBLPROPERTIES lh_bronze.dbo.fuel_transaction ('delta.enableChangeDataFeed');

-- CELL 1c: 50,000 rows
SELECT COUNT(*) AS row_count, MIN(transaction_id) AS first_key, MAX(transaction_id) AS last_key,
       CAST(SUM(amount) AS DECIMAL(18,2)) AS sum_amount
FROM lh_bronze.dbo.fuel_transaction;

-- STEP 4 (after nb_seed_bronze_fuel batch = mutate) -------------------------------------------------------------------
-- CELL 4a: three new versions - 2 WRITE (30 rows), 3 UPDATE (120 rows), 4 DELETE (15 rows)
DESCRIBE HISTORY lh_bronze.dbo.fuel_transaction;

-- CELL 4b: the change feed of versions 2-4 (what the next writeback run reads)
SELECT _commit_version, _change_type, COUNT(*) AS row_count
FROM table_changes('lh_bronze.dbo.fuel_transaction', 2, 4)
GROUP BY _commit_version, _change_type
ORDER BY _commit_version, _change_type;

-- CELL 4c: one corrected transaction - pre-image and post-image (amount +1.00)
SELECT transaction_id, amount, _change_type, _commit_version
FROM table_changes('lh_bronze.dbo.fuel_transaction', 3, 3)
WHERE transaction_id = 'BT-0000407'
ORDER BY _change_type;

-- CELL 4d: one deleted transaction (delete row carries the last image) + current counts
SELECT transaction_id, amount, _change_type, _commit_version
FROM table_changes('lh_bronze.dbo.fuel_transaction', 4, 4)
WHERE transaction_id = 'BT-0003013';

SELECT COUNT(*) AS row_count, CAST(SUM(amount) AS DECIMAL(18,2)) AS sum_amount
FROM lh_bronze.dbo.fuel_transaction;
