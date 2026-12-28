using System.Text;
using System.Text.RegularExpressions;

namespace ServiceTimer.Host;

/// <summary>
/// Keeps where the kiosk last crashed, for a report that someone allowed.
/// Messages and file paths stay out, because they can quote data. See
/// docs/REPORTS.md.
/// </summary>
public static partial class CrashFile
{
    private const string Name = "crash.txt";

    [GeneratedRegex(@"^\s*at (?<method>[^\r\n(]+)\(", RegexOptions.Multiline)]
    private static partial Regex Frame();

    public static void Write(string folder, Exception error)
    {
        var text = new StringBuilder();
        for (Exception? reason = error; reason != null; reason = reason.InnerException)
        {
            text.Append(reason.GetType().Name).Append(" 0x").Append(reason.HResult.ToString("X8")).Append('\n');
            foreach (var frame in Frame().Matches(reason.StackTrace ?? "").Take(30)) text.Append(frame.Groups["method"].Value).Append('\n');
        }
        // This runs while the app ends. It must never add an error of its own.
        try { File.WriteAllText(Path.Combine(folder, Name), text.ToString()); }
        catch (Exception problem) when (problem is IOException or UnauthorizedAccessException) { }
    }

    internal static string? Read(string folder)
    {
        try
        {
            var text = File.ReadAllText(Path.Combine(folder, Name));
            return text.Length > 8000 ? text[..8000] : text;
        }
        catch (Exception problem) when (problem is IOException or UnauthorizedAccessException) { return null; }
    }

    internal static void Clear(string folder) => File.Delete(Path.Combine(folder, Name));
}
