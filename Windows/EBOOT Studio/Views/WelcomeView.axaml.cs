using System.ComponentModel;
using System.Diagnostics;
using Avalonia.Controls;
using Avalonia.Interactivity;

namespace EBOOTStudio.Views;

internal sealed partial class WelcomeView : UserControl
{
    public WelcomeView() => InitializeComponent();

    public static bool HasLicenses => Directory.Exists(Parts.Licenses);

    private void ShowLicenses(object? sender, RoutedEventArgs e)
    {
        try { Process.Start(new ProcessStartInfo(Parts.Licenses) { UseShellExecute = true }); }
        catch (Win32Exception) { Alert.Show("Windows couldn’t open the licenses folder."); }
    }
}
