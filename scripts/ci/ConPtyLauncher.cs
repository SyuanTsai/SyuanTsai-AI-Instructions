using System;
using System.ComponentModel;
using System.IO;
using System.Linq;
using System.Runtime.InteropServices;
using System.Text;
using Microsoft.Win32.SafeHandles;
namespace RunnerCI {
    public sealed class ConPtyResult { public int ExitCode { get; set; } public string Output { get; set; } = ""; }
    public static class ConPtyLauncher {
        const uint EXTENDED_STARTUPINFO_PRESENT=0x00080000;
        const uint WAIT_OBJECT_0=0;
        const uint WAIT_TIMEOUT=258;
        static readonly IntPtr PROC_THREAD_ATTRIBUTE_PSEUDOCONSOLE=(IntPtr)0x00020016;
        [StructLayout(LayoutKind.Sequential)] struct COORD { public short X; public short Y; public COORD(short x,short y){X=x;Y=y;} }
        [StructLayout(LayoutKind.Sequential)] struct STARTUPINFO { public int cb; public IntPtr lpReserved; public IntPtr lpDesktop; public IntPtr lpTitle; public int dwX; public int dwY; public int dwXSize; public int dwYSize; public int dwXCountChars; public int dwYCountChars; public int dwFillAttribute; public int dwFlags; public short wShowWindow; public short cbReserved2; public IntPtr lpReserved2; public IntPtr hStdInput; public IntPtr hStdOutput; public IntPtr hStdError; }
        [StructLayout(LayoutKind.Sequential,CharSet=CharSet.Unicode)] struct STARTUPINFOEX { public STARTUPINFO StartupInfo; public IntPtr lpAttributeList; }
        [StructLayout(LayoutKind.Sequential)] struct PROCESS_INFORMATION { public IntPtr hProcess; public IntPtr hThread; public uint dwProcessId; public uint dwThreadId; }
        [DllImport("kernel32.dll",SetLastError=true)] static extern bool CreatePipe(out IntPtr read,out IntPtr write,IntPtr attributes,uint size);
        [DllImport("kernel32.dll",SetLastError=true)] static extern int CreatePseudoConsole(COORD size,IntPtr input,IntPtr output,uint flags,out IntPtr pseudoConsole);
        [DllImport("kernel32.dll")] static extern void ClosePseudoConsole(IntPtr pseudoConsole);
        [DllImport("kernel32.dll",SetLastError=true)] static extern bool InitializeProcThreadAttributeList(IntPtr list,int count,uint flags,ref IntPtr size);
        [DllImport("kernel32.dll",SetLastError=true)] static extern bool UpdateProcThreadAttribute(IntPtr list,uint flags,IntPtr attribute,IntPtr value,IntPtr size,IntPtr previous,IntPtr returned);
        [DllImport("kernel32.dll")] static extern void DeleteProcThreadAttributeList(IntPtr list);
        [DllImport("kernel32.dll",CharSet=CharSet.Unicode,SetLastError=true)] static extern bool CreateProcessW(string application,StringBuilder command,IntPtr processAttributes,IntPtr threadAttributes,bool inheritHandles,uint creationFlags,IntPtr environment,string currentDirectory,ref STARTUPINFOEX startupInfo,out PROCESS_INFORMATION processInformation);
        [DllImport("kernel32.dll",SetLastError=true)] static extern uint WaitForSingleObject(IntPtr handle,uint milliseconds);
        [DllImport("kernel32.dll",SetLastError=true)] static extern bool GetExitCodeProcess(IntPtr process,out uint exitCode);
        [DllImport("kernel32.dll",SetLastError=true)] static extern bool TerminateProcess(IntPtr process,uint exitCode);
        [DllImport("kernel32.dll",SetLastError=true)] static extern bool CloseHandle(IntPtr handle);
        static void Check(bool ok,string operation){if(!ok)throw new Win32Exception(Marshal.GetLastWin32Error(),operation);}
        static string Quote(string value){if(value.Length>0&&!value.Any(c=>char.IsWhiteSpace(c)||c=='\"'))return value;var b=new StringBuilder("\"");int slashes=0;foreach(char c in value){if(c=='\\'){slashes++;continue;}if(c=='\"'){b.Append('\\',slashes*2+1);b.Append(c);slashes=0;continue;}b.Append('\\',slashes);slashes=0;b.Append(c);}b.Append('\\',slashes*2);b.Append('\"');return b.ToString();}
        public static string BuildCommandLine(string application,string[] arguments) => string.Join(" ",new[]{Quote(application)}.Concat((arguments??Array.Empty<string>()).Select(Quote)));
        public static ConPtyResult Run(string application,string[] arguments,string currentDirectory,uint timeoutMilliseconds){
            IntPtr inputRead=IntPtr.Zero,inputWrite=IntPtr.Zero,outputRead=IntPtr.Zero,outputWrite=IntPtr.Zero,pseudo=IntPtr.Zero,list=IntPtr.Zero;PROCESS_INFORMATION pi=default;FileStream outputStream=null;StreamReader reader=null;
            try{
                Check(CreatePipe(out inputRead,out inputWrite,IntPtr.Zero,0),"CreatePipe(input)");Check(CreatePipe(out outputRead,out outputWrite,IntPtr.Zero,0),"CreatePipe(output)");
                int hr=CreatePseudoConsole(new COORD(120,40),inputRead,outputWrite,0,out pseudo);if(hr!=0)Marshal.ThrowExceptionForHR(hr);
                IntPtr size=IntPtr.Zero;InitializeProcThreadAttributeList(IntPtr.Zero,1,0,ref size);list=Marshal.AllocHGlobal(size);Check(InitializeProcThreadAttributeList(list,1,0,ref size),"InitializeProcThreadAttributeList");Check(UpdateProcThreadAttribute(list,0,PROC_THREAD_ATTRIBUTE_PSEUDOCONSOLE,pseudo,(IntPtr)IntPtr.Size,IntPtr.Zero,IntPtr.Zero),"UpdateProcThreadAttribute");
                var startup=new STARTUPINFOEX();startup.StartupInfo.cb=Marshal.SizeOf<STARTUPINFOEX>();startup.StartupInfo.dwFlags=0;startup.lpAttributeList=list;
                var command=new StringBuilder(BuildCommandLine(application,arguments));
                Check(CreateProcessW(application,command,IntPtr.Zero,IntPtr.Zero,false,EXTENDED_STARTUPINFO_PRESENT,IntPtr.Zero,currentDirectory,ref startup,out pi),"CreateProcessW");Check(CloseHandle(inputRead),"CloseHandle(inputRead)");inputRead=IntPtr.Zero;Check(CloseHandle(outputWrite),"CloseHandle(outputWrite)");outputWrite=IntPtr.Zero;Check(CloseHandle(pi.hThread),"CloseHandle(thread)");pi.hThread=IntPtr.Zero;
                var safeOutput=new SafeFileHandle(outputRead,false);outputStream=new FileStream(safeOutput,FileAccess.Read,4096,false);reader=new StreamReader(outputStream,new UTF8Encoding(false,false),true,4096,true);var readTask=reader.ReadToEndAsync();
                uint wait=WaitForSingleObject(pi.hProcess,timeoutMilliseconds);if(wait==WAIT_TIMEOUT){Check(TerminateProcess(pi.hProcess,1460),"TerminateProcess(ConPTY timeout)");WaitForSingleObject(pi.hProcess,5000);throw new TimeoutException("ConPTY child timed out.");}if(wait!=WAIT_OBJECT_0)throw new Win32Exception(Marshal.GetLastWin32Error(),"WaitForSingleObject");uint exitCode;Check(GetExitCodeProcess(pi.hProcess,out exitCode),"GetExitCodeProcess");ClosePseudoConsole(pseudo);pseudo=IntPtr.Zero;if(!readTask.Wait(5000))throw new TimeoutException("ConPTY output did not close after the child exited.");string output=readTask.GetAwaiter().GetResult();return new ConPtyResult{ExitCode=unchecked((int)exitCode),Output=output};
            }finally{
                if(reader!=null)reader.Dispose();if(outputStream!=null)outputStream.Dispose();if(pi.hThread!=IntPtr.Zero)CloseHandle(pi.hThread);if(pi.hProcess!=IntPtr.Zero)CloseHandle(pi.hProcess);if(list!=IntPtr.Zero){DeleteProcThreadAttributeList(list);Marshal.FreeHGlobal(list);}if(pseudo!=IntPtr.Zero)ClosePseudoConsole(pseudo);foreach(IntPtr handle in new[]{inputRead,inputWrite,outputRead,outputWrite})if(handle!=IntPtr.Zero)CloseHandle(handle);
            }
        }
    }
}
