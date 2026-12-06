using Microsoft.EntityFrameworkCore;
using Microsoft.EntityFrameworkCore.Design;

namespace Probe.Boot;

public record Note(int Id, string Text);

public class BootContext(DbContextOptions<BootContext> options) : DbContext(options)
{
    public DbSet<Note> Notes => Set<Note>();
}

// dotnet ef needs a context without a running database: the connection string is a dummy
public class BootContextFactory : IDesignTimeDbContextFactory<BootContext>
{
    public BootContext CreateDbContext(string[] args) =>
        new(new DbContextOptionsBuilder<BootContext>()
            .UseNpgsql("Host=localhost;Database=design;Username=design;Password=design")
            .Options);
}
