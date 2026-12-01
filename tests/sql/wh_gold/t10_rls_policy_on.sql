-- Security as data: the client filter policy exists, is ON and covers the 4 tables.
DECLARE @enabled int, @preds int, @msg varchar(2048);
SELECT @enabled = COUNT(*) FROM sys.security_policies WHERE name = 'client_scope_policy' AND is_enabled = 1;
SELECT @preds = COUNT(*)
FROM sys.security_predicates AS p
JOIN sys.security_policies AS sp ON sp.object_id = p.object_id
WHERE sp.name = 'client_scope_policy';
IF @enabled <> 1 THROW 52091, 'sec.client_scope_policy missing or disabled', 1;
IF @preds <> 4 BEGIN SET @msg = CONCAT('client_scope_policy has ', @preds, ' predicates, expected 4'); THROW 52092, @msg, 1; END
SELECT 'PASS' AS status, CONCAT('RLS policy ON with ', @preds, ' filter predicates; caller in rls_bypass=',
                              ISNULL(IS_ROLEMEMBER('rls_bypass'), 0)) AS detail;
