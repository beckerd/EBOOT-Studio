using System.Runtime.InteropServices;
using EBOOTStudio.Engine;

namespace EBOOTStudio.Media;

// Turns a sound file, or the sound of a video, into menu music (SND0.AT3). The
// menu plays ATRAC3 at 44.1 kHz in stereo. This follows MenuMusic.swift.
internal static class MenuMusic
{
    public const int SampleRate = 44_100;
    // A sound that had to be cut fades out over its last second, so that it
    // doesn't break off, or click each time the menu starts it again.
    private const int FadeSamples = SampleRate;

    public static async Task<byte[]> MakeAsync(MediaSource source, ClipTrim trim, Action<double> progress, CancellationToken cancel)
    {
        var samples = await SamplesAsync(source, trim, cancel);
        progress(0.2);
        return await Task.Run(() => PSPMedia.MakeMusic(samples, value => progress(0.2 + value * 0.8), cancel), cancel);
    }

    // The selected sound, left and right taking turns.
    public static async Task<short[]> SamplesAsync(MediaSource source, ClipTrim trim, CancellationToken cancel)
    {
        if (!source.HasSound || trim.LimitedTo(source.Duration) is not { } clip) throw NoSound();
        byte[] bytes;
        try { bytes = await FFmpeg.RunAsync("ffmpeg", source.Sound(clip.Start, clip.Duration, SampleRate), cancel: cancel); }
        catch (FFmpegException) { throw new StudioException("The file isn’t a sound or video this app can read."); }

        var limit = (int)Math.Round(clip.Duration * SampleRate) * 2;
        var samples = MemoryMarshal.Cast<byte, short>(bytes)[..Math.Min(limit, bytes.Length / 4 * 2)].ToArray();
        if (samples.Length == 0) throw NoSound();

        if (source.Duration > clip.End + 0.05)
        {
            var length = Math.Min(FadeSamples, samples.Length / 2);
            var start = samples.Length / 2 - length;
            for (var index = 0; index < length; index++)
            {
                var gain = (double)(length - index) / length;
                samples[(start + index) * 2] = (short)(samples[(start + index) * 2] * gain);
                samples[(start + index) * 2 + 1] = (short)(samples[(start + index) * 2 + 1] * gain);
            }
        }
        return samples;
    }

    private static StudioException NoSound() => new("The file has no sound in it.");
}
