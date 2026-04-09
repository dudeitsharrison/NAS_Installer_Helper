# NAS Installer Helper

A small Windows tool that lets game/app installers install to a NAS (a mapped network drive), even when they normally refuse with an `invalid drive` error.

No dependencies. Plain PowerShell + a one-line batch launcher. Read the source before you run it.

**Download:** [github.com/dudeitsharrison/NAS_Installer_Helper](https://github.com/dudeitsharrison/NAS_Installer_Helper)

---

## The problem

You map your NAS in Explorer as `O:\` (or `Z:\`, or whatever letter). Steam installs games to it fine. But then you try a publisher installer, point it at `O:\Games\SomeGame`, and it crashes:

> Error `0x80070643`: Failed to install MSI package.
> Invalid drive.

You open Explorer and your NAS is right there, working fine. So why does the installer insist the drive doesn't exist?

## The reason

These installers use Windows Installer / MSI under the hood, which runs its work in a special Windows account called **SYSTEM**. SYSTEM is a separate security context from your normal user account, and it has its **own** list of drive letters. When you map a network drive in Explorer, that mapping lives in **your** user session only — SYSTEM has no idea `O:` exists.

Steam doesn't have this problem because Steam writes files as *you*, not as SYSTEM. Most publisher installers do.

There's no way to point MSI at a drive it can't see. The only fix is to temporarily give SYSTEM its own view of the drive for the duration of the install.

## What this tool does

1. Lets you pick one of your existing mapped network drives from a dropdown.
2. Takes your NAS credentials.
3. Uses a Windows Scheduled Task running as `NT AUTHORITY\SYSTEM` to run `net use` in SYSTEM's context — giving SYSTEM a temporary, separate view of the same drive you have mapped.
4. Verifies that SYSTEM can now see the drive.
5. Launches your installer so you can run it and point it at the NAS.
6. When you're done, removes the SYSTEM mapping and cleans up the scheduled tasks. Your normal Explorer view of the drive is never touched.

## What it does **not** do

- It does not touch any game files, installers, or running programs.
- It does not modify your normal drive mapping. Explorer still sees the drive the same way it always did.
- It does not save your password anywhere. The password is held in memory only while the tool is open, and discarded when you close it.
- It does not contact any server, website, or API.
- It does not download or install anything on its own.
- It is not affiliated with, endorsed by, or associated with any game publisher.

## Requirements

- Windows 10 or Windows 11
- PowerShell 5.1 (ships with Windows by default — you don't need to install anything)
- Admin rights (it will prompt you via UAC — that's normal; creating a SYSTEM-context mapping requires it)
- **You must already have your NAS drive mapped in Explorer first** (This PC → Map network drive). This tool teaches SYSTEM about drives you already have. It does not create new mappings from scratch.

## How to use

1. Download `NAS-Installer-Helper.cmd` and `NAS-Installer-Helper.ps1` to the same folder (anywhere on a local drive like your Desktop is fine).
2. Double-click `NAS-Installer-Helper.cmd`.
3. Approve the UAC prompt.
4. Pick your network drive from the dropdown. The UNC path (`\\server\share`) auto-fills.
5. Fill in your NAS username and password.
6. Click **1. Connect drive for SYSTEM** **first**.
7. Click **Browse...** and pick your installer `.exe`.
   - **IMPORTANT:** if your installer is also on the same NAS drive, click Connect *before* you Browse. Until you do, the Browse window cannot see the drive at all.
   - After Connect, your NAS drive may still appear as "Disconnected" in the Browse window. This is normal — the tool translates the path behind the scenes. You can still pick the file by:
     - Clicking **Network** in the Browse sidebar and navigating to the NAS by name/IP.
     - Typing the full path into the **File name** box (e.g. `O:\Games\SomeInstaller.exe`) and pressing Enter.
     - Pasting the full path into the **File name** box.
8. Click **2. Launch Installer**. The installer's own wizard opens — use it normally, point it at a folder on your NAS.
9. When the install is done, click **3. Disconnect & Cleanup**.

You can then close the window. If you forget to click Cleanup, closing the window does it for you.

### Quick rule if you're in a hurry

**Connect → Browse → Launch → Cleanup**, in that order. Always works.

## Honest warnings

- **This is plain PowerShell.** Open `NAS-Installer-Helper.ps1` in Notepad or VS Code and read it top to bottom before you run it. Nothing is compiled or hidden. If anything in there looks weird, don't run it.
- **It needs admin rights.** You cannot create a SYSTEM-context drive mapping without them. If you're not comfortable giving admin rights to a script you haven't read, read it first.
- **Publisher support.** Game/app publishers generally do not support installing to a NAS. If your install works but then the app has issues later, the publisher's support may decline to help until you reinstall locally. That's a policy choice on their end, not a bug in this tool.
- **NAS performance.** This tool only helps with *installing* to the NAS. It does not make the app *run* any faster from the NAS. If your NAS is slow, or you're on Wi-Fi, or the NAS is far away on your network, expect slow load times and patching. Games that stream a lot of small asset files (any modern AAA title) can be especially rough over SMB. Test with something you can afford to uninstall before committing.
- **Not affiliated.** This tool is not affiliated with or endorsed by any game publisher, any NAS vendor, Microsoft, or anyone else.

## What gets saved where

- **Settings** (last used drive, UNC, username, installer path) are saved to `%APPDATA%\NAS-Installer-Helper\config.json` after a successful connect, so you don't have to retype them next run.
- **Password** is never saved. Anywhere. Full stop.
- **Error logs** (if something crashes) go to `%TEMP%\NAS-Installer-Helper.error.log`.

You can open the config folder any time from the **Open config folder** link in the bottom-left of the tool window.

## Troubleshooting

**"No network drives detected"**
→ You don't have any network drives mapped in Explorer yet. Go to This PC → Map network drive, set one up, then click the Refresh button in the tool.

**"Could not confirm that X: is visible to SYSTEM"**
→ Most common causes, in order:
   1. Wrong username or password.
   2. You typed different credentials than what your user session uses for the same NAS — Windows SMB refuses two simultaneous connections to the same server with different credentials. Use the same username/password your Explorer mapping uses.
   3. Username needs a prefix like `WORKGROUP\yourname` or `yourname@domain`.
   4. UNC path is wrong or the NAS is unreachable right now.

**The installer still says "invalid drive" after a successful Connect**
→ Some installers explicitly refuse network-backed install targets, regardless of whether SYSTEM can see the drive. Workaround: install to a local drive (e.g. `C:\Games\SomeGame`), then create a directory symlink to your NAS location:
```
mklink /D C:\Games\SomeGame O:\Games\SomeGame
```
(Run as admin. Replace the letters/paths with your own.)

**The tool window flashes and closes instantly**
→ Check `%TEMP%\NAS-Installer-Helper.error.log` for the exception details. If there's nothing there, the script is dying before the error trap can install — most likely because the elevated process can't read the `.ps1` file. Make sure both files are on a **local** drive (not a network drive) before running.

**I don't see my NAS in the Browse window even after Connect**
→ That's expected. The elevated Browse dialog has its own view of mapped drives, which usually shows network drives as "Disconnected" or doesn't list them at all. You can still pick your file — see step 7 in "How to use" above. The tool translates the path behind the scenes and everything still works.

## How it works under the hood (for the curious)

- **Self-elevation staging.** The script copies itself to `%TEMP%` before elevating, then relaunches the `%TEMP%` copy. This avoids a chicken-and-egg problem where the elevated process would otherwise fail to load its own script file from the very drive we're trying to help.
- **Scheduled task as SYSTEM.** To run `net use` in SYSTEM's context without PsExec, the tool registers a one-shot scheduled task with `UserId = NT AUTHORITY\SYSTEM`, starts it, waits for it to finish, and then unregisters the task. The drive mapping it creates persists in SYSTEM's drive table independently of the task that created it.
- **Verification.** A second one-shot SYSTEM task runs `net use > C:\Windows\Temp\nasinstallerhelper_check.txt` so the elevated GUI can read that file and confirm the mapping actually took.
- **Cleanup.** A third one-shot SYSTEM task runs `net use <drive> /delete /y`. The `FormClosing` handler runs this automatically if you just close the window without clicking the Cleanup button, so you can never accidentally leave a SYSTEM-context NAS mount behind.
- **UNC path translation.** When launching the installer (which lives in the elevated user context, which also can't see the NAS drive), the tool translates drive-letter paths like `O:\Games\setup.exe` to their UNC equivalent `\\server\share\Games\setup.exe` so the elevated process can open the file.

## License

MIT. See [`LICENSE`](./LICENSE).
