// The host library's C interface for C# mods, with no Godot type: the declarations and a small
// wrapper. Load the library by the same absolute path as the GDExtension does, so that the mod and
// the shared screens see the same host. See host/core for what each function does.
#nullable enable
using System;
using System.Runtime.InteropServices;
using System.Text;

namespace CouchHost;

/// <summary>A status of the C interface.</summary>
public enum Status
{
    Ok = 0,
    Null = 1,
    TooLong = 2,
    Utf8 = 3,
    Request = 4,
    Abi = 5,
    Handle = 6,
    Started = 7,
    Io = 8,
    Internal = 9,
}

/// <summary>
/// The loaded library. It stays loaded for the life of the process, as the engine holds it too.
/// </summary>
public sealed class CouchHostNative
{
    /// <summary>The version of the C interface these declarations are written against.</summary>
    public const uint AbiVersion = 1;

    [UnmanagedFunctionPointer(CallingConvention.Cdecl)]
    private delegate uint AbiVersionFunction();

    [UnmanagedFunctionPointer(CallingConvention.Cdecl)]
    private delegate nint ReasonFunction(int status);

    [UnmanagedFunctionPointer(CallingConvention.Cdecl)]
    internal delegate int AcquireFunction(uint abiVersion, out ulong handle);

    /// <summary>couch_host_start, couch_host_stop and couch_host_release.</summary>
    [UnmanagedFunctionPointer(CallingConvention.Cdecl)]
    internal delegate int HandleFunction(ulong handle);

    [UnmanagedFunctionPointer(CallingConvention.Cdecl)]
    internal delegate int CallFunction(
        ulong handle, byte[]? request, nuint length, out nint response, out nuint responseLength);

    [UnmanagedFunctionPointer(CallingConvention.Cdecl)]
    internal delegate int PollFunction(ulong handle, out nint text, out nuint length);

    [UnmanagedFunctionPointer(CallingConvention.Cdecl)]
    private delegate void FreeFunction(nint text, nuint length);

    [UnmanagedFunctionPointer(CallingConvention.Cdecl)]
    internal delegate int WaitFunction(ulong handle, uint timeoutMs);

    private readonly AbiVersionFunction _abiVersion;
    private readonly ReasonFunction _reason;
    private readonly FreeFunction _free;

    internal AcquireFunction Acquire { get; }
    internal HandleFunction Start { get; }
    internal HandleFunction Stop { get; }
    internal HandleFunction Release { get; }
    internal CallFunction Call { get; }
    internal PollFunction Poll { get; }
    internal WaitFunction Wait { get; }

    private CouchHostNative(nint library)
    {
        T Get<T>(string name) where T : Delegate =>
            Marshal.GetDelegateForFunctionPointer<T>(NativeLibrary.GetExport(library, name));

        _abiVersion = Get<AbiVersionFunction>("couch_host_abi_version");
        _reason = Get<ReasonFunction>("couch_host_reason");
        _free = Get<FreeFunction>("couch_host_free");
        Acquire = Get<AcquireFunction>("couch_host_acquire");
        Start = Get<HandleFunction>("couch_host_start");
        Stop = Get<HandleFunction>("couch_host_stop");
        Release = Get<HandleFunction>("couch_host_release");
        Call = Get<CallFunction>("couch_host_call");
        Poll = Get<PollFunction>("couch_host_poll");
        Wait = Get<WaitFunction>("couch_host_wait");
    }

    /// <summary>
    /// Loads the library file. Throws DllNotFoundException, BadImageFormatException or
    /// EntryPointNotFoundException when it cannot; the mod then leaves the game as it was.
    /// </summary>
    public static CouchHostNative Load(string path) => new(NativeLibrary.Load(path));

    /// <summary>The library's version of the C interface.</summary>
    public uint LibraryAbiVersion => _abiVersion();

    /// <summary>The library's English reason for a status.</summary>
    public string Reason(Status status) => Marshal.PtrToStringUTF8(_reason((int)status)) ?? "";

    /// <summary>
    /// Takes a handle of one's own to the process's only host. Status.Abi, and no session, when
    /// the library has another version than <paramref name="abiVersion"/>.
    /// </summary>
    public Status TryAcquire(out CouchHostSession? session, uint abiVersion = AbiVersion)
    {
        var status = (Status)Acquire(abiVersion, out ulong handle);
        session = status == Status.Ok ? new CouchHostSession(this, handle) : null;
        return status;
    }

    /// <summary>Copies a text the library handed over, and frees it.</summary>
    internal string? Take(nint text, nuint length)
    {
        if (text == 0)
        {
            return null;
        }
        string copy = Marshal.PtrToStringUTF8(text, checked((int)length));
        _free(text, length);
        return copy;
    }
}

/// <summary>One holder's handle to the host. Dispose releases it.</summary>
public sealed class CouchHostSession : IDisposable
{
    private readonly CouchHostNative _native;
    private ulong _handle;

    internal CouchHostSession(CouchHostNative native, ulong handle)
    {
        _native = native;
        _handle = handle;
    }

    public Status Start() => (Status)_native.Start(_handle);

    public Status Stop() => (Status)_native.Stop(_handle);

    /// <summary>One JSON request; the answer is empty unless the status is Ok.</summary>
    public Status Call(string request, out string response)
    {
        byte[] bytes = Encoding.UTF8.GetBytes(request);
        var status = (Status)_native.Call(
            _handle, bytes, (nuint)bytes.Length, out nint text, out nuint length);
        response = _native.Take(text, length) ?? "";
        return status;
    }

    /// <summary>
    /// What changed since this session's last poll, as {"changed":["trouble"]}, or null.
    /// </summary>
    public Status Poll(out string? changes)
    {
        var status = (Status)_native.Poll(_handle, out nint text, out nuint length);
        changes = _native.Take(text, length);
        return status;
    }

    /// <summary>
    /// Blocks until there is something to poll, the time is over or the host stopped (all Ok), or
    /// until this session is disposed on another thread (Status.Handle).
    /// </summary>
    public Status Wait(uint timeoutMs) => (Status)_native.Wait(_handle, timeoutMs);

    /// <summary>Releases the handle once; later calls answer Status.Handle.</summary>
    public void Dispose()
    {
        if (_handle != 0)
        {
            _native.Release(_handle);
            _handle = 0;
        }
    }
}
