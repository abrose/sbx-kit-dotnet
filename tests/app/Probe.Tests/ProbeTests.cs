using System.Globalization;
using Microsoft.AspNetCore.Mvc.Testing;

namespace Probe.Tests;

public class ProbeTests(WebApplicationFactory<Program> factory) : IClassFixture<WebApplicationFactory<Program>>
{
    [Fact]
    public void Formats_number_in_de_DE()
    {
        Assert.Equal("1.234,50", 1234.5.ToString("N2", new CultureInfo("de-DE")));
    }

    [Fact]
    public async Task Web_root_returns_probe()
    {
        using var client = factory.CreateClient();

        Assert.Equal("probe", await client.GetStringAsync("/"));
    }
}
