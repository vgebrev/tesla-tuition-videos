-- Everything here was encrypted with the Windows host's Data Protection keys (DPAPI, scoped to that
-- machine), so no container can ever read it. Left in place, IdentityServer logs an unprotect
-- failure for each row; removed, it creates a fresh signing key on first use.
-- Effect: every user signs in again, once. Users, passwords and orders are not touched.
SET XACT_ABORT ON;
BEGIN TRANSACTION;
DELETE FROM [auth_ops].[PersistedGrants];
DELETE FROM [auth_ops].[ServerSideSessions];
DELETE FROM [auth_ops].[Keys];
COMMIT;
