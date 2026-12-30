using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Runtime.Versioning;

namespace EBOOTStudio.Media;

// Plays 16-bit sound that's already in memory, from its start.
internal abstract class SoundPlayer : IDisposable
{
    public double Duration { get; }
    // How many seconds have been heard, counting every time around.
    public abstract double Elapsed { get; }
    public abstract void Pause();
    public abstract void Resume();
    public abstract void Dispose();

    protected SoundPlayer(ReadOnlySpan<short> samples, int rate, int channels) => Duration = (double)samples.Length / channels / rate;

    public static SoundPlayer Play(ReadOnlySpan<short> samples, int rate, int channels, bool repeats) =>
        OperatingSystem.IsWindows() ? new WindowsPlayer(samples, rate, channels, repeats) : new SilentPlayer(samples, rate, channels, repeats);
}

// Keeps time without a sound, for trying the app on other systems.
internal sealed class SilentPlayer(ReadOnlySpan<short> samples, int rate, int channels, bool repeats)
    : SoundPlayer(samples, rate, channels)
{
    private readonly Stopwatch clock = Stopwatch.StartNew();

    public override double Elapsed => repeats ? clock.Elapsed.TotalSeconds : Math.Min(Duration, clock.Elapsed.TotalSeconds);
    public override void Pause() => clock.Stop();
    public override void Resume() => clock.Start();
    public override void Dispose() => clock.Stop();
}

[SupportedOSPlatform("windows")]
internal sealed unsafe partial class WindowsPlayer : SoundPlayer
{
    private readonly int rate, channels;
    private readonly bool repeats;
    // Two entries for the same sound. While one plays the other waits its
    // turn, so that repeating leaves no gap.
    private readonly Header* headers;
    private readonly void* sound;
    private nint device;

    public WindowsPlayer(ReadOnlySpan<short> samples, int rate, int channels, bool repeats) : base(samples, rate, channels)
    {
        (this.rate, this.channels, this.repeats) = (rate, channels, repeats);
        var format = new Format
        {
            Tag = 1, Channels = (ushort)channels, Rate = (uint)rate, BytesPerSecond = (uint)(rate * channels * 2),
            BlockAlign = (ushort)(channels * 2), Bits = 16,
        };
        if (waveOutOpen(out device, uint.MaxValue, format, 0, 0, 0) != 0) throw new StudioException("Windows couldn’t start audio playback.");
        var bytes = MemoryMarshal.AsBytes(samples);
        sound = NativeMemory.Alloc((nuint)bytes.Length);
        bytes.CopyTo(new Span<byte>(sound, bytes.Length));
        headers = (Header*)NativeMemory.AllocZeroed(2, (nuint)sizeof(Header));
        for (var index = 0; index < (repeats ? 2 : 1); index++)
        {
            headers[index].Data = sound;
            headers[index].Length = (uint)bytes.Length;
            waveOutPrepareHeader(device, headers + index, sizeof(Header));
            waveOutWrite(device, headers + index, sizeof(Header));
        }
    }

    public override double Elapsed
    {
        get
        {
            if (device == 0) return 0;
            for (var index = 0; repeats && index < 2; index++)
                if ((headers[index].Flags & 1) != 0) waveOutWrite(device, headers + index, sizeof(Header));
            var time = new Time { Kind = 4 };
            if (waveOutGetPosition(device, ref time, sizeof(Time)) != 0) return 0;
            return time.Kind switch
            {
                1 => time.Value / 1000.0,
                2 => (double)time.Value / rate,
                _ => (double)time.Value / (rate * channels * 2),
            };
        }
    }

    public override void Pause() => waveOutPause(device);
    public override void Resume() => waveOutRestart(device);

    public override void Dispose()
    {
        if (device == 0) return;
        waveOutReset(device);
        for (var index = 0; index < (repeats ? 2 : 1); index++) waveOutUnprepareHeader(device, headers + index, sizeof(Header));
        waveOutClose(device);
        device = 0;
        NativeMemory.Free(headers);
        NativeMemory.Free(sound);
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct Format
    {
        public ushort Tag, Channels;
        public uint Rate, BytesPerSecond;
        public ushort BlockAlign, Bits, Extra;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct Header
    {
        public void* Data;
        public uint Length, Recorded;
        public nint User;
        public uint Flags, Loops;
        public nint Next, Reserved;
    }

    // Eight bytes of room, for the kinds of time that need them.
    [StructLayout(LayoutKind.Sequential, Size = 12)]
    private struct Time
    {
        public uint Kind, Value;
    }

    [LibraryImport("winmm")]
    private static partial uint waveOutOpen(out nint device, uint number, in Format format, nint callback, nint instance, uint flags);
    [LibraryImport("winmm")]
    private static partial uint waveOutPrepareHeader(nint device, Header* header, int size);
    [LibraryImport("winmm")]
    private static partial uint waveOutUnprepareHeader(nint device, Header* header, int size);
    [LibraryImport("winmm")]
    private static partial uint waveOutWrite(nint device, Header* header, int size);
    [LibraryImport("winmm")]
    private static partial uint waveOutPause(nint device);
    [LibraryImport("winmm")]
    private static partial uint waveOutRestart(nint device);
    [LibraryImport("winmm")]
    private static partial uint waveOutReset(nint device);
    [LibraryImport("winmm")]
    private static partial uint waveOutClose(nint device);
    [LibraryImport("winmm")]
    private static partial uint waveOutGetPosition(nint device, ref Time time, int size);
}
