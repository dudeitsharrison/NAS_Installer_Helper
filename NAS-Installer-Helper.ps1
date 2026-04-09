#Requires -Version 5.1
<#
===============================================================================
 NAS Installer Helper
===============================================================================

WHAT THIS IS
  A small tool that helps installers like the ones from game publishers
  actually work when you want to install to a NAS (a mapped network drive).

  Normally, these installers crash with "invalid drive" the moment you
  point them at a drive letter like O: or Z: that goes to your NAS. This
  tool fixes that, temporarily, so the install can finish. After the
  install is done, it cleans up after itself.

WHY IT BREAKS WITHOUT THIS
  When a game installer runs, part of it runs in a special Windows account
  called SYSTEM. SYSTEM is kind of like a separate user that doesn't share
  your mapped network drives. So even though YOU can see your NAS as drive
  O:, SYSTEM cannot, and the install fails.

  Steam doesn't have this problem because it installs as you, not as
  SYSTEM. Many publisher-style installers do have this issue.

WHAT IT DOES (in plain words)
  1. You pick your NAS drive from a dropdown. The dropdown only shows
     drives you already have mapped in Explorer.
  2. You type in your NAS username and password.
  3. You click "Connect" and the tool temporarily teaches SYSTEM about your
     drive. This lasts until you click Cleanup or close the window.
  4. You click "Launch Installer", pick the installer .exe, and run it
     normally. Point it at your NAS drive as the install location.
  5. When the install is done, you click "Cleanup". SYSTEM forgets the
     drive again. Your normal view of the drive in Explorer is unchanged
     the whole time.

WHAT IT DOES NOT DO
  - It does not touch any game files, installers, or running programs.
  - It does not modify how you see your drive in Explorer.
  - It does not save your password anywhere.
  - It does not contact any server, website, or API.
  - It does not download or install anything on its own.

HONEST NOTES
  - This tool is plain PowerShell text. You can open it in Notepad and
    read every line. Nothing is compiled or hidden.
  - It needs admin (UAC) rights because creating the SYSTEM mapping
    requires them. That's why it prompts. If you don't trust the source,
    read the code before approving.
  - It is NOT affiliated with or endorsed by any game publisher. If you
    install a game to a NAS and later have issues, the publisher's support
    may not help you. "Install to a NAS" is generally an unsupported
    configuration.
  - Running a game from a NAS can be slow, especially over Wi-Fi or a
    slow network. This tool only helps with INSTALLING. It does not make
    the game run any faster than your NAS and network can deliver.

HOW TO USE
  1. Make sure your NAS drive is already mapped in Explorer first
     (This PC -> Map network drive). This tool only teaches SYSTEM about
     drives that already exist in your user session. It cannot create a
     new mapping from scratch.
  2. Double-click NAS-Installer-Helper.cmd.
  3. Approve the UAC prompt.
  4. Pick your drive from the dropdown, then fill in your NAS username
     and password.
  5. Click "1. Connect drive for SYSTEM" FIRST, BEFORE you browse for
     your installer. This is important if the installer .exe is sitting
     on your NAS drive - until you click Connect, the Browse window
     cannot see that drive at all.
  6. Click "Browse..." and pick the installer .exe.
     NOTE: once you have clicked Connect, your NAS drive may still show
     as "Disconnected" in the Browse window, or may not appear in the
     sidebar at all. That is normal and expected - the Browse dialog
     is showing the admin view, which is different from what you see in
     Explorer. You can still pick your file one of three ways:
       a) Click "Network" in the Browse sidebar and navigate to your NAS
          by its name or IP.
       b) Type the full path into the "File name" box (for example
          O:\Games\MyInstaller.exe) and press Enter.
       c) Copy-paste the full path into the "File name" box.
     The tool translates the path behind the scenes, so it works either
     way.
  7. Click "2. Launch Installer". The game/app's own installer wizard
     will open - use it normally and point it at a folder on your NAS
     drive.
  8. When the install is done, click "3. Disconnect && Cleanup".

QUICK RULE IF YOU ARE IN A HURRY
  Connect first. Then browse. Then launch. Then cleanup. That order
  always works, whether your installer lives on your NAS, your C: drive,
  or anywhere else.

IF SOMETHING GOES WRONG
  An error log is written to:
    %TEMP%\NAS-Installer-Helper.error.log
  Open that file and share its contents when asking for help.
#>

# ============================================================================
# Pre-elevation discovery
# ============================================================================
# The elevated token can't see user-session network drives, so we capture the
# full set of mapped drives (and this script's directory) before elevating,
# and hand them off via a small JSON file in %TEMP%.

$DiscoveryFile   = Join-Path $env:TEMP 'nasinstallerhelper_discovery.json'
$ElevatedScript  = Join-Path $env:TEMP 'NAS-Installer-Helper.elevated.ps1'

function Get-UserNetworkDrives {
    # Returns an array of [pscustomobject]@{ Letter='X:'; UNC='\\server\share'; User='optional' }
    $results = @()
    $seen = @{}

    try {
        $mappings = Get-SmbMapping -ErrorAction Stop
        foreach ($m in $mappings) {
            if ($m.LocalPath -and $m.LocalPath -match '^[A-Za-z]:$') {
                $letter = $m.LocalPath.ToUpper()
                if (-not $seen.ContainsKey($letter)) {
                    $seen[$letter] = $true
                    $results += [pscustomobject]@{
                        Letter = $letter
                        UNC    = $m.RemotePath
                        User   = if ($m.UserName) { $m.UserName } else { '' }
                    }
                }
            }
        }
    } catch { }

    # WMI fallback for anything Get-SmbMapping missed
    try {
        $wmi = Get-CimInstance -ClassName Win32_NetworkConnection -ErrorAction Stop
        foreach ($w in $wmi) {
            if ($w.LocalName -and $w.LocalName -match '^[A-Za-z]:$') {
                $letter = $w.LocalName.ToUpper()
                if (-not $seen.ContainsKey($letter)) {
                    $seen[$letter] = $true
                    $results += [pscustomobject]@{
                        Letter = $letter
                        UNC    = $w.RemoteName
                        User   = ''  # Win32_NetworkConnection reports the Windows user, not the SMB user
                    }
                }
            }
        }
    } catch { }

    return ,$results
}

# ============================================================================
# Self-elevation
# ============================================================================
$currentPrincipal = New-Object Security.Principal.WindowsPrincipal(
    [Security.Principal.WindowsIdentity]::GetCurrent())
$isAdmin = $currentPrincipal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)

if (-not $isAdmin) {
    # Enumerate drives NOW, before we lose the user token
    $drives = Get-UserNetworkDrives
    $discovery = [pscustomobject]@{
        OriginalDir = Split-Path -Parent $PSCommandPath
        Drives      = $drives
    }

    try {
        $discovery | ConvertTo-Json -Depth 4 | Set-Content -Path $DiscoveryFile -Encoding UTF8 -ErrorAction Stop
    } catch {
        Write-Host "Failed to write discovery file at $DiscoveryFile : $($_.Exception.Message)"
        Start-Sleep -Seconds 5
        exit 1
    }

    # Copy this script to %TEMP% so the elevated token can actually load it.
    # (If we relaunched with -File pointing at a network drive the elevated
    # session can't see, it would die instantly before any code ran.)
    try {
        Copy-Item -Path $PSCommandPath -Destination $ElevatedScript -Force -ErrorAction Stop
    } catch {
        Write-Host "Failed to stage elevated copy of script to $ElevatedScript : $($_.Exception.Message)"
        Start-Sleep -Seconds 5
        exit 1
    }

    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName  = 'powershell.exe'
    $psi.Arguments = "-NoProfile -ExecutionPolicy Bypass -File `"$ElevatedScript`""
    $psi.Verb      = 'runas'
    try {
        [System.Diagnostics.Process]::Start($psi) | Out-Null
    } catch {
        Write-Host "UAC elevation was cancelled or failed: $($_.Exception.Message)"
        Start-Sleep -Seconds 5
    }
    exit
}

# ============================================================================
# We are now elevated
# ============================================================================

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

# Global error trap: logs to the original script directory (via discovery
# file) or %TEMP% if that's not available, and pops a MessageBox so the
# window doesn't vanish silently on any unhandled exception.
$ErrorLogPath = Join-Path $env:TEMP 'NAS-Installer-Helper.error.log'
trap {
    $msg = @"
$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss') UNHANDLED EXCEPTION
$($_.Exception.GetType().FullName): $($_.Exception.Message)
At: $($_.InvocationInfo.PositionMessage)
StackTrace:
$($_.ScriptStackTrace)
"@
    try { Add-Content -Path $ErrorLogPath -Value $msg -ErrorAction SilentlyContinue } catch { }
    try {
        [System.Windows.Forms.MessageBox]::Show(
            "NAS Installer Helper crashed:`n`n$($_.Exception.Message)`n`nFull log: $ErrorLogPath",
            "NAS Installer Helper - Error", 'OK', 'Error') | Out-Null
    } catch { }
    exit 1
}

# ---------- Load discovery payload from user context ----------
$OriginalDir = ''
$UserDrives  = @()
if (Test-Path $DiscoveryFile) {
    try {
        $raw = Get-Content -Path $DiscoveryFile -Raw -ErrorAction Stop
        $parsed = $raw | ConvertFrom-Json -ErrorAction Stop
        if ($parsed.OriginalDir) { $OriginalDir = [string]$parsed.OriginalDir }
        if ($parsed.Drives) {
            foreach ($d in $parsed.Drives) {
                $UserDrives += [pscustomobject]@{
                    Letter = [string]$d.Letter
                    UNC    = [string]$d.UNC
                    User   = [string]$d.User
                }
            }
        }
    } catch { }
    Remove-Item $DiscoveryFile -ErrorAction SilentlyContinue
}

# ---------- Config persistence (%APPDATA%\NAS-Installer-Helper\config.json) ----------
function Get-ConfigPath {
    return (Join-Path $env:APPDATA 'NAS-Installer-Helper\config.json')
}

function Load-Config {
    $path = Get-ConfigPath
    $empty = [ordered]@{
        TargetDrive   = ''
        UNC           = ''
        Username      = ''
        InstallerPath = ''
    }
    if (-not (Test-Path $path)) { return $empty }
    try {
        $raw = Get-Content -Path $path -Raw -ErrorAction Stop
        $parsed = $raw | ConvertFrom-Json -ErrorAction Stop
        foreach ($k in @('TargetDrive','UNC','Username','InstallerPath')) {
            if ($parsed.PSObject.Properties.Name -contains $k -and $parsed.$k) {
                $empty[$k] = [string]$parsed.$k
            }
        }
        return $empty
    } catch {
        return $empty
    }
}

function Save-Config {
    param([hashtable] $Config)
    $path = Get-ConfigPath
    $dir  = Split-Path -Parent $path
    if (-not (Test-Path $dir)) {
        try { New-Item -ItemType Directory -Path $dir -Force -ErrorAction Stop | Out-Null }
        catch { return }
    }
    # Hard rule: never persist a password. Strip any password-looking key.
    $safe = [ordered]@{
        TargetDrive   = [string]$Config['TargetDrive']
        UNC           = [string]$Config['UNC']
        Username      = [string]$Config['Username']
        InstallerPath = [string]$Config['InstallerPath']
    }
    try {
        $safe | ConvertTo-Json -Depth 4 | Set-Content -Path $path -Encoding UTF8 -ErrorAction Stop
    } catch { }
}

$SavedConfig = Load-Config

# ---------- Constants ----------
$VerifyFile      = 'C:\Windows\Temp\nasinstallerhelper_check.txt'
$TaskNameConnect = 'NASInstallerHelper_Connect'
$TaskNameDelete  = 'NASInstallerHelper_Disconnect'
$TaskNameVerify  = 'NASInstallerHelper_Verify'

# ---------- Core helpers ----------

function Invoke-SystemTaskOnce {
    param(
        [Parameter(Mandatory)] [string] $TaskName,
        [Parameter(Mandatory)] [string] $CmdArgument,
        [int] $TimeoutSec = 30
    )
    Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false -ErrorAction SilentlyContinue

    $action    = New-ScheduledTaskAction -Execute 'cmd.exe' -Argument $CmdArgument
    $principal = New-ScheduledTaskPrincipal -UserId 'NT AUTHORITY\SYSTEM' -LogonType ServiceAccount -RunLevel Highest
    $settings  = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit ([TimeSpan]::FromMinutes(2))

    Register-ScheduledTask -TaskName $TaskName -Action $action -Principal $principal -Settings $settings -Force | Out-Null
    Start-ScheduledTask -TaskName $TaskName

    $deadline = (Get-Date).AddSeconds($TimeoutSec)
    do {
        Start-Sleep -Milliseconds 300
        $info = Get-ScheduledTaskInfo -TaskName $TaskName -ErrorAction SilentlyContinue
        $task = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
        if ($null -eq $task) { break }
        $state = $task.State
    } while ($state -eq 'Running' -and (Get-Date) -lt $deadline)

    $lastResult = if ($info) { $info.LastTaskResult } else { -1 }
    Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false -ErrorAction SilentlyContinue
    return $lastResult
}

function Invoke-SystemNetUse {
    param(
        [Parameter(Mandatory)] [string] $DriveLetter,
        [Parameter(Mandatory)] [string] $UNC,
        [Parameter(Mandatory)] [string] $User,
        [Parameter(Mandatory)] [string] $Password
    )
    $arg = "/c net use $DriveLetter `"$UNC`" `"$Password`" /user:`"$User`" /persistent:no"
    return Invoke-SystemTaskOnce -TaskName $TaskNameConnect -CmdArgument $arg
}

function Invoke-SystemNetUseDelete {
    param([Parameter(Mandatory)] [string] $DriveLetter)
    $arg = "/c net use $DriveLetter /delete /y"
    return Invoke-SystemTaskOnce -TaskName $TaskNameDelete -CmdArgument $arg
}

function Test-SystemMapping {
    Remove-Item $VerifyFile -ErrorAction SilentlyContinue
    $arg = "/c net use > `"$VerifyFile`" 2>&1"
    [void](Invoke-SystemTaskOnce -TaskName $TaskNameVerify -CmdArgument $arg)
    if (-not (Test-Path $VerifyFile)) { return $null }
    return (Get-Content $VerifyFile -Raw -ErrorAction SilentlyContinue)
}

function Find-SystemDriveInOutput {
    param(
        [string] $NetUseOutput,
        [Parameter(Mandatory)] [string] $DriveLetter
    )
    if (-not $NetUseOutput) { return $null }
    $escaped = [regex]::Escape($DriveLetter)
    foreach ($line in $NetUseOutput -split "`r?`n") {
        if ($line -match ('^\s*(OK|Disconnected)\s+' + $escaped + '\s+(\S+)')) {
            return [pscustomobject]@{ State = $Matches[1]; Remote = $Matches[2] }
        }
    }
    return $null
}

function ConvertTo-UncPath {
    param([string] $DriveLetterPath, [string] $UncRoot)
    if (-not $DriveLetterPath) { return '' }
    if (-not $UncRoot) { return $DriveLetterPath }
    if ($DriveLetterPath -match '^[A-Za-z]:(.*)$') {
        $sub  = $Matches[1].TrimStart('\','/')
        $root = $UncRoot.TrimEnd('\','/')
        if ($sub) { return "$root\$sub" } else { return $root }
    }
    return $DriveLetterPath
}

function Test-FileExists {
    param([string] $Path)
    if ([string]::IsNullOrWhiteSpace($Path)) { return $false }
    try { return [System.IO.File]::Exists($Path) } catch { return $false }
}

function Resolve-PathForElevated {
    # If the given path is on a network-drive letter the elevated session
    # can't see, translate it to a UNC path using the known user mappings.
    # Local paths (C:, D:) and existing UNC paths pass through unchanged.
    param([string] $Path)
    if ([string]::IsNullOrWhiteSpace($Path)) { return $Path }
    if ($Path.StartsWith('\\')) { return $Path }
    if ($Path -match '^([A-Za-z]):') {
        $letter = ($Matches[1] + ':').ToUpper()
        $match = $UserDrives | Where-Object { $_.Letter -eq $letter } | Select-Object -First 1
        if ($match) {
            return (ConvertTo-UncPath -DriveLetterPath $Path -UncRoot $match.UNC)
        }
    }
    return $Path
}

# ============================================================================
# GUI
# ============================================================================

$form                 = New-Object System.Windows.Forms.Form
$form.Text            = 'NAS Installer Helper'
$form.Size            = New-Object System.Drawing.Size(660, 720)
$form.StartPosition   = 'CenterScreen'
$form.FormBorderStyle = 'FixedSingle'
$form.MaximizeBox     = $false
$form.Font            = New-Object System.Drawing.Font('Segoe UI', 9)

# --- Title ---
$titleLabel = New-Object System.Windows.Forms.Label
$titleLabel.Text = 'NAS Installer Helper'
$titleLabel.Font = New-Object System.Drawing.Font('Segoe UI', 14, [System.Drawing.FontStyle]::Bold)
$titleLabel.Location = New-Object System.Drawing.Point(15, 10)
$titleLabel.Size     = New-Object System.Drawing.Size(620, 28)
$form.Controls.Add($titleLabel)

$subtitleLabel = New-Object System.Windows.Forms.Label
$subtitleLabel.Text = 'Lets game/app installers install to your NAS (mapped network drive).'
$subtitleLabel.Location = New-Object System.Drawing.Point(15, 40)
$subtitleLabel.Size     = New-Object System.Drawing.Size(620, 18)
$subtitleLabel.ForeColor = [System.Drawing.Color]::DimGray
$form.Controls.Add($subtitleLabel)

# --- Drive group ---
$driveGroup = New-Object System.Windows.Forms.GroupBox
$driveGroup.Text = '1. Target drive'
$driveGroup.Location = New-Object System.Drawing.Point(15, 65)
$driveGroup.Size     = New-Object System.Drawing.Size(620, 75)
$form.Controls.Add($driveGroup)

$lblDrive = New-Object System.Windows.Forms.Label
$lblDrive.Text = 'Mapped drive:'
$lblDrive.Location = New-Object System.Drawing.Point(15, 30)
$lblDrive.Size = New-Object System.Drawing.Size(100, 20)
$driveGroup.Controls.Add($lblDrive)

$cmbDrive = New-Object System.Windows.Forms.ComboBox
$cmbDrive.Location = New-Object System.Drawing.Point(120, 27)
$cmbDrive.Size     = New-Object System.Drawing.Size(400, 24)
$cmbDrive.DropDownStyle = [System.Windows.Forms.ComboBoxStyle]::DropDownList
$driveGroup.Controls.Add($cmbDrive)

$btnRefreshDrives = New-Object System.Windows.Forms.Button
$btnRefreshDrives.Text = 'Refresh'
$btnRefreshDrives.Location = New-Object System.Drawing.Point(530, 26)
$btnRefreshDrives.Size = New-Object System.Drawing.Size(75, 26)
$driveGroup.Controls.Add($btnRefreshDrives)

# --- Credentials group ---
$credGroup = New-Object System.Windows.Forms.GroupBox
$credGroup.Text = '2. NAS credentials'
$credGroup.Location = New-Object System.Drawing.Point(15, 150)
$credGroup.Size     = New-Object System.Drawing.Size(620, 130)
$form.Controls.Add($credGroup)

$lblUnc = New-Object System.Windows.Forms.Label
$lblUnc.Text = 'UNC path:'
$lblUnc.Location = New-Object System.Drawing.Point(15, 28)
$lblUnc.Size = New-Object System.Drawing.Size(100, 20)
$credGroup.Controls.Add($lblUnc)

$txtUnc = New-Object System.Windows.Forms.TextBox
$txtUnc.Location = New-Object System.Drawing.Point(120, 25)
$txtUnc.Size     = New-Object System.Drawing.Size(485, 22)
$credGroup.Controls.Add($txtUnc)

$lblUser = New-Object System.Windows.Forms.Label
$lblUser.Text = 'Username:'
$lblUser.Location = New-Object System.Drawing.Point(15, 58)
$lblUser.Size = New-Object System.Drawing.Size(100, 20)
$credGroup.Controls.Add($lblUser)

$txtUser = New-Object System.Windows.Forms.TextBox
$txtUser.Location = New-Object System.Drawing.Point(120, 55)
$txtUser.Size     = New-Object System.Drawing.Size(485, 22)
$credGroup.Controls.Add($txtUser)

$lblPass = New-Object System.Windows.Forms.Label
$lblPass.Text = 'Password:'
$lblPass.Location = New-Object System.Drawing.Point(15, 88)
$lblPass.Size = New-Object System.Drawing.Size(100, 20)
$credGroup.Controls.Add($lblPass)

$txtPass = New-Object System.Windows.Forms.TextBox
$txtPass.Location     = New-Object System.Drawing.Point(120, 85)
$txtPass.Size         = New-Object System.Drawing.Size(485, 22)
$txtPass.UseSystemPasswordChar = $true
$credGroup.Controls.Add($txtPass)

# --- Installer group ---
$instGroup = New-Object System.Windows.Forms.GroupBox
$instGroup.Text = '3. Installer'
$instGroup.Location = New-Object System.Drawing.Point(15, 290)
$instGroup.Size     = New-Object System.Drawing.Size(620, 75)
$form.Controls.Add($instGroup)

$lblInst = New-Object System.Windows.Forms.Label
$lblInst.Text = 'Installer .exe:'
$lblInst.Location = New-Object System.Drawing.Point(15, 30)
$lblInst.Size = New-Object System.Drawing.Size(100, 20)
$instGroup.Controls.Add($lblInst)

$txtInstaller = New-Object System.Windows.Forms.TextBox
$txtInstaller.Location = New-Object System.Drawing.Point(120, 27)
$txtInstaller.Size     = New-Object System.Drawing.Size(400, 22)
$instGroup.Controls.Add($txtInstaller)

$btnBrowse = New-Object System.Windows.Forms.Button
$btnBrowse.Text = 'Browse...'
$btnBrowse.Location = New-Object System.Drawing.Point(530, 26)
$btnBrowse.Size = New-Object System.Drawing.Size(75, 26)
$instGroup.Controls.Add($btnBrowse)

# --- Action buttons ---
$btnConnect = New-Object System.Windows.Forms.Button
$btnConnect.Text = '1. Connect drive for SYSTEM'
$btnConnect.Location = New-Object System.Drawing.Point(15, 380)
$btnConnect.Size     = New-Object System.Drawing.Size(200, 36)
$form.Controls.Add($btnConnect)

$btnLaunch = New-Object System.Windows.Forms.Button
$btnLaunch.Text = '2. Launch installer'
$btnLaunch.Location = New-Object System.Drawing.Point(222, 380)
$btnLaunch.Size     = New-Object System.Drawing.Size(200, 36)
$btnLaunch.Enabled  = $false
$form.Controls.Add($btnLaunch)

$btnCleanup = New-Object System.Windows.Forms.Button
$btnCleanup.Text = '3. Disconnect && cleanup'
$btnCleanup.Location = New-Object System.Drawing.Point(429, 380)
$btnCleanup.Size     = New-Object System.Drawing.Size(206, 36)
$btnCleanup.Enabled  = $false
$form.Controls.Add($btnCleanup)

# --- Log panel ---
$lblLog = New-Object System.Windows.Forms.Label
$lblLog.Text = 'Log:'
$lblLog.Location = New-Object System.Drawing.Point(15, 425)
$lblLog.Size = New-Object System.Drawing.Size(100, 18)
$form.Controls.Add($lblLog)

$txtLog = New-Object System.Windows.Forms.TextBox
$txtLog.Multiline = $true
$txtLog.ScrollBars = 'Vertical'
$txtLog.ReadOnly = $true
$txtLog.Location = New-Object System.Drawing.Point(15, 445)
$txtLog.Size     = New-Object System.Drawing.Size(620, 195)
$txtLog.Font = New-Object System.Drawing.Font('Consolas', 9)
$txtLog.BackColor = [System.Drawing.Color]::Black
$txtLog.ForeColor = [System.Drawing.Color]::LightGreen
$form.Controls.Add($txtLog)

# --- Footer link: open config folder ---
$lnkConfig = New-Object System.Windows.Forms.LinkLabel
$lnkConfig.Text = "Open config folder"
$lnkConfig.Location = New-Object System.Drawing.Point(15, 645)
$lnkConfig.Size = New-Object System.Drawing.Size(200, 20)
$form.Controls.Add($lnkConfig)

$lblStatus = New-Object System.Windows.Forms.Label
$lblStatus.Location = New-Object System.Drawing.Point(220, 645)
$lblStatus.Size = New-Object System.Drawing.Size(415, 20)
$lblStatus.ForeColor = [System.Drawing.Color]::DimGray
$lblStatus.TextAlign = [System.Drawing.ContentAlignment]::MiddleRight
$form.Controls.Add($lblStatus)

# ============================================================================
# State
# ============================================================================
$script:SystemConnected = $false
$script:TargetDrive     = ''

function Write-Log {
    param([string] $Message, [string] $Level = 'INFO')
    $ts = (Get-Date).ToString('HH:mm:ss')
    $line = "[$ts] [$Level] $Message"
    $txtLog.AppendText($line + "`r`n")
    $txtLog.SelectionStart = $txtLog.Text.Length
    $txtLog.ScrollToCaret()
    [System.Windows.Forms.Application]::DoEvents()
}

function Update-WindowTitle {
    if ($script:TargetDrive) {
        $form.Text = "NAS Installer Helper - mapping $($script:TargetDrive) for SYSTEM"
    } else {
        $form.Text = 'NAS Installer Helper'
    }
}

function Populate-DriveDropdown {
    param([object[]] $Drives)
    $cmbDrive.Items.Clear()
    if (-not $Drives -or $Drives.Count -eq 0) {
        $cmbDrive.Items.Add('(no network drives detected)') | Out-Null
        $cmbDrive.SelectedIndex = 0
        $cmbDrive.Enabled = $false
        $btnConnect.Enabled = $false
        Write-Log 'No mapped network drives found on this PC. Open Explorer, go to This PC -> Map network drive, set one up, then click Refresh here.' 'WARN'
        return
    }
    $cmbDrive.Enabled = $true
    foreach ($d in $Drives) {
        $cmbDrive.Items.Add(("{0}  -  {1}" -f $d.Letter, $d.UNC)) | Out-Null
    }

    # Prefer the saved drive from config, else first available
    $preselect = 0
    if ($SavedConfig['TargetDrive']) {
        for ($i = 0; $i -lt $Drives.Count; $i++) {
            if ($Drives[$i].Letter -eq $SavedConfig['TargetDrive']) {
                $preselect = $i; break
            }
        }
    }
    $cmbDrive.SelectedIndex = $preselect
    $btnConnect.Enabled = $true
}

function On-DriveSelected {
    $idx = $cmbDrive.SelectedIndex
    if ($idx -lt 0 -or -not $UserDrives -or $idx -ge $UserDrives.Count) { return }
    $d = $UserDrives[$idx]
    $script:TargetDrive = $d.Letter
    # Only overwrite UNC if the current field is empty or clearly stale
    if (-not $txtUnc.Text -or $txtUnc.Text -ne $d.UNC) {
        $txtUnc.Text = $d.UNC
    }
    if (-not $txtUser.Text -and $d.User) {
        $txtUser.Text = $d.User
    }
    Update-WindowTitle
    $lblStatus.Text = "Target drive: $($script:TargetDrive)"
}

$cmbDrive.Add_SelectedIndexChanged({ On-DriveSelected })

# ============================================================================
# Button handlers
# ============================================================================

$btnRefreshDrives.Add_Click({
    Write-Log 'Refreshing the drive list...'
    try {
        $local = Get-UserNetworkDrives
        if ($local -and $local.Count -gt 0) {
            $script:UserDrives = $local
            $UserDrives = $local
        }
    } catch { }
    Populate-DriveDropdown -Drives $UserDrives
    Write-Log ("Done. Found {0} drive(s)." -f $UserDrives.Count)
})

$btnBrowse.Add_Click({
    if (-not $script:SystemConnected) {
        Write-Log 'Heads up: you have not clicked "1. Connect" yet. If your installer is on the NAS drive, the Browse window will not be able to see it.' 'WARN'
        Write-Log 'If your installer is on a local drive (like C: or D:), you can safely browse now.' 'INFO'
    }
    $dlg = New-Object System.Windows.Forms.OpenFileDialog
    $dlg.Filter = 'Installer executables (*.exe;*.msi)|*.exe;*.msi|All files (*.*)|*.*'
    $dlg.Title  = 'Select installer'
    if ($txtInstaller.Text) {
        try {
            $parent = Split-Path -Parent $txtInstaller.Text
            if ($parent -and (Test-Path $parent)) { $dlg.InitialDirectory = $parent }
        } catch { }
    }
    if ($dlg.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) {
        $txtInstaller.Text = $dlg.FileName
        Write-Log "Installer selected: $($dlg.FileName)"
        # Save immediately so a browse + close does not lose the selection
        $current = @{
            TargetDrive   = $script:TargetDrive
            UNC           = $txtUnc.Text
            Username      = $txtUser.Text
            InstallerPath = $txtInstaller.Text
        }
        Save-Config -Config $current
    }
})

$btnConnect.Add_Click({
    if (-not $script:TargetDrive) { Write-Log 'Pick a target drive first.' 'ERROR'; return }
    if (-not $txtUnc.Text)        { Write-Log 'UNC path is empty.' 'ERROR'; return }
    if (-not $txtUser.Text)       { Write-Log 'Username is empty.' 'ERROR'; return }
    if (-not $txtPass.Text)       { Write-Log 'Password is empty.' 'ERROR'; return }

    $installerResolved = Resolve-PathForElevated -Path $txtInstaller.Text
    if ($txtInstaller.Text -and -not (Test-FileExists $installerResolved)) {
        Write-Log "Installer not found at: $($txtInstaller.Text) (resolved: $installerResolved)" 'WARN'
        Write-Log 'You can still proceed with Connect; just make sure the path is correct before Launch.' 'INFO'
    }

    Write-Log "Asking Windows to let SYSTEM see $($script:TargetDrive) ($($txtUnc.Text))..."
    $btnConnect.Enabled = $false
    try {
        $rc = Invoke-SystemNetUse -DriveLetter $script:TargetDrive -UNC $txtUnc.Text -User $txtUser.Text -Password $txtPass.Text
        Write-Log 'Connect step finished. Checking if it worked...'
        Start-Sleep -Milliseconds 500

        $out = Test-SystemMapping
        $hit = Find-SystemDriveInOutput -NetUseOutput $out -DriveLetter $script:TargetDrive
        if ($hit -and $hit.State -eq 'OK') {
            Write-Log "Success. $($script:TargetDrive) is now visible to SYSTEM ($($hit.Remote)). You can launch the installer." 'OK'
            $script:SystemConnected = $true
            $btnLaunch.Enabled  = $true
            $btnCleanup.Enabled = $true
            $lblStatus.Text = "$($script:TargetDrive) connected for SYSTEM -> $($hit.Remote)"
            # Save the settings that worked (never the password)
            $current = @{
                TargetDrive   = $script:TargetDrive
                UNC           = $txtUnc.Text
                Username      = $txtUser.Text
                InstallerPath = $txtInstaller.Text
            }
            Save-Config -Config $current
            Write-Log ("Your drive, username, and installer path were saved to {0} (password was NOT saved)." -f (Get-ConfigPath))
        } else {
            Write-Log "Could not confirm that $($script:TargetDrive) is visible to SYSTEM. Common reasons:" 'ERROR'
            Write-Log '  - Wrong username or password for the NAS.' 'ERROR'
            Write-Log '  - Different username/password than what your user session uses (Windows does not allow this - use the same credentials).' 'ERROR'
            Write-Log '  - Username needs a prefix like WORKGROUP\your_user or your_user@domain.' 'ERROR'
            Write-Log '  - Wrong UNC path, or the NAS is not reachable right now.' 'ERROR'
            Write-Log "If nothing works, a workaround is to install to a local drive (like C:), then create a link to your NAS with: mklink /D C:\YourFolder $($script:TargetDrive)\YourFolder" 'INFO'
        }
    } catch {
        Write-Log ("Exception: " + $_.Exception.Message) 'ERROR'
    } finally {
        $btnConnect.Enabled = $true
    }
})

$btnLaunch.Add_Click({
    $installerResolved = Resolve-PathForElevated -Path $txtInstaller.Text
    if (-not (Test-FileExists $installerResolved)) {
        Write-Log "Installer not found at: $($txtInstaller.Text) (resolved: $installerResolved)" 'ERROR'; return
    }
    Write-Log "Starting the installer: $installerResolved"
    Write-Log "Tip: in the installer's own window, set the install folder to a path on $($script:TargetDrive)." 'INFO'
    try {
        $p = Start-Process -FilePath $installerResolved -PassThru
        Write-Log "Installer is running. Waiting for it to finish..."
        $btnLaunch.Enabled = $false
        $p.WaitForExit()
        Write-Log "Installer finished (exit code $($p.ExitCode))."
        if ($p.ExitCode -eq 0) {
            Write-Log 'Looks successful. When you are done, click step 3 (Disconnect & Cleanup).' 'OK'
        } else {
            Write-Log 'The installer did not finish cleanly. If it said "invalid drive" again,' 'ERROR'
            Write-Log 'this particular installer may refuse network drives entirely. Workaround:' 'ERROR'
            Write-Log "  install to a local drive (like C:), then link to your NAS with: mklink /D LocalFolder $($script:TargetDrive)\YourFolder" 'ERROR'
        }
    } catch {
        Write-Log ("Exception: " + $_.Exception.Message) 'ERROR'
    } finally {
        $btnLaunch.Enabled = $true
    }
})

$btnCleanup.Add_Click({
    if (-not $script:TargetDrive) { Write-Log 'No drive selected.' 'WARN'; return }
    Write-Log "Removing the temporary SYSTEM view of $($script:TargetDrive)..."
    try {
        $rc = Invoke-SystemNetUseDelete -DriveLetter $script:TargetDrive
        Write-Log 'Cleanup step finished. Double-checking...'
        foreach ($t in @($TaskNameConnect, $TaskNameDelete, $TaskNameVerify)) {
            Unregister-ScheduledTask -TaskName $t -Confirm:$false -ErrorAction SilentlyContinue
        }
        Remove-Item $VerifyFile -ErrorAction SilentlyContinue
        Start-Sleep -Milliseconds 500

        $out = Test-SystemMapping
        $hit = Find-SystemDriveInOutput -NetUseOutput $out -DriveLetter $script:TargetDrive
        if ($hit) {
            Write-Log "Warning: $($script:TargetDrive) still looks visible to SYSTEM. You can try Cleanup again, or just close this window." 'WARN'
        } else {
            Write-Log "All cleaned up. SYSTEM no longer sees $($script:TargetDrive). Your normal view of the drive in Explorer was never changed." 'OK'
            $script:SystemConnected = $false
            $btnLaunch.Enabled  = $false
            $btnCleanup.Enabled = $false
            $lblStatus.Text = "$($script:TargetDrive) disconnected"
        }
    } catch {
        Write-Log ("Exception: " + $_.Exception.Message) 'ERROR'
    }
})

$lnkConfig.Add_LinkClicked({
    $dir = Split-Path -Parent (Get-ConfigPath)
    if (-not (Test-Path $dir)) {
        try { New-Item -ItemType Directory -Path $dir -Force | Out-Null } catch { }
    }
    try { Start-Process -FilePath 'explorer.exe' -ArgumentList $dir } catch { }
})

$form.Add_FormClosing({
    if ($script:SystemConnected -and $script:TargetDrive) {
        Write-Log "Form closing: tearing down SYSTEM $($script:TargetDrive) mapping..."
        try {
            [void](Invoke-SystemNetUseDelete -DriveLetter $script:TargetDrive)
            foreach ($t in @($TaskNameConnect, $TaskNameDelete, $TaskNameVerify)) {
                Unregister-ScheduledTask -TaskName $t -Confirm:$false -ErrorAction SilentlyContinue
            }
            Remove-Item $VerifyFile -ErrorAction SilentlyContinue
        } catch { }
    }
    # Best-effort cleanup of the staged elevated script copy
    try {
        $staged = Join-Path $env:TEMP 'NAS-Installer-Helper.elevated.ps1'
        if (Test-Path $staged) { Remove-Item $staged -ErrorAction SilentlyContinue }
    } catch { }
})

# ============================================================================
# Initial paint
# ============================================================================
Write-Log 'NAS Installer Helper ready (running as admin).'
if ($OriginalDir) { Write-Log "Started from: $OriginalDir" }
Write-Log ("Found {0} mapped network drive(s) on this PC." -f $UserDrives.Count)
Write-Log ''
Write-Log 'TIP: click "1. Connect" BEFORE clicking "Browse..." for your installer.' 'INFO'
Write-Log '     If your installer is on the NAS drive, Browse cannot see it until Connect is done.' 'INFO'
Write-Log '     After Connect, the drive may still look "Disconnected" in Browse - this is normal.' 'INFO'
Write-Log '     Pick the file anyway (use the Network sidebar, or type the full path). It will work.' 'INFO'
Write-Log ''

Populate-DriveDropdown -Drives $UserDrives

# Pre-fill credentials and installer path from saved config
if ($SavedConfig['UNC'])           { $txtUnc.Text       = $SavedConfig['UNC'] }
if ($SavedConfig['Username'])      { $txtUser.Text      = $SavedConfig['Username'] }
if ($SavedConfig['InstallerPath']) { $txtInstaller.Text = $SavedConfig['InstallerPath'] }

# If no config installer path, try auto-detecting the first .exe in OriginalDir
if (-not $txtInstaller.Text -and $OriginalDir) {
    try {
        $originalDirUnc = $OriginalDir
        # OriginalDir may be on a drive the elevated session can't see;
        # translate it so we can actually list files.
        if ($OriginalDir -match '^([A-Za-z]):') {
            $letter = ($Matches[1] + ':').ToUpper()
            $match = $UserDrives | Where-Object { $_.Letter -eq $letter } | Select-Object -First 1
            if ($match) {
                $originalDirUnc = ConvertTo-UncPath -DriveLetterPath $OriginalDir -UncRoot $match.UNC
            }
        }
        if (Test-Path $originalDirUnc) {
            $exe = Get-ChildItem -Path $originalDirUnc -Filter '*.exe' -File -ErrorAction SilentlyContinue |
                   Where-Object { $_.Name -notlike 'NAS-Installer-Helper*' } |
                   Select-Object -First 1
            if ($exe) {
                # Store back as drive-letter path so the GUI shows it the way the user thinks of it
                $txtInstaller.Text = (Join-Path $OriginalDir $exe.Name)
                Write-Log "Auto-detected installer: $($txtInstaller.Text)"
            }
        }
    } catch { }
}

# Trigger the initial drive-selected handler so UNC prefill runs
if ($cmbDrive.SelectedIndex -ge 0 -and $UserDrives.Count -gt 0) {
    On-DriveSelected
}

Update-WindowTitle
$lblStatus.Text = if ($script:TargetDrive) { "Target drive: $($script:TargetDrive)" } else { '' }

[void]$form.ShowDialog()
