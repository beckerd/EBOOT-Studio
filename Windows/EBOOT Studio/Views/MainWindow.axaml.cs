using Avalonia.Controls;
using EBOOTStudio.ViewModels;

namespace EBOOTStudio.Views;

internal sealed partial class MainWindow : Window
{
    private readonly StudioViewModel studio;
    private bool isAsking, mayClose;

    public MainWindow() : this(null) { }

    public MainWindow(IDialogs? dialogs)
    {
        InitializeComponent();
        DataContext = studio = new StudioViewModel(dialogs ?? new WindowDialogs(this));
        // Leave some of the screen around the window on small or enlarged displays.
        if (Screens.Primary is { } screen) Height = Math.Clamp(screen.WorkingArea.Height / screen.Scaling - 24, MinHeight, Height);
    }

    public Task OpenAsync(IReadOnlyList<string> files) => studio.OpenAsync(files);

    protected override void OnClosing(WindowClosingEventArgs e)
    {
        base.OnClosing(e);
        if (e.Cancel || mayClose || (!studio.IsSaving && !studio.HasPendingChanges)) return;
        e.Cancel = true;
        if (!studio.IsSaving && !isAsking) _ = AskAndCloseAsync();
    }

    private async Task AskAndCloseAsync()
    {
        isAsking = true;
        mayClose = await studio.MayDiscardAsync();
        isAsking = false;
        if (mayClose) Close();
    }

    protected override void OnClosed(EventArgs e)
    {
        base.OnClosed(e);
        studio.Close();
    }
}
