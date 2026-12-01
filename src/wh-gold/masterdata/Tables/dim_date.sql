-- Generated calendar (masterdata.usp_load_dim_date). date_sk = yyyymmdd; -1 = Unknown.
CREATE TABLE [masterdata].[dim_date]
(
    [date_sk]         int          NOT NULL,
    [date_value]      date         NOT NULL,
    [year_num]        smallint     NOT NULL,
    [quarter_num]     smallint     NOT NULL,
    [month_num]       smallint     NOT NULL,
    [month_name]      varchar(10)  NOT NULL,
    [year_month]      char(7)      NOT NULL,
    [day_of_month]    smallint     NOT NULL,
    [day_of_week]     smallint     NOT NULL,
    [day_name]        varchar(10)  NOT NULL,
    [week_of_year]    smallint     NOT NULL,
    [is_weekend]      bit          NOT NULL,
    [inserted_run_id] varchar(64)  NOT NULL
);
GO
ALTER TABLE [masterdata].[dim_date] ADD CONSTRAINT [PK_dim_date] PRIMARY KEY NONCLUSTERED ([date_sk]) NOT ENFORCED;
GO
