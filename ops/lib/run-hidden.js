// run-hidden.js - Run a command without a window and return its exit code (for Task Scheduler).
//   wscript.exe //B //Nologo run-hidden.js <full path of exe> <args...>
//
// Why not the alternatives (tested 2026-12-27):
//   * bare "pwsh.exe"      : Task Scheduler does not search the user PATH -> 0x80070002
//   * conhost --headless   : always returns 0, so a failed job looks successful
// Exit code 2 means that this launcher could not start the command.
// The time limit of a task stops only wscript.exe, not the command (tested 2026-12-27):
// a long command must end itself, like -MaxHours in ops/Backup-HomelabVm.ps1.
// Keep this file ASCII only: WSH reads it in the system code page (CP932), not in UTF-8.
try {
    var parts = [];
    for (var i = 0; i < WScript.Arguments.length; i++) {
        var a = WScript.Arguments(i);
        parts.push(/\s/.test(a) ? '"' + a + '"' : a);
    }
    WScript.Quit(new ActiveXObject("WScript.Shell").Run(parts.join(" "), 0, true));
} catch (e) {
    WScript.Quit(2);
}
