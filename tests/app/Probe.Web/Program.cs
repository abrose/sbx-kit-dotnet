var app = WebApplication.CreateBuilder(args).Build();

app.MapGet("/", () => "probe");

app.Run();

public partial class Program;
