using System.Runtime.CompilerServices;
using System.Runtime.InteropServices;

namespace EBOOTStudio.Engine;

internal enum Outcome { Success, Failed, Cancelled, NotAGame }

// Something the engine keeps for the app: a game, a clip or a cancel token.
internal sealed class EngineObject : SafeHandle
{
    public EngineObject(nint handle) : base(0, true) => SetHandle(handle);
    public override bool IsInvalid => handle == 0;

    protected override bool ReleaseHandle()
    {
        Native.eboot_release(handle);
        return true;
    }
}

// The engine's C functions, as CInterface.swift in Shared declares them.
internal static unsafe partial class Native
{
    private const string Library = "EBOOTEngine";
    private const StringMarshalling Text = StringMarshalling.Utf8;

    static Native()
    {
        NativeLibrary.SetDllImportResolver(typeof(Native).Assembly, (name, _, _) =>
            name == Library ? NativeLibrary.Load(Parts.EngineLibrary) : 0);
        eboot_start(Path.Combine(Parts.Engine, "Resources"));
    }

    [LibraryImport(Library, StringMarshalling = Text)]
    private static partial void eboot_start(string resources);

    [LibraryImport(Library)]
    internal static partial void eboot_free(nint memory);

    [LibraryImport(Library)]
    internal static partial void eboot_release(nint item);

    [LibraryImport(Library)]
    internal static partial nint eboot_token_create();

    [LibraryImport(Library)]
    internal static partial void eboot_token_cancel(EngineObject token);

    // Games

    [LibraryImport(Library, StringMarshalling = Text)]
    internal static partial Outcome eboot_game_open(string path, EngineObject token,
        delegate* unmanaged[Cdecl]<nint, double, byte*, void> progress, nint context, out nint game, out nint message);

    [LibraryImport(Library)]
    internal static partial Outcome eboot_game_report(EngineObject game, out nint json, out nint message);

    [LibraryImport(Library, StringMarshalling = Text)]
    internal static partial void eboot_game_section(EngineObject game, string section, out nint bytes, out nint count);

    [LibraryImport(Library, StringMarshalling = Text)]
    internal static partial Outcome eboot_game_replace(EngineObject game, string section, byte* bytes, nint count,
        out int changed, out nint message);

    [LibraryImport(Library, StringMarshalling = Text)]
    internal static partial Outcome eboot_game_save(EngineObject game, string? title, string path, EngineObject token,
        delegate* unmanaged[Cdecl]<nint, double, byte*, void> progress, nint context, out nint message);

    [LibraryImport(Library, StringMarshalling = Text)]
    internal static partial Outcome eboot_game_export(EngineObject game, string section, string path, out nint message);

    // Icons and music

    [LibraryImport(Library, StringMarshalling = Text)]
    internal static partial int eboot_is_ready_made(string path, string section);

    [LibraryImport(Library)]
    internal static partial Outcome eboot_icon_video(byte* bytes, nint count, out nint video, out nint videoCount,
        out int pictures, out nint message);

    [LibraryImport(Library)]
    internal static partial Outcome eboot_icon_make(byte* bytes, nint count, out nint icon, out nint iconCount, out nint message);

    [LibraryImport(Library)]
    internal static partial Outcome eboot_music_wave(byte* bytes, nint count, out nint wave, out nint waveCount, out nint message);

    [LibraryImport(Library)]
    internal static partial Outcome eboot_music_make(short* samples, nint count, EngineObject token,
        delegate* unmanaged[Cdecl]<nint, double, byte*, void> progress, nint context, out nint music, out nint musicCount,
        out nint message);

    // Clips

    [LibraryImport(Library, StringMarshalling = Text)]
    internal static partial Outcome eboot_clip_open(string path, out nint clip, out nint message);

    [LibraryImport(Library)]
    internal static partial Outcome eboot_clip_check(EngineObject clip, out nint message);

    [LibraryImport(Library)]
    internal static partial void eboot_trim_adjust(double* trim, int edge, double time, double lower, double upper);

    [LibraryImport(Library)]
    internal static partial void eboot_trim_nudge(double* trim, int edge, int forward, double lower, double upper);

    [LibraryImport(Library)]
    internal static partial int eboot_trim_limit(double* trim, double total);

    [LibraryImport(Library)]
    internal static partial void eboot_framing_place(double* trim, double width, double height,
        double canvasWidth, double canvasHeight, double* rect);

    [LibraryImport(Library)]
    internal static partial void eboot_framing_move(double* trim, double x, double y, double width, double height,
        double canvasWidth, double canvasHeight);

    [LibraryImport(Library)]
    internal static partial void eboot_framing_zoom(double* trim, double zoom, double x, double y, double width, double height,
        double canvasWidth, double canvasHeight);

    // PSX discs

    [LibraryImport(Library, StringMarshalling = Text)]
    internal static partial Outcome eboot_disc_report(string request, out nint json, out nint message);

    [LibraryImport(Library, StringMarshalling = Text)]
    internal static partial int eboot_is_psp_disc(string path);

    [LibraryImport(Library, StringMarshalling = Text)]
    internal static partial Outcome eboot_convert(string request, EngineObject token,
        delegate* unmanaged[Cdecl]<nint, double, byte*, void> progress, nint context, out nint message);

    // Turns an outcome into nothing at all or the exception for it.
    internal static void Check(Outcome outcome, nint message)
    {
        switch (outcome)
        {
            case Outcome.Success: return;
            case Outcome.Cancelled: throw new OperationCanceledException();
            case Outcome.NotAGame: throw new NotAGameException();
            default: throw new StudioException(TakeText(message));
        }
    }

    // Copies what the engine handed over and gives it back.
    internal static byte[] Take(nint bytes, nint count)
    {
        try { return new ReadOnlySpan<byte>((void*)bytes, checked((int)count)).ToArray(); }
        finally { eboot_free(bytes); }
    }

    internal static string TakeText(nint text)
    {
        try { return Marshal.PtrToStringUTF8(text) ?? ""; }
        finally { eboot_free(text); }
    }
}

// One call that takes a while: it says how far it is, and can be cancelled.
internal sealed unsafe class LongCall : IDisposable
{
    private readonly Action<double, string?>? report;
    private readonly CancellationTokenRegistration registration;
    private GCHandle self;

    public EngineObject Token { get; } = new(Native.eboot_token_create());
    public nint Context => GCHandle.ToIntPtr(self);
    public static delegate* unmanaged[Cdecl]<nint, double, byte*, void> Progress => &OnProgress;

    public LongCall(Action<double, string?>? report, CancellationToken cancel)
    {
        this.report = report;
        self = GCHandle.Alloc(this);
        registration = cancel.Register(() => Native.eboot_token_cancel(Token));
    }

    [UnmanagedCallersOnly(CallConvs = [typeof(CallConvCdecl)])]
    private static void OnProgress(nint context, double value, byte* status)
    {
        // An exception must not travel back through the engine.
        try { ((LongCall)GCHandle.FromIntPtr(context).Target!).report?.Invoke(value, Marshal.PtrToStringUTF8((nint)status)); }
        catch { }
    }

    public void Dispose()
    {
        registration.Dispose();
        self.Free();
        Token.Dispose();
    }
}
