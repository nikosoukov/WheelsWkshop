/*
  Demo entitlements (synthetic). Run AFTER Silver batch 1 is loaded into Gold.
  SQLCMD variables: $(TestUserA), $(TestUserB) = UPNs of two Entra TEST users.
  User A -> clients CL-0001..CL-0003, User B -> clients CL-0004..CL-0006.
  UPNs are stored lower-case (case-sensitive warehouse collation).
*/
DELETE FROM sec.user_client
WHERE user_upn IN (LOWER('$(TestUserA)'), LOWER('$(TestUserB)'));
GO
INSERT INTO sec.user_client (user_upn, client_bk, granted_by, granted_at)
VALUES (LOWER('$(TestUserA)'), 'CL-0001', 'seed_security_demo', SYSUTCDATETIME()),
       (LOWER('$(TestUserA)'), 'CL-0002', 'seed_security_demo', SYSUTCDATETIME()),
       (LOWER('$(TestUserA)'), 'CL-0003', 'seed_security_demo', SYSUTCDATETIME()),
       (LOWER('$(TestUserB)'), 'CL-0004', 'seed_security_demo', SYSUTCDATETIME()),
       (LOWER('$(TestUserB)'), 'CL-0005', 'seed_security_demo', SYSUTCDATETIME()),
       (LOWER('$(TestUserB)'), 'CL-0006', 'seed_security_demo', SYSUTCDATETIME());
GO
SELECT user_upn, COUNT(*) AS clients FROM sec.user_client GROUP BY user_upn;
GO
