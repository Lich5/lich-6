param([int]$ProcessId)
Add-Type @'
using System; using System.Text; using System.Collections.Generic; using System.Runtime.InteropServices;
public static class Placement {
  public struct R { public int L, T, Rt, B; }
  [StructLayout(LayoutKind.Sequential)] public struct MI { public int size; public R monitor; public R work; public uint flags; }
  delegate bool V(IntPtr w, IntPtr d);
  [DllImport("user32.dll")] static extern bool EnumWindows(V v, IntPtr d);
  [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr w, out uint p);
  [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr w);
  [DllImport("user32.dll")] static extern bool GetWindowRect(IntPtr w, out R r);
  [DllImport("user32.dll", CharSet=CharSet.Unicode)] static extern int GetWindowText(IntPtr w, StringBuilder s, int n);
  [DllImport("user32.dll")] static extern IntPtr MonitorFromWindow(IntPtr w, uint f);
  [DllImport("user32.dll")] static extern bool GetMonitorInfo(IntPtr m, ref MI i);
  [DllImport("user32.dll")] static extern bool SetProcessDpiAwarenessContext(IntPtr c);
  public static string Read(uint pid) {
    SetProcessDpiAwarenessContext(new IntPtr(-4));
    var rows = new List<string>();
    EnumWindows((w, d) => { uint p; GetWindowThreadProcessId(w, out p);
      if (p != pid || !IsWindowVisible(w)) return true;
      var t = new StringBuilder(200); GetWindowText(w, t, 200); if (t.Length == 0) return true;
      R r; GetWindowRect(w, out r); var i = new MI(); i.size = Marshal.SizeOf(i);
      GetMonitorInfo(MonitorFromWindow(w, 2), ref i);
      rows.Add("{\"rect\":["+r.L+","+r.T+","+r.Rt+","+r.B+"],\"work\":["+i.work.L+","+i.work.T+","+i.work.Rt+","+i.work.B+"],\"on_a_display\":"+(MonitorFromWindow(w,0)==IntPtr.Zero?"false":"true")+"}");
      return true; }, IntPtr.Zero);
    return "["+string.Join(",", rows)+"]";
  }
}
'@
[Placement]::Read($ProcessId)
