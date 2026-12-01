-- "Changed-key set": every vehicle_bk that changed in ANY of the three sources
-- since that source's own watermark. change_source is kept for demo visibility.
CREATE TABLE [stg].[asset_changed_keys]
(
    [vehicle_bk]    varchar(20) NOT NULL,
    [change_source] varchar(30) NOT NULL
);
GO
