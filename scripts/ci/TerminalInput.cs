namespace RunnerCI
{
    public static class TerminalInput
    {
        private const int StdInput = -10;
        private const uint ReadWrite = 0xC0000000;
        private const uint ShareReadWrite = 3;
        private const uint OpenExisting = 3;

        [System.Runtime.InteropServices.DllImport("kernel32.dll")]
        private static extern System.IntPtr GetStdHandle(int standardHandle);

        [System.Runtime.InteropServices.DllImport("kernel32.dll", SetLastError = true)]
        private static extern bool GetConsoleMode(System.IntPtr handle, out uint mode);

        [System.Runtime.InteropServices.DllImport("kernel32.dll", CharSet = System.Runtime.InteropServices.CharSet.Unicode, SetLastError = true)]
        private static extern System.IntPtr CreateFileW(string name, uint access, uint share, System.IntPtr security,
            uint creation, uint flags, System.IntPtr template);

        [System.Runtime.InteropServices.DllImport("kernel32.dll", SetLastError = true)]
        private static extern bool SetStdHandle(int standardHandle, System.IntPtr handle);

        [System.Runtime.InteropServices.DllImport("kernel32.dll")]
        private static extern bool CloseHandle(System.IntPtr handle);

        [System.Runtime.InteropServices.DllImport("libc", EntryPoint = "isatty")]
        private static extern int IsTty(int descriptor);

        public static bool HasTerminalInput()
        {
            return System.Runtime.InteropServices.RuntimeInformation.IsOSPlatform(System.Runtime.InteropServices.OSPlatform.Windows)
                ? GetConsoleMode(GetStdHandle(StdInput), out _) : IsTty(0) == 1;
        }

        public static void BindWindowsInput()
        {
            if (HasTerminalInput()) return;
            var input = CreateFileW("CONIN$", ReadWrite, ShareReadWrite, System.IntPtr.Zero,
                OpenExisting, 0, System.IntPtr.Zero);
            if (input == new System.IntPtr(-1))
                throw new System.ComponentModel.Win32Exception(System.Runtime.InteropServices.Marshal.GetLastWin32Error(), "Open CONIN$");

            if (!GetConsoleMode(input, out _) || !SetStdHandle(StdInput, input))
            {
                int error = System.Runtime.InteropServices.Marshal.GetLastWin32Error();
                CloseHandle(input);
                throw new System.ComponentModel.Win32Exception(error, "Bind console stdin");
            }

            // The replacement is the process's standard input for the rest of its lifetime.
        }
    }
}
