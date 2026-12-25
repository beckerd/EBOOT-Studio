using Avalonia;
using Avalonia.Controls.ApplicationLifetimes;
using Avalonia.Markup.Xaml;
using EBOOTStudio.Views;

namespace EBOOTStudio;

internal sealed class App : Application
{
    public override void Initialize() => AvaloniaXamlLoader.Load(this);

    public override void OnFrameworkInitializationCompleted()
    {
        if (ApplicationLifetime is IClassicDesktopStyleApplicationLifetime desktop)
        {
            var window = new MainWindow();
            desktop.MainWindow = window;
            // Files dropped on the app's icon, or opened with it.
            if (desktop.Args is { Length: > 0 } files) window.Opened += (_, _) => _ = window.OpenAsync([.. files.Select(Path.GetFullPath)]);
        }
        base.OnFrameworkInitializationCompleted();
    }
}
