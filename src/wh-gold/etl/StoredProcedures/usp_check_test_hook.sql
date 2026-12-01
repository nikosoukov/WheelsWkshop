CREATE PROCEDURE [etl].[usp_check_test_hook]
    @proc_name  varchar(256),
    @fail_point varchar(50)
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @msg varchar(2048);
    IF EXISTS (SELECT 1
               FROM etl.test_hook
               WHERE proc_name = @proc_name
                 AND fail_point = @fail_point
                 AND is_active = 1)
    BEGIN
        SET @msg = CONCAT('Injected failure (etl.test_hook) in ', @proc_name, ' at ', @fail_point);
        THROW 51000, @msg, 1;
    END
END
GO
