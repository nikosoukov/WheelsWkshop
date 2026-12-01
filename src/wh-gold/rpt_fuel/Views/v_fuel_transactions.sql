-- Consumer contract for SQL tools (Qlik / Tableau / CQT / ad-hoc).
-- Thin: business logic is already computed in fuel.fact_fuel_txn.
-- Inherits RLS from the base tables (fact + dim_vehicle + dim_client policies).
CREATE VIEW [rpt_fuel].[v_fuel_transactions]
AS
SELECT f.fuel_txn_bk,
       f.txn_ts,
       CAST(f.txn_ts AS date)                     AS txn_date,
       f.client_bk,
       c.client_name,
       f.vehicle_bk,
       v.vin,
       v.make,
       v.model,
       v.fuel_type,
       f.driver_bk,
       f.merchant_bk,
       m.merchant_name,
       m.brand                                    AS merchant_brand,
       m.city                                     AS merchant_city,
       m.state                                    AS merchant_state,
       f.product,
       f.gallons,
       f.unit_price,
       f.amount,
       f.odometer,
       f.is_out_of_network,
       f.client_daily_avg_ppg,
       f.price_per_gallon_variance_vs_client_avg,
       f.card_number_masked
FROM fuel.fact_fuel_txn AS f
LEFT JOIN masterdata.dim_client   AS c ON c.client_sk   = f.client_sk
LEFT JOIN masterdata.dim_vehicle  AS v ON v.vehicle_sk  = f.vehicle_sk
LEFT JOIN masterdata.dim_merchant AS m ON m.merchant_sk = f.merchant_sk
WHERE f.is_deleted = 0;
GO
