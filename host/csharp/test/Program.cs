// Drives the host library through CouchHostNative.cs.
//   usage: dotnet run --project host/csharp/test -- <absolute path of the library>
//   (or the path in HOST_TEST_LIBRARY). Exits non-zero when a point fails.
using System;
using System.Diagnostics;
using System.Text.Json;
using System.Threading.Tasks;
using CouchHost;

string path = args.Length > 0
    ? args[0]
    : Environment.GetEnvironmentVariable("HOST_TEST_LIBRARY") ?? "";
if (path.Length == 0)
{
    Console.Error.WriteLine("usage: <absolute path of the library>");
    return 2;
}

int failed = 0;
void Check(string point, bool passed, string detail)
{
    Console.WriteLine($"CHECK {point} {(passed ? "ok" : "FAIL")} {detail}");
    failed += passed ? 0 : 1;
}

var native = CouchHostNative.Load(path);
Check("abi", native.LibraryAbiVersion == CouchHostNative.AbiVersion,
    $"version {native.LibraryAbiVersion}");

Status status = native.TryAcquire(out CouchHostSession? refused, CouchHostNative.AbiVersion + 1);
Check("wrong-abi", status == Status.Abi && refused is null,
    $"{status}: {native.Reason(status)}");

native.TryAcquire(out CouchHostSession? first);
native.TryAcquire(out CouchHostSession? second);
if (first is null || second is null)
{
    Check("acquire", false, "no host");
    return 1;
}

status = first.Call("""{"qr": "https://example.test/join"}""", out string answer);
int size = 0;
if (status == Status.Ok)
{
    using JsonDocument code = JsonDocument.Parse(answer);
    size = code.RootElement.GetProperty("size").GetInt32();
}
Check("qr", size >= 21, $"{status}, {size} modules a side, {answer.Length} characters");

status = first.Call(new string('x', 64 * 1024 + 1), out answer);
Check("oversized", status == Status.TooLong && answer.Length == 0,
    $"{status}: {native.Reason(status)}");

status = first.Call(
    JsonSerializer.Serialize(new
    {
        configure = new
        {
            name = "Living room",
            host = "192.168.1.5",
            url = "http://192.168.1.5:13337/",
            port = 13337,
            executable = Environment.ProcessPath,
            settings_dir = AppContext.BaseDirectory,
            firewall = false,
        },
    }),
    out answer);
Check("configure", status == Status.Ok && answer == "{}", $"{status}, {answer}");

// Two holders of one host.
Status started = first.Start();
Status again = second.Start();
Status polled = second.Poll(out string? changes);
var clock = Stopwatch.StartNew();
Status waited = second.Wait(30);
Check("one-host", started == Status.Ok && again == Status.Started
    && polled == Status.Ok && changes is null
    && waited == Status.Ok && clock.ElapsedMilliseconds >= 29,
    $"{started} then {again}, {polled} {changes}, {waited} after {clock.ElapsedMilliseconds} ms");

// Waits on other threads end by a release and by a stop, long before their time.
clock.Restart();
Task<Status> released = Task.Run(() => first.Wait(60_000));
first.Dispose();
Status byRelease = await released;
Task<Status> halted = Task.Run(() => second.Wait(60_000));
Status stopped = second.Stop();
Status byStop = await halted;
Check("wait", byRelease == Status.Handle && byStop == Status.Ok && stopped == Status.Ok
    && clock.ElapsedMilliseconds < 30_000,
    $"release {byRelease}, stop {byStop}, {clock.ElapsedMilliseconds} ms");

first.Dispose();
Status gone = first.Start();
Status kept = second.Start();
second.Dispose();
Status after = second.Stop();
Check("release", gone == Status.Handle && kept == Status.Ok && after == Status.Handle,
    $"{gone}, {kept}, {after}");

return failed == 0 ? 0 : 1;
