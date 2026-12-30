using Avalonia.Controls;
using EBOOTStudio.ViewModels;

namespace EBOOTStudio.Views;

internal sealed partial class ConverterWindow : PanelWindow
{
    private readonly ConverterViewModel converter;

    public ConverterWindow() : this([]) { }

    public ConverterWindow(IReadOnlyList<string> files)
    {
        InitializeComponent();
        DataContext = converter = new ConverterViewModel(new WindowDialogs(this), files);
        converter.Finished += Close;
    }

    protected override void OnClosing(WindowClosingEventArgs e)
    {
        base.OnClosing(e);
        if (!converter.IsConverting || e.IsProgrammatic) return;
        // The same as Cancel: it closes once the unfinished file is gone.
        e.Cancel = true;
        converter.CancelCommand.Execute(null);
    }
}
