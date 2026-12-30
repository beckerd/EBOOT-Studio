using System.ComponentModel;
using System.Diagnostics;

namespace EBOOTStudio.Media;

// What FFmpeg said when it couldn't do something. For looking into, not for showing.
internal sealed class FFmpegException(string message) : Exception(message);

// Runs the FFmpeg programs that come with the app.
internal static class FFmpeg
{
    // Everything `program` writes, once it's done.
    public static async Task<byte[]> RunAsync(string program, IEnumerable<string> arguments,
        ReadOnlyMemory<byte> input = default, CancellationToken cancel = default)
    {
        using var output = new MemoryStream();
        await StartAsync(program, arguments, input, stream => stream.CopyToAsync(output, cancel), cancel);
        return output.ToArray();
    }

    // FFmpeg's output in pieces of `size` bytes, as they come. The last one is
    // shorter if that's how the output ends.
    public static Task ReadAsync(IEnumerable<string> arguments, int size, Func<ReadOnlyMemory<byte>, ValueTask> take,
        CancellationToken cancel = default) =>
        StartAsync("ffmpeg", arguments, default, async stream =>
        {
            var piece = new byte[size];
            int count;
            while ((count = await stream.ReadAtLeastAsync(piece, size, throwOnEndOfStream: false, cancel)) > 0)
                await take(piece.AsMemory(0, count));
        }, cancel);

    private static async Task StartAsync(string program, IEnumerable<string> arguments, ReadOnlyMemory<byte> input,
        Func<Stream, Task> read, CancellationToken cancel)
    {
        cancel.ThrowIfCancellationRequested();
        using var process = new Process
        {
            StartInfo = new ProcessStartInfo(Parts.Program(program))
            {
                CreateNoWindow = true,
                RedirectStandardInput = true,
                RedirectStandardOutput = true,
                RedirectStandardError = true,
            },
        };
        process.StartInfo.ArgumentList.Add("-hide_banner");
        process.StartInfo.ArgumentList.Add("-loglevel");
        process.StartInfo.ArgumentList.Add("error");
        foreach (var argument in arguments) process.StartInfo.ArgumentList.Add(argument);
        // Starting a program can take a while, with a virus scanner looking on.
        try { await Task.Run(process.Start, cancel); }
        catch (Win32Exception) { throw new StudioException($"Windows couldn’t start the bundled {Path.GetFileName(Parts.Program(program))}. Reopen EBOOT Studio and check for a Windows security notification."); }

        try
        {
            using var stop = cancel.Register(() => Stop(process));
            var errors = process.StandardError.ReadToEndAsync(CancellationToken.None);
            var feeding = FeedAsync(process.StandardInput.BaseStream, input);
            await read(process.StandardOutput.BaseStream);
            await feeding;
            await process.WaitForExitAsync(CancellationToken.None);
            cancel.ThrowIfCancellationRequested();
            if (process.ExitCode != 0) throw new FFmpegException(await errors);
        }
        catch (IOException) when (cancel.IsCancellationRequested) { throw new OperationCanceledException(cancel); }
        finally { Stop(process); }
    }

    private static async Task FeedAsync(Stream stream, ReadOnlyMemory<byte> input)
    {
        // A program that gives up early closes its end. Its exit code says so.
        try
        {
            await using (stream) await stream.WriteAsync(input);
        }
        catch (IOException) { }
    }

    private static void Stop(Process process)
    {
        try { if (!process.HasExited) process.Kill(); }
        catch (InvalidOperationException) { }
        catch (Win32Exception) { }
    }
}
