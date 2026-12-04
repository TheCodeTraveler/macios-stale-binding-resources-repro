using Microsoft.Maui.Controls;
using Microsoft.Maui.Hosting;
using UIKit;

namespace StaleNative;

public static class Program
{
	static void Main(string[] args) => UIApplication.Main(args, null, typeof(AppDelegate));
}

[Foundation.Register(nameof(AppDelegate))]
public class AppDelegate : Microsoft.Maui.MauiUIApplicationDelegate
{
	protected override MauiApp CreateMauiApp() => MauiProgram.CreateMauiApp();
}

// Named by UISceneDelegateClassName in Info.plist; the iOS 27 SDK terminates apps that do not adopt the UIScene life cycle.
[Foundation.Register(nameof(SceneDelegate))]
public class SceneDelegate : Microsoft.Maui.MauiUISceneDelegate
{
}

public static class MauiProgram
{
	public static MauiApp CreateMauiApp() => MauiApp.CreateBuilder().UseMauiApp<App>().Build();
}

public class App : Application
{
	protected override Window CreateWindow(IActivationState? activationState) => new(new ContentPage { Content = new Label { Text = "StaleNative" } });
}
