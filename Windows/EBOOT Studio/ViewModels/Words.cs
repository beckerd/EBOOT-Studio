namespace EBOOTStudio.ViewModels;

// Numbers the way the app writes them.
internal static class Words
{
    public static string Size(long bytes) => bytes switch
    {
        < 1000 => $"{bytes} bytes",
        < 999_500 => $"{Math.Round(bytes / 1e3)} kB",
        _ => $"{bytes / 1e6:0.#} MB",
    };

    public static string Length(double seconds)
    {
        var whole = (int)Math.Round(seconds);
        return whole < 60 ? $"{whole} sec" : whole % 60 == 0 ? $"{whole / 60} min" : $"{whole / 60} min {whole % 60} sec";
    }

    public static string Clock(double seconds) => $"{(int)seconds / 60}:{(int)seconds % 60:00}";

    // To the hundredth, for trimming.
    public static string FineClock(double seconds)
    {
        var ticks = (int)Math.Round(seconds * 100, MidpointRounding.AwayFromZero);
        return $"{ticks / 6000}:{ticks / 100 % 60:00}.{ticks % 100:00}";
    }
}
