using Microsoft.EntityFrameworkCore;
using Testcontainers.PostgreSql;

namespace Probe.Boot;

public class BootTests
{
    [Fact]
    public async Task Migrates_and_reads_a_note()
    {
        await using var postgres = new PostgreSqlBuilder("postgres:16-alpine").Build();
        await postgres.StartAsync();
        var options = new DbContextOptionsBuilder<BootContext>().UseNpgsql(postgres.GetConnectionString()).Options;

        await using (var context = new BootContext(options))
        {
            await context.Database.MigrateAsync();
            context.Notes.Add(new Note(1, "hello"));
            await context.SaveChangesAsync();
        }

        await using var reader = new BootContext(options);
        Assert.Equal("hello", (await reader.Notes.SingleAsync()).Text);
    }
}
