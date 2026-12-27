// Drives the real Explorer context menu (IContextMenu) for one or more files in the same folder.
using System;
using System.Collections.Generic;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;

public static class ShellMenu
{
    [ComImport, Guid("000214E6-0000-0000-C000-000000000046"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IShellFolder
    {
        void ParseDisplayName(IntPtr h, IntPtr bc, [MarshalAs(UnmanagedType.LPWStr)] string name, IntPtr eaten, out IntPtr pidl, IntPtr attr);
        void EnumObjects(); void BindToObject(); void BindToStorage(); void CompareIDs(); void CreateViewObject(); void GetAttributesOf();
        void GetUIObjectOf(IntPtr h, uint n, [MarshalAs(UnmanagedType.LPArray)] IntPtr[] pidls, ref Guid iid, IntPtr r, [MarshalAs(UnmanagedType.IUnknown)] out object o);
    }
    [ComImport, Guid("000214F4-0000-0000-C000-000000000046"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IContextMenu2
    {
        [PreserveSig] int QueryContextMenu(IntPtr menu, uint index, uint first, uint last, uint flags);
        void InvokeCommand(ref Invoke i);
        [PreserveSig] int GetCommandString(IntPtr id, uint type, IntPtr r, IntPtr name, uint max);
        [PreserveSig] int HandleMenuMsg(uint msg, IntPtr w, IntPtr l);
    }
    [StructLayout(LayoutKind.Sequential)] struct Invoke { public int size; public uint mask; public IntPtr hwnd, verb, args, dir; public int show; public uint hotkey; public IntPtr icon; }
    [DllImport("shell32.dll", CharSet = CharSet.Unicode, PreserveSig = false)] static extern void SHParseDisplayName(string name, IntPtr bc, out IntPtr pidl, uint a, out uint b);
    [DllImport("shell32.dll", PreserveSig = false)] static extern void SHBindToParent(IntPtr pidl, ref Guid iid, out IShellFolder folder, out IntPtr last);
    [DllImport("user32.dll")] static extern IntPtr CreatePopupMenu();
    [DllImport("user32.dll")] static extern int GetMenuItemCount(IntPtr m);
    [DllImport("user32.dll")] static extern IntPtr GetSubMenu(IntPtr m, int i);
    [DllImport("user32.dll")] static extern int GetMenuItemID(IntPtr m, int i);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetMenuString(IntPtr m, uint i, StringBuilder s, int max, uint flag);

    /// <summary>Labels under "Convert to" (null if absent). If click is one of them, it is invoked.</summary>
    public static string[] ConvertTo(string[] files, string click)
    {
        IContextMenu2 cm;
        var menu = Open(files, out cm);
        for (int i = 0; i < GetMenuItemCount(menu); i++)
        {
            if (Text(menu, i) != "Convert to") continue;
            var sub = GetSubMenu(menu, i);
            cm.HandleMenuMsg(0x117, sub, (IntPtr)i);   // WM_INITMENUPOPUP fills the submenu
            var labels = new List<string>();
            for (int j = 0; j < GetMenuItemCount(sub); j++)
            {
                labels.Add(Text(sub, j));
                if (labels[j] == click) Click(cm, sub, j);
            }
            return labels.ToArray();
        }
        return null;
    }

    /// <summary>How many "Compress" entries the menu has, clicking the first if asked to.</summary>
    public static int Compress(string[] files, bool click)
    {
        IContextMenu2 cm;
        var menu = Open(files, out cm);
        int found = 0;
        for (int i = 0; i < GetMenuItemCount(menu); i++)
            if (Text(menu, i) == "Compress" && found++ == 0 && click) Click(cm, menu, i);
        return found;
    }

    static void Click(IContextMenu2 cm, IntPtr menu, int i)
    {
        var inv = new Invoke { size = Marshal.SizeOf(typeof(Invoke)), verb = (IntPtr)(GetMenuItemID(menu, i) - 1), show = 1 };
        cm.InvokeCommand(ref inv);
    }

    static IntPtr Open(string[] files, out IContextMenu2 cm)
    {
        var iidFolder = new Guid("000214E6-0000-0000-C000-000000000046");
        var iidMenu = new Guid("000214E4-0000-0000-C000-000000000046");
        IShellFolder folder = null;
        var items = new IntPtr[files.Length];
        for (int i = 0; i < files.Length; i++)
        {
            IntPtr full; uint x;
            SHParseDisplayName(files[i], IntPtr.Zero, out full, 0, out x);
            SHBindToParent(full, ref iidFolder, out folder, out items[i]);
        }
        object o;
        folder.GetUIObjectOf(IntPtr.Zero, (uint)items.Length, items, ref iidMenu, IntPtr.Zero, out o);
        cm = (IContextMenu2)o;
        var menu = CreatePopupMenu();
        cm.QueryContextMenu(menu, 0, 1, 0x7fff, 0);
        return menu;
    }

    static string Text(IntPtr m, int i) { var s = new StringBuilder(256); GetMenuString(m, (uint)i, s, 256, 0x400); return s.ToString().Replace("&", ""); }
}
