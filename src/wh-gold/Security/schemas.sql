-- Schemas of wh_gold (one Gold warehouse per tier, one schema per domain + technical schemas)
CREATE SCHEMA [stg] AUTHORIZATION [dbo];
GO
CREATE SCHEMA [masterdata] AUTHORIZATION [dbo];
GO
CREATE SCHEMA [fuel] AUTHORIZATION [dbo];
GO
CREATE SCHEMA [dq] AUTHORIZATION [dbo];
GO
CREATE SCHEMA [sec] AUTHORIZATION [dbo];
GO
CREATE SCHEMA [rpt_fuel] AUTHORIZATION [dbo];
GO
CREATE SCHEMA [etl] AUTHORIZATION [dbo];
GO
