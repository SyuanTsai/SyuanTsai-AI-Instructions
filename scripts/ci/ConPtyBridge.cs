using System;
using System.ComponentModel;
using System.Runtime.InteropServices;
using System.Security.Principal;
using System.Text;

// This console program runs attached to ConPTY and sets the real console handles
// in STARTUPINFO before PowerShell or .NET can cache its redirection state.
internal static class ConPtyBridge
{
    private const uint CreateSuspended = 0x00000004;
    private const uint TokenQuery = 0x0008;
    private const uint TokenAdjustDefault = 0x0080;
    private const int TokenOwner = 4;

    [StructLayout(LayoutKind.Sequential)]
    private struct SecurityAttributes
    {
        public int Size;
        public IntPtr Descriptor;
        public int InheritHandle;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct StartupInfo
    {
        public int Size;
        public IntPtr Reserved, Desktop, Title;
        public uint X, Y, XSize, YSize, XChars, YChars, Fill, Flags;
        public ushort Show, ReservedSize;
        public IntPtr ReservedData, Input, Output, Error;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct ProcessInfo
    {
        public IntPtr Process, Thread;
        public uint ProcessId, ThreadId;
    }

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern IntPtr CreateFileW(string name, uint access, uint share, ref SecurityAttributes security,
        uint creation, uint flags, IntPtr template);
    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool GetConsoleMode(IntPtr handle, out uint mode);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern bool CreateProcessW(string application, StringBuilder command, IntPtr processSecurity,
        IntPtr threadSecurity, bool inherit, uint flags, IntPtr environment, IntPtr directory,
        ref StartupInfo startup, out ProcessInfo process);
    [DllImport("advapi32.dll", SetLastError = true)]
    private static extern bool OpenProcessToken(IntPtr process, uint access, out IntPtr token);
    [DllImport("advapi32.dll", SetLastError = true)]
    private static extern bool SetTokenInformation(IntPtr token, int informationClass, ref IntPtr information, int size);
    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern uint ResumeThread(IntPtr thread);
    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool TerminateProcess(IntPtr process, uint exitCode);
    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern uint WaitForSingleObject(IntPtr handle, uint timeout);
    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool GetExitCodeProcess(IntPtr handle, out uint exitCode);
    [DllImport("kernel32.dll")]
    private static extern bool CloseHandle(IntPtr handle);

    private static IntPtr OpenConsole(string name)
    {
        var security = new SecurityAttributes { Size = Marshal.SizeOf(typeof(SecurityAttributes)), InheritHandle = 1 };
        var handle = CreateFileW(name, 0xC0000000, 3, ref security, 3, 0, IntPtr.Zero);
        if (handle == new IntPtr(-1)) throw new Win32Exception(Marshal.GetLastWin32Error(), name);
        uint mode;
        if (GetConsoleMode(handle, out mode)) return handle;
        int error = Marshal.GetLastWin32Error();
        CloseHandle(handle);
        throw new Win32Exception(error, "GetConsoleMode(" + name + ")");
    }

    // An administrator logon may default new files to group ownership. Give the
    // console worker the current user's default ownership before it creates files.
    private static void SetWorkerDefaultOwner(IntPtr process)
    {
        SecurityIdentifier user;
        IntPtr token;
        if (!OpenProcessToken(process, TokenQuery, out token))
            throw new Win32Exception(Marshal.GetLastWin32Error(), "Query console worker token");
        try
        {
            using (var identity = new WindowsIdentity(token))
            {
                user = identity.User;
                if (user.Equals(identity.Owner)) return;
            }
        }
        finally { CloseHandle(token); }

        if (!OpenProcessToken(process, TokenAdjustDefault, out token))
            throw new Win32Exception(Marshal.GetLastWin32Error(), "Open console worker token for owner adjustment");
        try
        {
            var sid = new byte[user.BinaryLength];
            user.GetBinaryForm(sid, 0);
            var buffer = GCHandle.Alloc(sid, GCHandleType.Pinned);
            try
            {
                var owner = buffer.AddrOfPinnedObject();
                if (!SetTokenInformation(token, TokenOwner, ref owner, IntPtr.Size))
                    throw new Win32Exception(Marshal.GetLastWin32Error(), "SetTokenInformation console worker owner");
            }
            finally { buffer.Free(); }
        }
        finally { CloseHandle(token); }
    }

    private static int Main(string[] args)
    {
        bool useCurrentUserAsDefaultOwner = args.Length == 3 && args[2] == "--use-current-user-as-default-owner";
        if (args.Length != 2 && !useCurrentUserAsDefaultOwner) return 87;
        var input = IntPtr.Zero;
        var output = IntPtr.Zero;
        try
        {
            input = OpenConsole("CONIN$");
            output = OpenConsole("CONOUT$");
            var startup = new StartupInfo {
                Size = Marshal.SizeOf(typeof(StartupInfo)), Flags = 0x100, Input = input, Output = output, Error = output
            };
            uint creationFlags = useCurrentUserAsDefaultOwner ? CreateSuspended : 0;
            ProcessInfo process;
            if (!CreateProcessW(args[0], new StringBuilder(args[1]), IntPtr.Zero, IntPtr.Zero,
                    true, creationFlags, IntPtr.Zero, IntPtr.Zero, ref startup, out process))
                throw new Win32Exception(Marshal.GetLastWin32Error(), "CreateProcessW console worker");
            bool exited = false;
            try
            {
                if (useCurrentUserAsDefaultOwner)
                {
                    SetWorkerDefaultOwner(process.Process);
                    if (ResumeThread(process.Thread) == uint.MaxValue)
                        throw new Win32Exception(Marshal.GetLastWin32Error(), "ResumeThread console worker");
                }
                if (WaitForSingleObject(process.Process, uint.MaxValue) != 0)
                    throw new Win32Exception(Marshal.GetLastWin32Error(), "Wait for console worker");
                exited = true;
                uint exitCode;
                if (!GetExitCodeProcess(process.Process, out exitCode))
                    throw new Win32Exception(Marshal.GetLastWin32Error(), "Read console worker exit code");
                return unchecked((int)exitCode);
            }
            finally
            {
                if (!exited) TerminateProcess(process.Process, 1);
                CloseHandle(process.Thread);
                CloseHandle(process.Process);
            }
        }
        catch (Exception error)
        {
            Console.Error.WriteLine("ConPTY bridge: " + error.Message);
            return 1;
        }
        finally
        {
            if (input != IntPtr.Zero) CloseHandle(input);
            if (output != IntPtr.Zero) CloseHandle(output);
        }
    }
}
