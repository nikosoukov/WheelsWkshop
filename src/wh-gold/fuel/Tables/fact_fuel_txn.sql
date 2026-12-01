-- Transaction grain. Surrogate keys come from the CURRENT dimension rows at load
-- time (-1 when missing; late-arriving rows are re-keyed on later runs).
-- Shared business logic is computed ONCE here (is_out_of_network,
-- client_daily_avg_ppg, price_per_gallon_variance_vs_client_avg) so SQL views
-- and Power BI report the same numbers. Soft deletes only (is_deleted).
CREATE TABLE [fuel].[fact_fuel_txn]
(
    [fuel_txn_bk]                             varchar(40)    NOT NULL,
    [date_sk]                                 int            NOT NULL,
    [txn_ts]                                  datetime2(6)   NULL,
    [vehicle_sk]                              bigint         NOT NULL,
    [driver_sk]                               bigint         NOT NULL,
    [merchant_sk]                             bigint         NOT NULL,
    [client_sk]                               bigint         NOT NULL,
    [vehicle_bk]                              varchar(20)    NULL,
    [driver_bk]                               varchar(20)    NULL,
    [merchant_bk]                             varchar(20)    NULL,
    [client_bk]                               varchar(20)    NULL,
    [card_number_masked]                      varchar(25)    NULL,
    [product]                                 varchar(30)    NULL,
    [gallons]                                 decimal(9, 3)  NULL,
    [unit_price]                              decimal(9, 4)  NULL,
    [amount]                                  decimal(12, 2) NULL,
    [odometer]                                int            NULL,
    [is_out_of_network]                       bit            NOT NULL,
    [client_daily_avg_ppg]                    decimal(9, 4)  NULL,
    [price_per_gallon_variance_vs_client_avg] decimal(9, 4)  NULL,
    [is_deleted]                              bit            NOT NULL,
    [row_hash]                                varbinary(32)  NOT NULL,
    [source_commit_version]                   bigint         NOT NULL,
    [source_commit_ts]                        datetime2(6)   NOT NULL,
    [inserted_run_id]                         varchar(64)    NOT NULL,
    [updated_run_id]                          varchar(64)    NOT NULL,
    [inserted_at]                             datetime2(6)   NOT NULL,
    [updated_at]                              datetime2(6)   NOT NULL
);
GO
ALTER TABLE [fuel].[fact_fuel_txn] ADD CONSTRAINT [PK_fact_fuel_txn] PRIMARY KEY NONCLUSTERED ([fuel_txn_bk]) NOT ENFORCED;
GO
