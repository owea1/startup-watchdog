#Requires -Version 5.1
<#
.SYNOPSIS
    Shows what starts and runs on this PC, in plain language, and what changed since last time.
.DESCRIPTION
    Reads startup items, services, scheduled tasks and running programs, then
    writes an HTML report and opens it in your browser.

    This script only looks. It never stops, disables, edits or deletes anything
    that belongs to Windows or your programs, and it sends nothing anywhere.
    It writes only to its own folder: %LOCALAPPDATA%\StartupWatchdog
.PARAMETER NoOpen
    Create the report without opening it.
#>
[CmdletBinding()]
param([switch]$NoOpen)

$ReportsToKeep = 30
$DataFolder = Join-Path $env:LOCALAPPDATA 'StartupWatchdog'

if ([Environment]::Is64BitOperatingSystem -and -not [Environment]::Is64BitProcess) {
    Write-Host 'This is the 32-bit PowerShell, which cannot see everything. Please use Run.cmd.' -ForegroundColor Yellow
    exit 1
}

# ---------------------------------------------------------------- helpers

function Test-FileExists([string]$Path) {
    try { return ([IO.Path]::IsPathRooted($Path) -and [IO.File]::Exists($Path)) }
    catch { return $false }
}

# Turns "notepad" or "C:\Tools\app" into a full file path when the file can be found.
function Find-Program([string]$Name) {
    $Name = $Name.Trim().Trim('"')
    if (-not $Name) { return '' }
    foreach ($suffix in @('', '.exe')) {
        if (Test-FileExists ($Name + $suffix)) { return $Name + $suffix }
    }
    if ($Name -notmatch '[\\/:]') {
        foreach ($folder in @("$env:SystemRoot\System32", $env:SystemRoot)) {
            foreach ($suffix in @('', '.exe')) {
                $candidate = "$folder\$Name$suffix"
                if (Test-FileExists $candidate) { return $candidate }
            }
        }
        $found = Get-Command -Name $Name -CommandType Application -ErrorAction SilentlyContinue |
            Select-Object -First 1
        if ($found) { return [string]$found.Path }
    }
    return $Name
}

# Finds the program inside a full command line such as: "C:\App\app.exe" --hidden
function Resolve-CommandPath([string]$Command) {
    if ([string]::IsNullOrWhiteSpace($Command)) { return '' }
    $text = [Environment]::ExpandEnvironmentVariables($Command).Trim()
    $text = $text -replace '^\\\?\?\\', ''
    $text = $text -replace '^\\SystemRoot\\', "$env:SystemRoot\"
    $text = $text -replace '^system32\\', "$env:SystemRoot\System32\"

    if ($text.StartsWith('"')) {
        $end = $text.IndexOf('"', 1)
        if ($end -gt 1) { return Find-Program $text.Substring(1, $end - 1) }
        return Find-Program $text
    }

    # No quotes: paths can contain spaces, so add one word at a time until a file exists.
    $words = $text -split ' '
    $candidate = ''
    foreach ($word in $words) {
        if ($candidate) { $candidate = "$candidate $word" } else { $candidate = $word }
        if (Test-FileExists $candidate) { return $candidate }
        if (Test-FileExists "$candidate.exe") { return "$candidate.exe" }
    }
    $first = Find-Program $words[0]
    if (Test-FileExists $first) { return $first }
    if ($text -match '^(.+?\.(exe|com|bat|cmd|dll|sys|vbs|js|ps1))(\s|$)') { return $Matches[1] }
    return $first
}

# Updates often change only a version number in a path. Ignore that when comparing runs.
function Get-ComparableText([string]$Text) {
    return ($Text -replace '\d+(\.\d+)+', '#').ToLowerInvariant()
}

$FactsCache = @{}

# Who made this file, and is its digital signature good?
function Get-FileFacts([string]$Path) {
    $cacheKey = $Path.ToLowerInvariant()
    if ($FactsCache.ContainsKey($cacheKey)) { return $FactsCache[$cacheKey] }

    $facts = [pscustomobject]@{
        Exists      = $false
        Description = ''
        Publisher   = ''
        Signature   = 'unknown'    # signed, unsigned, package, altered, untrusted, unknown
        Microsoft   = $false
    }
    if (Test-FileExists $Path) {
        $facts.Exists = $true
        $company = ''
        try {
            $version = [Diagnostics.FileVersionInfo]::GetVersionInfo($Path)
            $company = ([string]$version.CompanyName).Trim()
            $facts.Description = ([string]$version.FileDescription).Trim()
        } catch { }

        $storeFolder = "$env:ProgramFiles\WindowsApps\"
        if ($Path.StartsWith($storeFolder, [StringComparison]::OrdinalIgnoreCase)) {
            # Store apps are signed as a package, not file by file.
            $facts.Signature = 'package'
            $facts.Publisher = $company
            $packageFolder = @($Path.Substring($storeFolder.Length) -split '\\')[0]
            $facts.Microsoft = Test-MicrosoftPackage $packageFolder
        } else {
            try {
                $signature = Get-AuthenticodeSignature -LiteralPath $Path -ErrorAction Stop
                switch ([string]$signature.Status) {
                    'Valid'        { $facts.Signature = 'signed' }
                    'NotSigned'    { $facts.Signature = 'unsigned' }
                    'HashMismatch' { $facts.Signature = 'altered' }
                    'NotTrusted'   { $facts.Signature = 'untrusted' }
                    default        { $facts.Signature = 'unknown' }
                }
                if ($facts.Signature -eq 'signed' -and $signature.SignerCertificate) {
                    $facts.Publisher = [string]$signature.SignerCertificate.GetNameInfo('SimpleName', $false)
                    $facts.Microsoft = ($facts.Publisher -match '^Microsoft (Windows|Corporation)' -and
                        $facts.Publisher -notmatch 'Third Party|Hardware Compatibility')
                }
            } catch { }
            if (-not $facts.Publisher) { $facts.Publisher = $company }
        }
    }
    $FactsCache[$cacheKey] = $facts
    return $facts
}

# The last part of a package name is derived from its publisher. These two are Microsoft's.
function Test-MicrosoftPackage([string]$PackageName) {
    return ($PackageName -match '_(8wekyb3d8bbwe|cw5n1h2txyewy)$')
}

# These run whatever they are told to, so their own name and publisher say little.
$ScriptHosts = @('cmd.exe', 'powershell.exe', 'pwsh.exe', 'rundll32.exe', 'regsvr32.exe',
    'wscript.exe', 'cscript.exe', 'mshta.exe', 'msiexec.exe')

function Get-FileName([string]$Path) {
    return ($Path -split '[\\/]')[-1].ToLowerInvariant()
}

function Get-Notes([string]$Kind, [string]$Path, $Facts) {
    $notes = @()
    $file = Get-FileName $Path
    if ($Path -and -not $Facts.Exists) {
        $notes += 'The file was not found. It may be left over from something uninstalled, or hidden from your account.'
    }
    switch ($Facts.Signature) {
        'unsigned'  { $notes += 'The file has no digital signature, so its publisher cannot be confirmed. Many small and open-source programs are like this.' }
        'altered'   { $notes += 'The file does not match its digital signature, which means it changed after it was signed. Worth looking into.' }
        'untrusted' { $notes += 'The file is signed, but Windows does not trust the signature.' }
    }
    if ($Path -match '\\(Temp|Downloads)\\') {
        $notes += 'It runs from a temporary or downloads folder, which is unusual for an installed program.'
    }
    if ($Kind -ne 'process' -and $ScriptHosts -contains $file) {
        $notes += "It uses a Windows tool ($file) to run something else. The full command shows what."
    }
    if ($Facts.Exists -and -not $Facts.Microsoft -and $Known.windows.ContainsKey($file)) {
        $notes += 'It has the same file name as a part of Windows, but is not signed by Microsoft. Worth looking into.'
    }
    return $notes
}

# Picks the best explanation available and records where it came from. Never guesses.
function Get-Explanation([string]$Kind, [string]$ServiceName, [string]$Path, [string]$ProcessName, $Facts, [string]$OwnText) {
    $file = Get-FileName $Path
    if (-not $file) { $file = $ProcessName.ToLowerInvariant() }
    $OwnText = $OwnText.Trim()
    if ($OwnText -match '^\$?\(?@') { $OwnText = '' }    # an unresolved pointer to text, not text

    if ($Kind -eq 'service' -and $Facts.Microsoft -and $Known.services.ContainsKey($ServiceName)) {
        return @($Known.services[$ServiceName], 'list')
    }
    if (($Kind -eq 'service' -or $Kind -eq 'task') -and $OwnText) { return @($OwnText, 'own') }

    $isHost = ($Kind -ne 'process' -and ($ScriptHosts -contains $file -or $file -eq 'svchost.exe'))
    if (-not $isHost) {
        # Windows entries count only when Microsoft signed the file, or Windows hides the path.
        if (($Facts.Microsoft -or -not $Path) -and $Known.windows.ContainsKey($file)) {
            return @($Known.windows[$file], 'list')
        }
        if ($Known.apps.ContainsKey($file)) { return @($Known.apps[$file], 'list') }
        if ($OwnText) { return @($OwnText, 'own') }
        if ($Facts.Description -and $Facts.Description -ne $file) { return @($Facts.Description, 'file') }
    }
    return @('', 'unknown')
}

function New-Entry {
    param(
        [string]$Kind, [string]$Key, [string]$Name, [string]$Id = '', [string]$Path = '',
        [string]$Command = '', [string]$State = '', [string]$Where = '', [string]$OwnText = '',
        [string]$ProcessName = '', [string]$Compare = '', [string]$Extra = '',
        [string]$Publisher = '', [bool]$Microsoft = $false
    )
    $facts = Get-FileFacts $Path
    $explanation = Get-Explanation $Kind $Id $Path $ProcessName $facts $OwnText
    if ($facts.Publisher) { $Publisher = $facts.Publisher }
    $isHost = ($Kind -ne 'process' -and $ScriptHosts -contains (Get-FileName $Path))
    return [pscustomobject]@{
        kind      = $Kind
        key       = Get-ComparableText "$Kind|$Key"
        compare   = Get-ComparableText $Compare
        name      = $Name
        id        = $Id
        path      = $Path
        command   = $Command
        state     = $State
        where     = $Where
        extra     = $Extra
        publisher = $Publisher
        signature = $facts.Signature
        microsoft = [bool](($Microsoft -or $facts.Microsoft) -and -not $isHost)
        text      = [string]$explanation[0]
        source    = [string]$explanation[1]
        notes     = [object[]]@(Get-Notes $Kind $Path $facts)
        hash      = ''
    }
}

# ---------------------------------------------------------------- startup items

# Task Manager's on/off switch for startup items is stored here. Odd first byte = off.
function Test-StartupEnabled([string]$ApprovedKey, [string]$Name) {
    if ($ApprovedKey -and (Test-Path -LiteralPath $ApprovedKey)) {
        $value = (Get-Item -LiteralPath $ApprovedKey).GetValue($Name)
        if ($value -is [byte[]] -and $value.Length -gt 0) { return (($value[0] -band 1) -eq 0) }
    }
    return $true
}

function Get-StartupItems {
    $cv = 'Software\Microsoft\Windows\CurrentVersion'
    $approved = "$cv\Explorer\StartupApproved"
    $sources = @(
        @{ Key = "HKCU:\$cv\Run";     Approved = "HKCU:\$approved\Run"; Who = 'Your account' }
        @{ Key = "HKLM:\$cv\Run";     Approved = "HKLM:\$approved\Run"; Who = 'All users' }
        @{ Key = 'HKLM:\Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Run'
           Approved = "HKLM:\$approved\Run32"; Who = 'All users' }
        @{ Key = "HKCU:\$cv\RunOnce"; Approved = ''; Who = 'Your account, one time only' }
        @{ Key = "HKLM:\$cv\RunOnce"; Approved = ''; Who = 'All users, one time only' }
        @{ Key = 'HKLM:\Software\WOW6432Node\Microsoft\Windows\CurrentVersion\RunOnce'
           Approved = ''; Who = 'All users, one time only' }
        @{ Key = "HKCU:\$cv\Policies\Explorer\Run"; Approved = ''; Who = 'Your account, set by policy' }
        @{ Key = "HKLM:\$cv\Policies\Explorer\Run"; Approved = ''; Who = 'All users, set by policy' }
    )
    foreach ($source in $sources) {
        if (-not (Test-Path -LiteralPath $source.Key)) { continue }
        $registryKey = Get-Item -LiteralPath $source.Key -ErrorAction Stop
        foreach ($name in $registryKey.GetValueNames()) {
            $command = [string]$registryKey.GetValue($name)
            if (-not $command) { continue }
            $enabled = Test-StartupEnabled $source.Approved $name
            $shownName = $name
            if (-not $shownName) { $shownName = '(unnamed)' }
            New-Entry -Kind 'startup' -Key "$($source.Key)|$name" -Name $shownName -Command $command `
                -Path (Resolve-CommandPath $command) -State $(if ($enabled) { 'On' } else { 'Off' }) `
                -Where "$($source.Who): $($source.Key)" -Compare "$command|$enabled"
        }
    }

    $shell = New-Object -ComObject WScript.Shell
    $folders = @(
        @{ Name = 'Startup'; Approved = "HKCU:\$approved\StartupFolder"; Who = 'Your account' }
        @{ Name = 'CommonStartup'; Approved = "HKLM:\$approved\StartupFolder"; Who = 'All users' }
    )
    foreach ($folder in $folders) {
        $location = [Environment]::GetFolderPath($folder.Name)
        if (-not $location -or -not (Test-Path -LiteralPath $location)) { continue }
        foreach ($file in Get-ChildItem -LiteralPath $location -File -Force -ErrorAction Stop) {
            if ($file.Name -eq 'desktop.ini') { continue }
            $path = $file.FullName
            $command = $path
            if ($file.Extension -eq '.lnk') {
                $link = $shell.CreateShortcut($file.FullName)
                $path = [string]$link.TargetPath
                $command = ('"{0}" {1}' -f $link.TargetPath, $link.Arguments).Trim()
                if (-not $path) { $command = "Shortcut: $($file.FullName)" }
            }
            $enabled = Test-StartupEnabled $folder.Approved $file.Name
            New-Entry -Kind 'startup' -Key "$($folder.Name)|$($file.Name)" -Name $file.BaseName `
                -Command $command -Path $path -State $(if ($enabled) { 'On' } else { 'Off' }) `
                -Where "$($folder.Who): $location" -Compare "$command|$enabled"
        }
    }

    # Microsoft Store apps keep their startup switch in a separate place.
    $storeRoot = 'HKCU:\Software\Classes\Local Settings\Software\Microsoft\Windows\CurrentVersion\AppModel\SystemAppData'
    if (Test-Path -LiteralPath $storeRoot) {
        foreach ($package in Get-ChildItem -LiteralPath $storeRoot -ErrorAction SilentlyContinue) {
            foreach ($item in Get-ChildItem -LiteralPath $package.PSPath -ErrorAction SilentlyContinue) {
                $state = $item.GetValue('State')
                if ($state -isnot [int]) { continue }
                $enabled = ($state -eq 2 -or $state -eq 4)
                $packageName = [string]$package.PSChildName
                New-Entry -Kind 'startup' -Key "store|$packageName|$($item.PSChildName)" `
                    -Name (($packageName -split '_')[0]) -Id ([string]$item.PSChildName) `
                    -State $(if ($enabled) { 'On' } else { 'Off' }) -Where 'Your account: Microsoft Store app' `
                    -Publisher 'Microsoft Store app' -Microsoft (Test-MicrosoftPackage $packageName) `
                    -Compare "$enabled"
            }
        }
    }

    # The two programs Windows itself launches at sign-in. Malware sometimes adds itself here.
    $winlogon = 'HKLM:\Software\Microsoft\Windows NT\CurrentVersion\Winlogon'
    $winlogonKey = Get-Item -LiteralPath $winlogon -ErrorAction Stop
    foreach ($name in @('Shell', 'Userinit')) {
        $command = [string]$winlogonKey.GetValue($name)
        if (-not $command) { continue }
        $program = @($command -split ',')[0]
        New-Entry -Kind 'startup' -Key "winlogon|$name" -Name "Windows sign-in: $name" -Command $command `
            -Path (Resolve-CommandPath $program) -State 'On' -Where "All users: $winlogon" `
            -Compare $command
    }
}

# ---------------------------------------------------------------- services

function Get-ServiceDll([string]$Name) {
    foreach ($key in @("HKLM:\SYSTEM\CurrentControlSet\Services\$Name\Parameters",
            "HKLM:\SYSTEM\CurrentControlSet\Services\$Name")) {
        try {
            if (Test-Path -LiteralPath $key -ErrorAction Stop) {
                $dll = [string](Get-Item -LiteralPath $key -ErrorAction Stop).GetValue('ServiceDll')
                if ($dll) { return [Environment]::ExpandEnvironmentVariables($dll) }
            }
        } catch { }
    }
    return ''
}

function Get-ServiceItems {
    $startNames = @{
        'Auto' = 'Starts with Windows'; 'Manual' = 'Starts when needed'; 'Disabled' = 'Turned off'
        'Boot' = 'Starts with Windows'; 'System' = 'Starts with Windows'
    }
    $done = @{}
    # Running ones first, so a running per-user copy wins over its idle template.
    $services = Get-CimInstance -ClassName Win32_Service -ErrorAction Stop | Sort-Object { $_.State -ne 'Running' }, Name
    foreach ($service in $services) {
        # Windows gives per-user services a random ending (CDPUserSvc_4a1b2) that changes at each sign-in.
        $id = [string]$service.Name
        $title = [string]$service.DisplayName
        if ($id -match '^(.+)_[0-9a-f]{4,8}$') {
            $base = $Matches[1]
            if (Test-Path -LiteralPath "HKLM:\SYSTEM\CurrentControlSet\Services\$base") {
                $title = $title -replace '_[0-9a-f]{4,8}$', ''
                $id = $base
            }
        }
        if ($done.ContainsKey($id)) { continue }
        $done[$id] = $true

        $command = [string]$service.PathName
        $path = Resolve-CommandPath $command
        $dll = ''
        if ((Get-FileName $path) -eq 'svchost.exe') {
            # Many services share svchost.exe. The real code is in a DLL.
            $dll = Get-ServiceDll $id
            if ($dll) { $path = $dll }
        }
        $start = $startNames[[string]$service.StartMode]
        if (-not $start) { $start = [string]$service.StartMode }
        $running = $(if ($service.State -eq 'Running') { 'running now' } else { 'not running' })
        New-Entry -Kind 'service' -Key $id -Name $title -Id $id -Path $path -Command $command `
            -State "$start, $running" -Where "Runs as $($service.StartName)" `
            -OwnText ([string]$service.Description) -Compare "$command|$dll|$start"
    }
}

# ---------------------------------------------------------------- scheduled tasks

function Get-TriggerText($Task) {
    $names = @()
    foreach ($trigger in $Task.Triggers) {
        if ($null -eq $trigger -or $trigger.Enabled -eq $false) { continue }
        $names += switch -Wildcard ([string]$trigger.CimClass.CimClassName) {
            '*LogonTrigger'              { 'at sign-in' }
            '*BootTrigger'               { 'when Windows starts' }
            '*DailyTrigger'              { 'on a daily schedule' }
            '*WeeklyTrigger'             { 'on a weekly schedule' }
            '*Monthly*Trigger'           { 'on a monthly schedule' }
            '*TimeTrigger'               { 'at a set time' }
            '*IdleTrigger'               { 'when the PC is idle' }
            '*EventTrigger'              { 'when a certain event is logged' }
            '*SessionStateChangeTrigger' { 'when you lock, unlock or connect' }
            '*RegistrationTrigger'       { 'when the task is created or updated' }
            default                      { 'on a Windows signal' }
        }
    }
    if ($names.Count -eq 0) { return 'Only when something asks for it' }
    return 'Runs ' + (($names | Select-Object -Unique) -join ', ')
}

function Get-TaskItems {
    foreach ($task in Get-ScheduledTask -ErrorAction Stop) {
        $commands = @()
        $path = ''
        foreach ($action in $task.Actions) {
            if ($null -eq $action) { continue }
            $actionPath = ''
            if ($action.CimClass.CimClassName -eq 'MSFT_TaskExecAction') {
                $commands += ("$($action.Execute) $($action.Arguments)").Trim()
                $actionPath = Resolve-CommandPath ([string]$action.Execute)
            } elseif ($action.CimClass.CimClassName -eq 'MSFT_TaskComHandlerAction') {
                $commands += "Component $($action.ClassId)"
                $classKey = "HKLM:\SOFTWARE\Classes\CLSID\$($action.ClassId)\InprocServer32"
                if (Test-Path -LiteralPath $classKey) {
                    $actionPath = Resolve-CommandPath ([string](Get-Item -LiteralPath $classKey).GetValue(''))
                }
            }
            if (-not $path) { $path = $actionPath }
        }
        $enabled = ([string]$task.State -ne 'Disabled')
        $command = $commands -join ' ; '
        New-Entry -Kind 'task' -Key "$($task.TaskPath)$($task.TaskName)" -Name ([string]$task.TaskName) `
            -Path $path -Command $command -State $(if ($enabled) { 'On' } else { 'Off' }) `
            -Where "Task Scheduler: $($task.TaskPath)" -Extra (Get-TriggerText $task) `
            -OwnText ([string]$task.Description) -Compare "$command|$enabled"
    }
}

# ---------------------------------------------------------------- running programs

function Get-ProcessItems {
    $processes = @(Get-CimInstance -ClassName Win32_Process -ErrorAction Stop)
    $byId = @{}
    foreach ($process in $processes) { $byId[[string]$process.ProcessId] = $process }

    # Browsers and svchost run many copies, so show one row per program.
    $groups = $processes | Group-Object { if ($_.ExecutablePath) { $_.ExecutablePath } else { $_.Name } }
    foreach ($group in $groups) {
        $first = $group.Group[0]
        $memory = ($group.Group | Measure-Object -Property WorkingSetSize -Sum).Sum / 1MB
        $parents = @()
        foreach ($process in $group.Group) {
            $parent = $byId[[string]$process.ParentProcessId]
            # Windows reuses process numbers, so a real parent must be older than its child.
            if ($parent -and $parent.ProcessId -ne $process.ProcessId -and
                $parent.CreationDate -and $process.CreationDate -and
                $parent.CreationDate -le $process.CreationDate) { $parents += [string]$parent.Name }
        }
        $parents = @($parents | Where-Object { $_ -ne $first.Name } | Sort-Object -Unique)
        $ids = @($group.Group | ForEach-Object { [string]$_.ProcessId })
        $shownIds = ($ids | Select-Object -First 12) -join ', '
        if ($ids.Count -gt 12) { $shownIds += ' and more' }

        $extra = "Process IDs: $shownIds"
        if ($parents.Count -gt 0) { $extra += '. Started by: ' + ($parents -join ', ') }
        $state = '{0:N0} MB' -f $memory
        if ($group.Count -gt 1) { $state += ", $($group.Count) copies" }
        New-Entry -Kind 'process' -Key ([string]$group.Name) -Name ([string]$first.Name) `
            -ProcessName ([string]$first.Name) -Path ([string]$first.ExecutablePath) -State $state `
            -Where $(if ($first.ExecutablePath) { '' } else { 'Windows hides the location of this one from your account' }) `
            -Extra $extra
    }
}

# ---------------------------------------------------------------- VirusTotal links

# A file's SHA-256 fingerprint is enough to look it up. The file itself is never sent.
function Get-LookupHash($Entry) {
    # A clean result for a shared Windows tool would say nothing about what it was told to run.
    $file = Get-FileName $Entry.path
    if ($Entry.kind -ne 'process' -and ($ScriptHosts -contains $file -or $file -eq 'svchost.exe')) { return '' }
    if (-not (Test-FileExists $Entry.path)) { return '' }
    try { return [string](Get-FileHash -LiteralPath $Entry.path -Algorithm SHA256 -ErrorAction Stop).Hash }
    catch { return '' }
}

# ---------------------------------------------------------------- comparing runs

# One line per key. Two entries can share a key while an app is mid-update.
function Get-CompareMap($Entries) {
    $map = @{}
    foreach ($entry in $Entries) {
        if ($map.ContainsKey($entry.key)) {
            $map[$entry.key] = (@($map[$entry.key], $entry.compare) | Sort-Object) -join '||'
        } else { $map[$entry.key] = [string]$entry.compare }
    }
    return $map
}

function Write-TextFile([string]$Path, [string]$Text) {
    $temporary = "$Path.new"
    [IO.File]::WriteAllText($temporary, $Text, (New-Object Text.UTF8Encoding $false))
    Move-Item -LiteralPath $temporary -Destination $Path -Force -ErrorAction Stop
}

# ---------------------------------------------------------------- opening the report

# Finds an installed browser: the one used for web links if possible, else a common one.
function Find-Browser {
    $candidates = @()
    $choiceKey = 'HKCU:\Software\Microsoft\Windows\Shell\Associations\UrlAssociations\https\UserChoice'
    if (Test-Path -LiteralPath $choiceKey) {
        $choice = [string](Get-Item -LiteralPath $choiceKey).GetValue('ProgId')
        $commandKey = "Registry::HKEY_CLASSES_ROOT\$choice\shell\open\command"
        if ($choice -and (Test-Path -LiteralPath $commandKey)) {
            $candidates += Resolve-CommandPath ([string](Get-Item -LiteralPath $commandKey).GetValue(''))
        }
    }
    foreach ($name in @('msedge.exe', 'firefox.exe', 'chrome.exe', 'brave.exe')) {
        foreach ($root in @('HKCU:', 'HKLM:')) {
            $appKey = "$root\Software\Microsoft\Windows\CurrentVersion\App Paths\$name"
            if (Test-Path -LiteralPath $appKey) {
                $candidates += ([string](Get-Item -LiteralPath $appKey).GetValue('')).Trim('"')
            }
        }
    }
    foreach ($candidate in $candidates) {
        # Internet Explorer is too old to show the report.
        if ((Test-FileExists $candidate) -and (Get-FileName $candidate) -ne 'iexplore.exe') { return $candidate }
    }
    return ''
}

# Some PCs have no default program for .html files, so there are two fallbacks.
function Open-Report([string]$Path) {
    try { Start-Process -FilePath $Path -ErrorAction Stop; return } catch { }
    try {
        $browser = Find-Browser
        if ($browser) {
            Start-Process -FilePath $browser -ArgumentList ([Uri]$Path).AbsoluteUri -ErrorAction Stop
            return
        }
    } catch { }
    Write-Host 'The report is saved, but no web browser could be opened automatically.' -ForegroundColor Yellow
    Write-Host 'Its folder will open now. Right-click the selected file, choose "Open with" and pick your browser.'
    try { Start-Process -FilePath 'explorer.exe' -ArgumentList "/select,`"$Path`"" -ErrorAction Stop } catch { }
}

# ---------------------------------------------------------------- main

try {
    $template = [IO.File]::ReadAllText((Join-Path $PSScriptRoot 'report-template.html'))
    $listText = [IO.File]::ReadAllText((Join-Path $PSScriptRoot 'descriptions.json'))
    $list = $listText | ConvertFrom-Json -ErrorAction Stop
} catch {
    Write-Host 'Could not read report-template.html or descriptions.json.' -ForegroundColor Red
    Write-Host 'Keep all the files in the same folder. If you edited descriptions.json, check its commas and quotes.'
    Write-Host $_.Exception.Message
    exit 1
}
$Known = @{ windows = @{}; apps = @{}; services = @{} }
foreach ($section in @('windows', 'apps', 'services')) {
    foreach ($item in $list.$section.PSObject.Properties) { $Known[$section][$item.Name] = [string]$item.Value }
}

$identity = [Security.Principal.WindowsIdentity]::GetCurrent()
$isAdmin = (New-Object Security.Principal.WindowsPrincipal $identity).IsInRole(
    [Security.Principal.WindowsBuiltInRole]::Administrator)

Write-Host ''
Write-Host 'Startup Watchdog' -ForegroundColor Cyan
Write-Host 'Looking only. Nothing on this PC will be changed. This can take a minute or two.'
Write-Host ''

$collectors = @(
    @{ Kind = 'startup'; Label = 'startup items';    Code = { Get-StartupItems } }
    @{ Kind = 'service'; Label = 'services';         Code = { Get-ServiceItems } }
    @{ Kind = 'task';    Label = 'scheduled tasks';  Code = { Get-TaskItems } }
    @{ Kind = 'process'; Label = 'running programs'; Code = { Get-ProcessItems } }
)
$entries = @()
$readKinds = @()
$problems = @()
foreach ($collector in $collectors) {
    Write-Host "  Reading $($collector.Label)... " -NoNewline
    try {
        $found = @(& $collector.Code)
        $entries += $found
        $readKinds += $collector.Kind
        Write-Host $found.Count
    } catch {
        $problems += "Could not read $($collector.Label): $($_.Exception.Message)"
        Write-Host 'failed' -ForegroundColor Yellow
        Write-Host "    $($_.Exception.Message) (line $($_.InvocationInfo.ScriptLineNumber))"
    }
}
if ($entries.Count -eq 0) {
    Write-Host 'Nothing could be read, so no report was made.' -ForegroundColor Red
    exit 1
}

New-Item -ItemType Directory -Path $DataFolder -Force | Out-Null

# Administrators can see more, so each mode is compared only with itself.
$mode = $(if ($isAdmin) { 'admin' } else { 'standard' })
$snapshotPath = Join-Path $DataFolder "last-run-$mode.json"
$previous = $null
if (Test-Path -LiteralPath $snapshotPath) {
    try { $previous = [IO.File]::ReadAllText($snapshotPath) | ConvertFrom-Json -ErrorAction Stop }
    catch { $problems += 'The record of the last run could not be read, so this run starts fresh.' }
}

$added = @(); $changed = @(); $removed = @(); $firstSeen = @()
$carried = @()
$seen = @{}
if ($previous) {
    foreach ($path in $previous.seen) { $seen[[string]$path] = $true }
    # Compare only what was read successfully both times.
    $comparable = @($previous.kinds | Where-Object { $readKinds -contains $_ -and $_ -ne 'process' })
    $carried = @($previous.entries | Where-Object { $readKinds -notcontains $_.kind })
    $oldMap = Get-CompareMap $previous.entries
    $oldByKey = @{}
    foreach ($entry in $previous.entries) { $oldByKey[$entry.key] = $entry }
    $newMap = Get-CompareMap $entries

    for ($i = 0; $i -lt $entries.Count; $i++) {
        $entry = $entries[$i]
        if ($entry.kind -eq 'process') {
            if ($previous.kinds -contains 'process' -and -not $seen.ContainsKey($entry.key)) { $firstSeen += $i }
        } elseif ($comparable -contains $entry.kind) {
            if (-not $oldMap.ContainsKey($entry.key)) { $added += $i }
            elseif ($oldMap[$entry.key] -ne $newMap[$entry.key]) {
                $old = $oldByKey[$entry.key]
                $changed += @{ index = $i; oldState = [string]$old.state; oldCommand = [string]$old.command; oldPath = [string]$old.path }
            }
        }
    }
    foreach ($entry in $previous.entries) {
        if ($comparable -contains $entry.kind -and -not $newMap.ContainsKey($entry.key)) {
            $removed += @{ kind = [string]$entry.kind; name = [string]$entry.name; command = [string]$entry.command }
        }
    }
}
# Only new, changed and first-seen items get a fingerprint, which keeps the run quick.
$toHash = @($added) + @($changed | ForEach-Object { $_.index }) + @($firstSeen)
foreach ($i in $toHash) { $entries[$i].hash = Get-LookupHash $entries[$i] }

foreach ($entry in $entries) { if ($entry.kind -eq 'process') { $seen[$entry.key] = $true } }

$now = Get-Date
$previousWhen = ''
if ($previous) { $previousWhen = [string]$previous.when }
$report = @{
    generated = $now.ToString('d MMM yyyy, HH:mm')
    previous  = $previousWhen
    computer  = [string]$env:COMPUTERNAME
    admin     = [bool]$isAdmin
    problems  = [object[]]$problems
    entries   = [object[]]$entries
    added     = [object[]]$added
    changed   = [object[]]$changed
    removed   = [object[]]$removed
    firstSeen = [object[]]$firstSeen
}
# "<" is escaped so that no program name can break out of the page's data block.
$json = (ConvertTo-Json -InputObject $report -Depth 6 -Compress).Replace('<', '\u003c')
$reportPath = Join-Path $DataFolder "report-$($now.ToString('yyyy-MM-dd-HHmmss')).html"

$remembered = @($entries | Where-Object { $_.kind -ne 'process' } |
    Select-Object kind, key, compare, name, state, command, path) + $carried
$rememberedKinds = @($readKinds)
if ($previous) { $rememberedKinds = @($readKinds + @($previous.kinds) | Select-Object -Unique) }
$snapshot = @{
    when    = $now.ToString('d MMM yyyy, HH:mm')
    kinds   = [object[]]$rememberedKinds
    entries = [object[]]$remembered
    seen    = [object[]]@($seen.Keys)
}

try {
    Write-TextFile $reportPath $template.Replace('/*DATA*/null', $json)
    Write-TextFile $snapshotPath (ConvertTo-Json -InputObject $snapshot -Depth 4 -Compress)
} catch {
    Write-Host "Could not save to $DataFolder" -ForegroundColor Red
    Write-Host $_.Exception.Message
    exit 1
}

# Tidy up this tool's own old reports.
Get-ChildItem -LiteralPath $DataFolder -Filter 'report-*.html' | Sort-Object Name -Descending |
    Select-Object -Skip $ReportsToKeep | Remove-Item -ErrorAction SilentlyContinue

Write-Host ''
if ($previous) {
    Write-Host "Since $previousWhen`: $($added.Count) new, $($changed.Count) changed, $($removed.Count) gone." -ForegroundColor Cyan
} else {
    Write-Host 'First run saved. Next time, changes will be shown at the top.' -ForegroundColor Cyan
}
Write-Host "Report: $reportPath"
if (-not $NoOpen) { Open-Report $reportPath }
exit 0
