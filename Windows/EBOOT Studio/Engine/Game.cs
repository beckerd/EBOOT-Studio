using System.Text.Json;
using System.Text.Json.Serialization;

namespace EBOOTStudio.Engine;

// Some other kind of disc than a PSP game.
internal sealed class NotAGameException : Exception;

// What the engine knows about an open game, without the files themselves.
internal sealed record GameReport(bool IsDisc, string? Title, bool[]? Profiles, Dictionary<string, SectionReport> Sections);

internal sealed record SectionReport(long Size, int? Width, int? Height, double? Seconds, string? Codec);

[JsonSourceGenerationOptions(PropertyNamingPolicy = JsonKnownNamingPolicy.CamelCase,
    DefaultIgnoreCondition = JsonIgnoreCondition.WhenWritingNull)]
[JsonSerializable(typeof(GameReport))]
[JsonSerializable(typeof(DiscFiles))]
[JsonSerializable(typeof(DiscReport))]
[JsonSerializable(typeof(Conversion))]
internal sealed partial class EngineJson : JsonSerializerContext;

// An open PBP, ISO or CSO with the edits made to it so far.
internal sealed unsafe class Game : IDisposable
{
    private readonly EngineObject handle;

    private Game(nint handle) => this.handle = new EngineObject(handle);

    // Throws NotAGameException for a disc image of something else.
    public static Game Open(string path, Action<double>? progress = null, CancellationToken cancel = default)
    {
        using var call = new LongCall((value, _) => progress?.Invoke(value), cancel);
        Native.Check(Native.eboot_game_open(path, call.Token, LongCall.Progress, call.Context, out var game, out var message), message);
        return new Game(game);
    }

    public GameReport Report()
    {
        Native.Check(Native.eboot_game_report(handle, out var json, out var message), message);
        return JsonSerializer.Deserialize(Native.TakeText(json), EngineJson.Default.GameReport)!;
    }

    // Empty when the game doesn't have it.
    public byte[] Section(string name)
    {
        Native.eboot_game_section(handle, name, out var bytes, out var count);
        return Native.Take(bytes, count);
    }

    // Puts a file in, or takes it out when there are no bytes. Returns
    // whether that made a difference.
    public bool Replace(string section, ReadOnlySpan<byte> data)
    {
        fixed (byte* bytes = data)
        {
            Native.Check(Native.eboot_game_replace(handle, section, bytes, data.Length, out var changed, out var message), message);
            return changed != 0;
        }
    }

    // The edits stay as they are when this fails, for another try.
    public void Save(string? title, string path, Action<double>? progress = null, CancellationToken cancel = default)
    {
        using var call = new LongCall((value, _) => progress?.Invoke(value), cancel);
        Native.Check(Native.eboot_game_save(handle, title, path, call.Token, LongCall.Progress, call.Context, out var message), message);
    }

    public void Export(string section, string path) =>
        Native.Check(Native.eboot_game_export(handle, section, path, out var message), message);

    // Whether a file can go into a section as it is, without converting it.
    public static bool IsReadyMade(string path, string section) => Native.eboot_is_ready_made(path, section) != 0;

    public void Dispose() => handle.Dispose();
}

// The two formats that are the PSP's own.
internal static unsafe class PSPMedia
{
    // An icon's video for a decoder to play, and how many pictures it has.
    public static (byte[] Video, int Pictures) IconVideo(ReadOnlySpan<byte> icon)
    {
        fixed (byte* bytes = icon)
        {
            Native.Check(Native.eboot_icon_video(bytes, icon.Length, out var video, out var count, out var pictures, out var message), message);
            return (Native.Take(video, count), pictures);
        }
    }

    public static byte[] MakeIcon(ReadOnlySpan<byte> video)
    {
        fixed (byte* bytes = video)
        {
            Native.Check(Native.eboot_icon_make(bytes, video.Length, out var icon, out var count, out var message), message);
            return Native.Take(icon, count);
        }
    }

    // Music as a WAV file.
    public static byte[] MusicWave(ReadOnlySpan<byte> music)
    {
        fixed (byte* bytes = music)
        {
            Native.Check(Native.eboot_music_wave(bytes, music.Length, out var wave, out var count, out var message), message);
            return Native.Take(wave, count);
        }
    }

    // Music from 16-bit stereo sound at 44.1 kHz.
    public static byte[] MakeMusic(ReadOnlySpan<short> samples, Action<double>? progress = null, CancellationToken cancel = default)
    {
        using var call = new LongCall((value, _) => progress?.Invoke(value), cancel);
        fixed (short* start = samples)
        {
            Native.Check(Native.eboot_music_make(start, samples.Length, call.Token, LongCall.Progress, call.Context,
                out var music, out var count, out var message), message);
            return Native.Take(music, count);
        }
    }
}
