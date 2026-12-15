<#
.SYNOPSIS
    Daily system information report for a Windows Server.

.DESCRIPTION
    Gathers system information, prints it to the console, and saves it to a
    text file next to the script (or in the current folder).

    Required items: timestamp, hostname, uptime, domain controller status,
    DNS service status, disk space, memory, event log errors, recently created
    users, locked-out accounts, recently disabled users.

    Extras: OS and CPU info, IP addresses, automatic services that are not
    running, pending reboot, recent hotfixes.

.NOTES
    Run in an elevated PowerShell window on the Windows Server:
        powershell -ExecutionPolicy Bypass -File .\XX-dailytasks.ps1
    Optional parameters:
        -DaysBack 7     how many days back to look for users and events
#>

param(
    [int]$DaysBack = 7
)

$ErrorActionPreference = 'Continue'

# ---------- Output file ----------
$baseFolder = if ($PSScriptRoot) { $PSScriptRoot } else { (Get-Location).Path }
$stamp      = Get-Date -Format 'yyyy-MM-dd_HHmmss'
$reportFile = Join-Path $baseFolder ("DailyTasks_Report_{0}_{1}.txt" -f $env:COMPUTERNAME, $stamp)
$since      = (Get-Date).AddDays(-$DaysBack)

# Start a fresh report file
Set-Content -Path $reportFile -Value '' -Encoding UTF8

function Write-Report {
    param([string]$Text = '')
    Write-Host $Text
    Add-Content -Path $reportFile -Value $Text -Encoding UTF8
}

function Write-Section {
    param([string]$Title)
    Write-Report ''
    Write-Report ('=' * 70)
    Write-Report $Title
    Write-Report ('=' * 70)
}

# Writes a table/object to both console and file
function Write-Table {
    param($InputObject)
    $text = ($InputObject | Format-Table -AutoSize | Out-String -Width 200).TrimEnd()
    if ([string]::IsNullOrWhiteSpace($text)) { $text = '(none)' }
    Write-Report $text
}

# ---------- Is the ActiveDirectory module available? ----------
$adAvailable = $false
if (Get-Module -ListAvailable -Name ActiveDirectory) {
    try {
        Import-Module ActiveDirectory -ErrorAction Stop
        $adAvailable = $true
    } catch {
        $adAvailable = $false
    }
}

# ---------- Header ----------
Write-Report ('#' * 70)
Write-Report '  DAILY SYSTEM TASKS REPORT'
Write-Report ('#' * 70)

# ---------- 1. Timestamp ----------
Write-Section '1. TIMESTAMP'
Write-Report ("Report generated : {0}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'))
Write-Report ("Time zone        : {0}" -f (Get-TimeZone).DisplayName)
Write-Report ("Run by           : {0}\{1}" -f $env:USERDOMAIN, $env:USERNAME)
Write-Report ("Report file      : {0}" -f $reportFile)

# ---------- 2. Hostname ----------
Write-Section '2. SYSTEM HOSTNAME'
$cs = Get-CimInstance -ClassName Win32_ComputerSystem
Write-Report ("Hostname : {0}" -f $env:COMPUTERNAME)
Write-Report ("Domain   : {0}" -f $cs.Domain)

# ---------- 3. Uptime ----------
Write-Section '3. SYSTEM UPTIME'
$os     = Get-CimInstance -ClassName Win32_OperatingSystem
$boot   = $os.LastBootUpTime
$uptime = (Get-Date) - $boot
Write-Report ("Last boot : {0}" -f $boot.ToString('yyyy-MM-dd HH:mm:ss'))
Write-Report ("Uptime    : {0} days, {1} hours, {2} minutes" -f $uptime.Days, $uptime.Hours, $uptime.Minutes)

# ---------- 4. Domain controller status ----------
Write-Section '4. DOMAIN CONTROLLER STATUS'
$roleNames = @{
    0 = 'Standalone Workstation'
    1 = 'Member Workstation'
    2 = 'Standalone Server'
    3 = 'Member Server'
    4 = 'Backup Domain Controller'
    5 = 'Primary Domain Controller'
}
$role = [int]$cs.DomainRole
Write-Report ("Server role : {0}" -f $roleNames[$role])
$isDC = ($role -ge 4)
if ($isDC) {
    Write-Report 'This server IS a domain controller.'
    Write-Report ''
    Write-Report 'Key domain controller services:'
    $dcServices = Get-Service -Name NTDS, Netlogon, KDC, DNS -ErrorAction SilentlyContinue |
        Select-Object Name, DisplayName, Status, StartType
    Write-Table $dcServices
    if ($adAvailable) {
        try {
            $dc = Get-ADDomainController -Discover -ErrorAction Stop
            Write-Report ''
            Write-Report ("DC name   : {0}" -f $dc.HostName)
            Write-Report ("Site      : {0}" -f $dc.Site)
            Write-Report ("Forest    : {0}" -f $dc.Forest)
        } catch {
            Write-Report ("Could not query domain controller details: {0}" -f $_.Exception.Message)
        }
    }
} else {
    Write-Report 'This server is NOT a domain controller.'
}

# ---------- 5. DNS service status ----------
Write-Section '5. DNS SERVICE STATUS'
$dns = Get-Service -Name DNS -ErrorAction SilentlyContinue
if ($dns) {
    Write-Report ("Service name : {0}" -f $dns.Name)
    Write-Report ("Status       : {0}" -f $dns.Status)
    Write-Report ("Startup type : {0}" -f $dns.StartType)
} else {
    Write-Report 'DNS Server service is not installed on this system.'
}
Write-Report ''
Write-Report 'DNS client server addresses:'
try {
    $dnsClient = Get-DnsClientServerAddress -AddressFamily IPv4 -ErrorAction Stop |
        Where-Object { $_.ServerAddresses } |
        Select-Object InterfaceAlias, @{n='DnsServers'; e={ $_.ServerAddresses -join ', ' }}
    Write-Table $dnsClient
} catch {
    Write-Report '(could not read DNS client settings)'
}

# ---------- 6. Disk space ----------
Write-Section '6. AVAILABLE DISK SPACE'
$disks = Get-CimInstance -ClassName Win32_LogicalDisk -Filter 'DriveType=3' |
    Select-Object @{n='Drive';   e={ $_.DeviceID }},
                  @{n='Label';   e={ $_.VolumeName }},
                  @{n='Size(GB)';e={ [math]::Round($_.Size / 1GB, 2) }},
                  @{n='Free(GB)';e={ [math]::Round($_.FreeSpace / 1GB, 2) }},
                  @{n='Free(%)'; e={ if ($_.Size) { [math]::Round(($_.FreeSpace / $_.Size) * 100, 1) } else { 0 } }}
Write-Table $disks
foreach ($d in $disks) {
    if ($d.'Free(%)' -lt 15) {
        Write-Report ("WARNING: Drive {0} has less than 15% free space." -f $d.Drive)
    }
}

# ---------- 7. Memory ----------
Write-Section '7. MEMORY'
$totalGB = [math]::Round($os.TotalVisibleMemorySize / 1MB, 2)
$freeGB  = [math]::Round($os.FreePhysicalMemory / 1MB, 2)
$usedGB  = [math]::Round($totalGB - $freeGB, 2)
$freePct = if ($totalGB) { [math]::Round(($freeGB / $totalGB) * 100, 1) } else { 0 }
Write-Report ("Total memory : {0} GB" -f $totalGB)
Write-Report ("Used memory  : {0} GB" -f $usedGB)
Write-Report ("Free memory  : {0} GB ({1}% free)" -f $freeGB, $freePct)

# ---------- 8. Event log errors ----------
Write-Section ("8. EVENT LOG ERRORS (last {0} days, newest 15 per log)" -f $DaysBack)
foreach ($log in 'System', 'Application') {
    Write-Report ''
    Write-Report ("--- {0} log ---" -f $log)
    try {
        $events = Get-WinEvent -FilterHashtable @{ LogName = $log; Level = 2; StartTime = $since } `
                               -MaxEvents 15 -ErrorAction Stop |
            Select-Object @{n='Time'; e={ $_.TimeCreated.ToString('yyyy-MM-dd HH:mm') }},
                          @{n='ID';   e={ $_.Id }},
                          @{n='Source'; e={ $_.ProviderName }},
                          @{n='Message'; e={ ($_.Message -split "`r?`n")[0] }}
        Write-Table $events
    } catch {
        if ($_.FullyQualifiedErrorId -like '*NoMatchingEventsFound*') {
            Write-Report 'No error events found in this time period.'
        } else {
            Write-Report ("Could not read the {0} log: {1}" -f $log, $_.Exception.Message)
        }
    }
}

# ---------- 9. Recently created users ----------
Write-Section ("9. RECENTLY CREATED USERS (last {0} days)" -f $DaysBack)
if ($adAvailable) {
    try {
        $newUsers = Get-ADUser -Filter { Created -ge $since } -Properties Created, Enabled |
            Sort-Object Created -Descending |
            Select-Object SamAccountName, Name, Enabled, Created
        if ($newUsers) { Write-Table $newUsers } else { Write-Report 'No users created in this time period.' }
    } catch {
        Write-Report ("Could not query AD: {0}" -f $_.Exception.Message)
    }
} else {
    Write-Report 'ActiveDirectory module not available. Showing local users instead (creation date not tracked):'
    Write-Table (Get-LocalUser | Select-Object Name, Enabled, LastLogon)
}

# ---------- 10. Locked-out accounts ----------
Write-Section '10. LOCKED-OUT ACCOUNTS'
if ($adAvailable) {
    try {
        $locked = Search-ADAccount -LockedOut -UsersOnly |
            Select-Object SamAccountName, Name, LockedOut, LastLogonDate
        if ($locked) { Write-Table $locked } else { Write-Report 'No locked-out accounts.' }
    } catch {
        Write-Report ("Could not query AD: {0}" -f $_.Exception.Message)
    }
} else {
    Write-Report 'ActiveDirectory module not available; cannot check domain lockouts.'
}

# ---------- 11. Recently disabled users ----------
Write-Section ("11. RECENTLY DISABLED USERS (changed in last {0} days)" -f $DaysBack)
if ($adAvailable) {
    try {
        # AD does not store the exact date an account was disabled.
        # whenChanged is the closest indicator of a recent change.
        $disabled = Get-ADUser -Filter { Enabled -eq $false } -Properties whenChanged |
            Where-Object { $_.whenChanged -ge $since } |
            Sort-Object whenChanged -Descending |
            Select-Object SamAccountName, Name, Enabled, @{n='LastChanged'; e={ $_.whenChanged }}
        if ($disabled) { Write-Table $disabled } else { Write-Report 'No recently disabled users found.' }
    } catch {
        Write-Report ("Could not query AD: {0}" -f $_.Exception.Message)
    }
} else {
    Write-Report 'ActiveDirectory module not available. Disabled local users:'
    Write-Table (Get-LocalUser | Where-Object { -not $_.Enabled } | Select-Object Name, Enabled)
}

# ---------- EXTRA CREDIT ----------
Write-Section 'EXTRA 1. OPERATING SYSTEM AND CPU'
Write-Report ("OS         : {0}" -f $os.Caption)
Write-Report ("Version    : {0} (build {1})" -f $os.Version, $os.BuildNumber)
$cpu = Get-CimInstance -ClassName Win32_Processor | Select-Object -First 1
Write-Report ("CPU        : {0}" -f $cpu.Name.Trim())
Write-Report ("CPU cores  : {0} cores, {1} logical processors" -f $cpu.NumberOfCores, $cpu.NumberOfLogicalProcessors)
Write-Report ("CPU load   : {0}%" -f $cpu.LoadPercentage)

Write-Section 'EXTRA 2. IP ADDRESSES'
try {
    $ips = Get-NetIPAddress -AddressFamily IPv4 -ErrorAction Stop |
        Where-Object { $_.IPAddress -notlike '127.*' -and $_.IPAddress -notlike '169.254.*' } |
        Select-Object InterfaceAlias, IPAddress, PrefixLength
    Write-Table $ips
} catch {
    Write-Report '(could not read IP addresses)'
}

Write-Section 'EXTRA 3. AUTOMATIC SERVICES NOT RUNNING'
$stopped = Get-CimInstance -ClassName Win32_Service -Filter "StartMode='Auto' AND State<>'Running'" |
    Select-Object Name, DisplayName, State, StartMode
if ($stopped) { Write-Table $stopped } else { Write-Report 'All automatic services are running.' }

Write-Section 'EXTRA 4. PENDING REBOOT'
$pending = $false
if (Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending') { $pending = $true }
if (Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Auto Update\RebootRequired') { $pending = $true }
Write-Report ("Reboot pending : {0}" -f $pending)

Write-Section 'EXTRA 5. MOST RECENT HOTFIXES'
try {
    $fixes = Get-HotFix | Sort-Object InstalledOn -Descending | Select-Object -First 5 HotFixID, Description, InstalledOn
    if ($fixes) { Write-Table $fixes } else { Write-Report '(no hotfixes found)' }
} catch {
    Write-Report '(could not read hotfixes)'
}

# ---------- Footer ----------
Write-Report ''
Write-Report ('#' * 70)
Write-Report ("  END OF REPORT - saved to: {0}" -f $reportFile)
Write-Report ('#' * 70)
