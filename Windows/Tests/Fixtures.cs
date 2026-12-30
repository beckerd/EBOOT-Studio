using System.Buffers.Binary;
using System.Text;
using EBOOTStudio.Media;
using SkiaSharp;

namespace EBOOTStudio.Tests;

// A folder that's gone again after the test, and small made-up files to put in it.
internal sealed class Scratch : IDisposable
{
    public string Folder { get; } = Directory.CreateTempSubdirectory("EBOOT Studio tests ").FullName;

    public string this[string name] => Path.Combine(Folder, name);

    public string Write(string name, byte[] bytes)
    {
        File.WriteAllBytes(this[name], bytes);
        return this[name];
    }

    // Has FFmpeg make a clip from its own test patterns.
    public async Task<string> ClipAsync(string name, params string[] arguments)
    {
        await FFmpeg.RunAsync("ffmpeg", [.. arguments, this[name]]);
        return this[name];
    }

    // Windows won't delete a file while a program that was just stopped still has it open.
    public void Dispose()
    {
        for (var attempt = 1; ; attempt++)
        {
            try
            {
                Directory.Delete(Folder, true);
                return;
            }
            catch (Exception error) when (attempt < 50 && error is IOException or UnauthorizedAccessException) { Thread.Sleep(100); }
        }
    }
}

internal static class Fixtures
{
    private static readonly string[] SectionNames =
        ["PARAM.SFO", "ICON0.PNG", "ICON1.PMF", "PIC0.PNG", "PIC1.PNG", "SND0.AT3", "DATA.PSP", "DATA.PSAR"];

    public static byte[] Picture(int width, int height, SKColor color, SKEncodedImageFormat format = SKEncodedImageFormat.Png)
    {
        using var bitmap = new SKBitmap(width, height);
        bitmap.Erase(color);
        return bitmap.Encode(format, 95).ToArray();
    }

    // A PARAM.SFO that holds only a title.
    public static byte[] TitleFile(string title)
    {
        var bytes = new byte[44 + 128];
        "\0PSF"u8.CopyTo(bytes);
        Put(bytes, 4, 0x101);
        Put(bytes, 8, 36);
        Put(bytes, 12, 44);
        Put(bytes, 16, 1);
        BinaryPrimitives.WriteUInt16LittleEndian(bytes.AsSpan(22), 0x0204);
        var text = Encoding.UTF8.GetBytes(title + "\0");
        Put(bytes, 24, (uint)text.Length);
        Put(bytes, 28, 128);
        "TITLE\0"u8.CopyTo(bytes.AsSpan(36));
        text.CopyTo(bytes, 44);
        return bytes;
    }

    public static byte[] PBP(string title, params (string Name, byte[] Data)[] extras)
    {
        var sections = SectionNames.Select(name => name switch
        {
            "PARAM.SFO" => TitleFile(title),
            "ICON0.PNG" => Picture(144, 80, SKColors.SeaGreen),
            _ => extras.FirstOrDefault(extra => extra.Name == name).Data ?? [],
        }).ToArray();
        var header = new byte[40];
        "\0PBP"u8.CopyTo(header);
        Put(header, 4, 0x10000);
        var offset = 40;
        for (var index = 0; index < 8; index++)
        {
            Put(header, 8 + index * 4, (uint)offset);
            offset += sections[index].Length;
        }
        return [.. header, .. sections.SelectMany(section => section)];
    }

    // The smallest disc image with a PSP_GAME folder, as DiscRegression.swift makes it.
    public static byte[] ISO(string title)
    {
        const int sector = 2048;
        var image = new byte[22 * sector];
        void At(int block, int offset, params byte[][] parts) => parts.SelectMany(part => part).ToArray().CopyTo(image, block * sector + offset);
        static byte[] Both(int value)
        {
            var bytes = new byte[8];
            BinaryPrimitives.WriteInt32LittleEndian(bytes, value);
            BinaryPrimitives.WriteInt32BigEndian(bytes.AsSpan(4), value);
            return bytes;
        }
        static byte[] Record(string name, int block, int size = sector, bool isFolder = false)
        {
            byte[] record = [0, 0, .. Both(block), .. Both(size), .. new byte[7], (byte)(isFolder ? 2 : 0), 0, 0, 1, 0, 0, 1,
                (byte)name.Length, .. Encoding.ASCII.GetBytes(name)];
            if (record.Length % 2 != 0) record = [.. record, 0];
            record[0] = (byte)record.Length;
            return record;
        }
        var file = TitleFile(title);
        At(16, 0, [1], "CD001"u8.ToArray(), [1]);
        At(16, 80, Both(22));
        At(16, 128, [0, 8, 8, 0]);
        At(16, 156, Record("\0", 18, isFolder: true));
        At(17, 0, [255], "CD001"u8.ToArray(), [1]);
        At(18, 0, Record("\0", 18, isFolder: true), Record("\u0001", 18, isFolder: true), Record("PSP_GAME", 19, isFolder: true));
        At(19, 0, Record("\0", 19, isFolder: true), Record("\u0001", 18, isFolder: true), Record("PARAM.SFO;1", 20, file.Length));
        At(20, 0, file);
        return image;
    }

    private static void Put(byte[] bytes, int offset, uint value) => BinaryPrimitives.WriteUInt32LittleEndian(bytes.AsSpan(offset), value);
}
