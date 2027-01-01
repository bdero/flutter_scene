# Drives the window of tool/window_probe.dart from outside and saves what it
# shows. Messages are posted to that one window, so nothing else on the
# desktop is touched.
#
#   tool\window_probe.ps1 -Exe <built window_probe.exe> -Out <directory>
param([Parameter(Mandatory)][string]$Exe, [Parameter(Mandatory)][string]$Out)
$ErrorActionPreference = 'Stop'
Add-Type @"
using System;
using System.Runtime.InteropServices;
public static class Win {
  [DllImport("user32.dll", CharSet = CharSet.Unicode)]
  public static extern IntPtr FindWindowW(string cls, string title);
  [DllImport("user32.dll")]
  public static extern bool PrintWindow(IntPtr hwnd, IntPtr hdc, uint flags);
  [DllImport("user32.dll")]
  public static extern bool GetClientRect(IntPtr hwnd, out RECT rect);
  [DllImport("user32.dll")]
  public static extern bool SetWindowPos(IntPtr hwnd, IntPtr after, int x, int y, int cx, int cy, uint flags);
  [DllImport("user32.dll")]
  public static extern bool PostMessageW(IntPtr hwnd, uint message, IntPtr w, IntPtr l);
  [StructLayout(LayoutKind.Sequential)]
  public struct RECT { public int left, top, right, bottom; }
}
"@
Add-Type -AssemblyName System.Drawing

# Saves the window's own pixels, whatever covers it on screen.
function Save-Window($hwnd, $path) {
  $rect = New-Object Win+RECT
  [Win]::GetClientRect($hwnd, [ref]$rect) | Out-Null
  $bitmap = New-Object System.Drawing.Bitmap($rect.right, $rect.bottom)
  $graphics = [System.Drawing.Graphics]::FromImage($bitmap)
  $hdc = $graphics.GetHdc()
  # Client area only, with content drawn by the GPU.
  [Win]::PrintWindow($hwnd, $hdc, 3) | Out-Null
  $graphics.ReleaseHdc($hdc)
  $graphics.Dispose()
  $bitmap.Save($path, [System.Drawing.Imaging.ImageFormat]::Png)
  $bitmap.Dispose()
}

function Post($hwnd, $message, [long]$w, [long]$l) {
  [Win]::PostMessageW($hwnd, $message, [IntPtr]$w, [IntPtr]$l) | Out-Null
}

New-Item -ItemType Directory -Force $Out | Out-Null
$process = Start-Process -FilePath $Exe -PassThru -NoNewWindow `
  -RedirectStandardOutput "$Out\probe.log" -RedirectStandardError "$Out\probe.err"
try {
  $hwnd = [IntPtr]::Zero
  for ($i = 0; $i -lt 150 -and $hwnd -eq [IntPtr]::Zero; $i++) {
    Start-Sleep -Milliseconds 200
    # A plain null would be marshalled as an empty title, which matches nothing.
    $hwnd = [Win]::FindWindowW('SceneNativeWindow', [NullString]::Value)
  }
  if ($hwnd -eq [IntPtr]::Zero) { throw 'the window never opened' }
  Start-Sleep -Seconds 5
  Save-Window $hwnd "$Out\window_1.png"

  # Resize, without moving, raising or activating it.
  [Win]::SetWindowPos($hwnd, [IntPtr]::Zero, 0, 0, 900, 700, 0x16) | Out-Null
  Start-Sleep -Seconds 2
  Save-Window $hwnd "$Out\window_2.png"

  Post $hwnd 0x0100 0x41 0x001E0001       # A down
  Post $hwnd 0x0102 0x61 0x001E0001       # the character it types
  Post $hwnd 0x0101 0x41 0xC01E0001       # A up
  Post $hwnd 0x0200 0 (120 -bor (80 -shl 16))   # pointer to 120, 80
  Post $hwnd 0x0201 1 (120 -bor (80 -shl 16))   # left button down
  Post $hwnd 0x0202 0 (120 -bor (80 -shl 16))   # left button up
  Post $hwnd 0x020A (120 -shl 16) 0             # one wheel step
  Start-Sleep -Seconds 1
  Post $hwnd 0x0010 0 0                   # close
  if (-not $process.WaitForExit(15000)) { 'the window did not close when asked' }
} finally {
  if (-not $process.HasExited) { $process.Kill() }
  Get-Content "$Out\probe.log"
  Get-Content "$Out\probe.err"
}
