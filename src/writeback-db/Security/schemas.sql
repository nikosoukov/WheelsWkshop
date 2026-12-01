-- wb     : writeback target tables, configuration (metadata-driven), watermark, run log, MERGE procedures
-- wb_stg : staging written by Spark (truncate + bulk insert); never read by consumers
CREATE SCHEMA [wb] AUTHORIZATION [dbo];
GO
CREATE SCHEMA [wb_stg] AUTHORIZATION [dbo];
GO
