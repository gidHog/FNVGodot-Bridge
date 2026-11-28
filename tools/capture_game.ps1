# Captures the Fallout: New Vegas client area to a PNG (DPI-aware, so display scaling doesn't crop it).
# usage: powershell -File capture_game.ps1 <out.png>
param([string]$Out)
Add-Type -AssemblyName System.Drawing
Add-Type @'
using System; using System.Runtime.InteropServices;
public class W {
  [DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
  [DllImport("user32.dll")] public static extern bool GetClientRect(IntPtr h, out RECT r);
  [DllImport("user32.dll")] public static extern bool ClientToScreen(IntPtr h, ref POINT p);
  public struct RECT { public int l, t, r, b; }
  public struct POINT { public int x, y; }
}
'@
[W]::SetProcessDPIAware() | Out-Null
$proc = Get-Process FalloutNV -ErrorAction SilentlyContinue
$r = New-Object W+RECT; $p = New-Object W+POINT
if ($proc) { [W]::GetClientRect($proc.MainWindowHandle, [ref]$r) | Out-Null; [W]::ClientToScreen($proc.MainWindowHandle, [ref]$p) | Out-Null }
if ($r.r -le 0 -or $r.b -le 0) {
  # game not running or minimized: capture the primary screen instead
  Add-Type -AssemblyName System.Windows.Forms
  $sb = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds
  $r.r = $sb.Width; $r.b = $sb.Height; $p.x = $sb.X; $p.y = $sb.Y
}
$b = New-Object System.Drawing.Bitmap ($r.r), ($r.b)
$g = [System.Drawing.Graphics]::FromImage($b)
$g.CopyFromScreen($p.x, $p.y, 0, 0, $b.Size)
$b.Save($Out)
"captured $($r.r)x$($r.b) at $($p.x),$($p.y)"
