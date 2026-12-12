using Click2Approve.WebApi.Persistence;
using Microsoft.EntityFrameworkCore;

namespace Click2Approve.WebApi.Services.Outbox;

/// <summary>
/// The application creates its schema with EnsureCreated, which does nothing for a database that
/// already exists. A MySQL database created before the outbox was introduced gets the outbox table
/// here; the definition matches what EF Core (Pomelo) generates for <see cref="Models.OutboxMessage"/>.
/// </summary>
public static class OutboxSchema
{
    private const string CreateTableSql = """
        CREATE TABLE IF NOT EXISTS `OutboxMessages` (
            `Id` bigint NOT NULL AUTO_INCREMENT,
            `QueueName` varchar(100) CHARACTER SET utf8mb4 NOT NULL,
            `MessageId` varchar(128) CHARACTER SET utf8mb4 NOT NULL,
            `CorrelationId` longtext CHARACTER SET utf8mb4 NOT NULL,
            `Body` longtext CHARACTER SET utf8mb4 NOT NULL,
            `CreatedAtUtc` datetime(6) NOT NULL,
            `SentAtUtc` datetime(6) NULL,
            CONSTRAINT `PK_OutboxMessages` PRIMARY KEY (`Id`),
            INDEX `IX_OutboxMessages_SentAtUtc_Id` (`SentAtUtc`, `Id`)
        ) CHARACTER SET=utf8mb4;
        """;

    public static void EnsureTable(ApiDbContext db)
    {
        if (!db.Database.IsMySql())
        {
            return; // other providers (SQLite in tests) create the table with EnsureCreated
        }
        db.Database.ExecuteSqlRaw(CreateTableSql);
    }
}
