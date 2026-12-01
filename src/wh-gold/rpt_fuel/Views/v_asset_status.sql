-- One row per vehicle: odometer, lifetime fuel, freshness of the last fill.
CREATE VIEW [rpt_fuel].[v_asset_status]
AS
SELECT s.vehicle_bk,
       v.vin,
       v.make,
       v.model,
       v.model_year,
       v.status                                        AS vehicle_status,
       s.client_bk,
       c.client_name,
       s.last_odometer,
       s.last_odometer_ts,
       s.last_odometer_source,
       s.lifetime_gallons,
       s.lifetime_fuel_spend,
       s.txn_count,
       s.last_fuel_ts,
       s.miles_since_last_fill,
       DATEDIFF(DAY, s.last_fuel_ts, SYSUTCDATETIME()) AS days_since_last_fill,
       s.is_deleted
FROM fuel.fact_asset_snapshot AS s
LEFT JOIN masterdata.dim_vehicle AS v ON v.vehicle_sk = s.vehicle_sk
LEFT JOIN masterdata.dim_client  AS c ON c.client_sk  = s.client_sk;
GO
