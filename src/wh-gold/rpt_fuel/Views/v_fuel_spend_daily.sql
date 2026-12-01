-- Daily fuel spend by client. Same definition as the sm_fuel measures:
-- Fuel Spend = SUM(amount) of non-deleted transactions (parity test t09 / parity.dax).
CREATE VIEW [rpt_fuel].[v_fuel_spend_daily]
AS
SELECT f.client_bk,
       c.client_name,
       f.date_sk,
       d.date_value                                                   AS txn_date,
       COUNT_BIG(*)                                                   AS transactions,
       SUM(f.gallons)                                                 AS gallons,
       SUM(f.amount)                                                  AS fuel_spend,
       SUM(CASE WHEN f.is_out_of_network = 1 THEN f.amount ELSE 0 END) AS out_of_network_spend
FROM fuel.fact_fuel_txn AS f
LEFT JOIN masterdata.dim_date   AS d ON d.date_sk   = f.date_sk
LEFT JOIN masterdata.dim_client AS c ON c.client_sk = f.client_sk
WHERE f.is_deleted = 0
GROUP BY f.client_bk, c.client_name, f.date_sk, d.date_value;
GO
