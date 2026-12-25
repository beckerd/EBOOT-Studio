using SkiaSharp;

namespace EBOOTStudio.Media;

// Turns any picture into a PNG the size the game's artwork has: upright, scaled
// to fill, and cropped from the centre.
internal static class ArtworkImage
{
    public static async Task<byte[]> MakeAsync(string path, int width, int height, CancellationToken cancel = default)
    {
        // Existing artwork dimensions come from the game, so bound them before
        // allocating a bitmap. PSP artwork normally fits within 480 × 272.
        if (width is < 1 or > 4096 || height is < 1 or > 4096)
            throw new StudioException("The artwork in this game has invalid pixel dimensions.");
        var bytes = await File.ReadAllBytesAsync(path, cancel);
        if (await Task.Run(() => Make(bytes, width, height), cancel) is { } image) return image;
        // FFmpeg knows formats Skia doesn't, such as the HEIC of an iPhone.
        try
        {
            var converted = await FFmpeg.RunAsync("ffmpeg", ["-i", "file:" + path, "-frames:v", "1", "-c:v", "png", "-f", "image2pipe", "pipe:1"], cancel: cancel);
            if (Make(converted, width, height) is { } result) return result;
        }
        catch (FFmpegException) { }
        throw new StudioException("Choose a complete image that this app can read.");
    }

    // Null if the bytes aren't a whole picture in a format Skia knows.
    private static byte[]? Make(byte[] bytes, int width, int height)
    {
        using var data = SKData.CreateCopy(bytes);
        using var codec = SKCodec.Create(data);
        if (codec is null || codec.Info.Width < 1 || codec.Info.Height < 1) return null;

        // Decode large photos smaller, keeping enough detail to fill the artwork.
        var isTurned = codec.EncodedOrigin >= SKEncodedOrigin.LeftTop;
        var (across, down) = isTurned ? (codec.Info.Height, codec.Info.Width) : (codec.Info.Width, codec.Info.Height);
        var scale = Math.Min(1, 2 * Math.Max((double)width / across, (double)height / down));
        var size = codec.GetScaledDimensions((float)scale);
        using var color = SKColorSpace.CreateSrgb();
        using var picture = new SKBitmap(new SKImageInfo(size.Width, size.Height, SKColorType.Rgba8888, SKAlphaType.Premul, color));
        if (codec.GetPixels(picture.Info, picture.GetPixels()) != SKCodecResult.Success) return null;

        // A correctly sized PNG can keep its palette and original compression.
        if (codec.EncodedFormat == SKEncodedImageFormat.Png && codec.EncodedOrigin == SKEncodedOrigin.TopLeft
            && codec.Info.Width == width && codec.Info.Height == height) return bytes;

        // Drawn at twice the size and then halved, which keeps fine detail
        // from turning into jagged edges.
        using var large = SKSurface.Create(new SKImageInfo(width * 2, height * 2, SKColorType.Rgba8888, SKAlphaType.Premul, color));
        using var image = SKImage.FromBitmap(picture);
        var (shownWidth, shownHeight) = isTurned ? (size.Height, size.Width) : (size.Width, size.Height);
        var fill = Math.Max(width * 2f / shownWidth, height * 2f / shownHeight);
        large.Canvas.Clear(SKColors.Transparent);
        large.Canvas.Translate(width, height);
        large.Canvas.Scale(fill);
        large.Canvas.Translate(-shownWidth / 2f, -shownHeight / 2f);
        large.Canvas.Concat(Upright(codec.EncodedOrigin, size.Width, size.Height));
        var sampling = fill < 1 ? new SKSamplingOptions(SKFilterMode.Linear, SKMipmapMode.Linear) : new SKSamplingOptions(SKCubicResampler.Mitchell);
        large.Canvas.DrawImage(image, 0, 0, sampling);

        using var final = SKSurface.Create(new SKImageInfo(width, height, SKColorType.Rgba8888, SKAlphaType.Premul, color));
        final.Canvas.Clear(SKColors.Transparent);
        using var drawn = large.Snapshot();
        final.Canvas.DrawImage(drawn, new SKRect(0, 0, width, height), new SKSamplingOptions(SKFilterMode.Linear));
        using var result = final.Snapshot();
        using var png = result.Encode(SKEncodedImageFormat.Png, 100);
        return png.ToArray();
    }

    // Cameras store pictures the way the sensor lay, and say how to turn them.
    private static SKMatrix Upright(SKEncodedOrigin origin, float width, float height) => origin switch
    {
        SKEncodedOrigin.TopRight => new SKMatrix(-1, 0, width, 0, 1, 0, 0, 0, 1),
        SKEncodedOrigin.BottomRight => new SKMatrix(-1, 0, width, 0, -1, height, 0, 0, 1),
        SKEncodedOrigin.BottomLeft => new SKMatrix(1, 0, 0, 0, -1, height, 0, 0, 1),
        SKEncodedOrigin.LeftTop => new SKMatrix(0, 1, 0, 1, 0, 0, 0, 0, 1),
        SKEncodedOrigin.RightTop => new SKMatrix(0, -1, height, 1, 0, 0, 0, 0, 1),
        SKEncodedOrigin.RightBottom => new SKMatrix(0, -1, height, -1, 0, width, 0, 0, 1),
        SKEncodedOrigin.LeftBottom => new SKMatrix(0, 1, 0, -1, 0, width, 0, 0, 1),
        _ => SKMatrix.Identity,
    };
}
