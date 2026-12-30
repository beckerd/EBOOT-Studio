using System.Text.Json;

namespace EBOOTStudio.Engine;

internal sealed record DiscFiles(IReadOnlyList<string> Images, string? Sheet);

// How a disc's images belong together: their order, as positions in the list
// that was asked about, and what the CUE says about them.
internal sealed record DiscReport(int[] Order, string? Issue, int Files, int Tracks, bool HasAudio, bool CanEncodeAudio);

internal sealed record ConversionDisc(IReadOnlyList<string> Images, string? Sheet, string? Subchannel, string? Profile,
    string Id, bool UseRawAudio);

internal sealed record Conversion(IReadOnlyList<ConversionDisc> Discs, string Output, string Title,
    bool UseOriginalBootScreen, bool UseBuiltInProfiles);

internal static unsafe class PSXDisc
{
    public static DiscReport Report(DiscFiles files)
    {
        var request = JsonSerializer.Serialize(files, EngineJson.Default.DiscFiles);
        Native.Check(Native.eboot_disc_report(request, out var json, out var message), message);
        return JsonSerializer.Deserialize(Native.TakeText(json), EngineJson.Default.DiscReport)!;
    }

    public static bool IsPSPGame(string path) => Native.eboot_is_psp_disc(path) != 0;

    public static void Convert(Conversion conversion, Action<double, string?>? progress = null, CancellationToken cancel = default)
    {
        using var call = new LongCall(progress, cancel);
        var request = JsonSerializer.Serialize(conversion, EngineJson.Default.Conversion);
        Native.Check(Native.eboot_convert(request, call.Token, LongCall.Progress, call.Context, out var message), message);
    }
}
