#Requires -Version 5.1
#Requires -RunAsAdministrator
#Requires -Modules ActiveDirectory, GroupPolicy

<#
.SYNOPSIS
    Lab 36: Group Policy loopback processing. Breaks, resets, and verifies the contractor lockdown on APP01.

.EXAMPLE
    C:\Lab\Invoke-Lab.ps1 -Action Break -Scenario 1
    C:\Lab\Invoke-Lab.ps1 -Action Verify
    C:\Lab\Invoke-Lab.ps1 -Action Reset
#>

param(
    [Parameter(Mandatory)]
    [ValidateSet('Reset', 'Break', 'Verify')]
    [string]$Action,

    [ValidateRange(1, 3)]
    [int]$Scenario
)

$ErrorActionPreference = 'Stop'
$expectedDomain = 'corp.example.test'
$computer = Get-CimInstance -ClassName Win32_ComputerSystem
if ($computer.Name -ne 'DC01' -or $computer.Domain -ne $expectedDomain -or $computer.DomainRole -ne 5) {
    throw 'Run this script on DC01, the lab domain controller.'
}
if ($Action -eq 'Break' -and -not $Scenario) {
    throw 'Choose a scenario: -Scenario 1 through 3.'
}

$domain = Get-ADDomain -Identity $expectedDomain
$domainDn = $domain.DistinguishedName
$root = "OU=Corp,$domainDn"
$servers = "OU=Servers,$root"
$users = "OU=Users,$root"
$contractorsOu = "OU=Contractors,$users"
$stateFile = 'C:\Lab\state.json'
$credentialFile = 'C:\Lab\contractor-account.txt'

$lockdownGpo = 'Shared Server Lockdown'
$loopbackGpo = 'Shared Server Loopback'
$contractorGroup = 'Contractors'
$contractor = 'c.jones'
$loopbackKey = 'HKLM\Software\Policies\Microsoft\Windows\System'
$explorerKey = 'HKCU\Software\Microsoft\Windows\CurrentVersion\Policies\Explorer'
$cmdKey = 'HKCU\Software\Policies\Microsoft\Windows\System'

$tickets = @{
    1 = @'
TICKET 1 - Contractors aren't locked down on the shared server
From: Security team
Contractors log on to APP01 to run one reporting tool. Anyone who logs on there should
get a locked-down desktop: no Control Panel and no Command Prompt. The lockdown GPO is
linked to the Servers OU, where APP01 lives, but contractors still have full access.
Log on to APP01 as the contractor account to see it. Fix it so the lockdown applies.
'@
    2 = @'
TICKET 2 - Someone "fixed" the lockdown, and it still doesn't work
From: Server team
Another admin read that shared servers need loopback processing, so they turned it on.
Contractors on APP01 still get Control Panel and Command Prompt. Find out why the change
had no effect, and fix it properly.
'@
    3 = @'
TICKET 3 - Lockdown stopped after a GPO "speed-up"
From: Security team
The contractor lockdown on APP01 worked until someone made our GPOs "process faster".
Loopback is still on. Contractors get full access again. Find out what changed.
'@
}

function Write-Pass([string]$Message) { Write-Host "PASS  $Message" -ForegroundColor Green }
function Write-Fail([string]$Message) { Write-Host "FAIL  $Message" -ForegroundColor Red }
function Write-Hint([string]$Message) { Write-Host "      $Message" -ForegroundColor Yellow }

function Initialize-OrganizationalUnit([string]$Name, [string]$Path) {
    $dn = "OU=$Name,$Path"
    if (-not (Get-ADOrganizationalUnit -LDAPFilter "(distinguishedName=$dn)" -SearchBase $Path -SearchScope OneLevel)) {
        New-ADOrganizationalUnit -Name $Name -Path $Path -ProtectedFromAccidentalDeletion $true
    }
}

function Initialize-Gpo([string]$Name, [string]$Comment) {
    $gpo = Get-GPO -All | Where-Object DisplayName -eq $Name
    if (-not $gpo) { $gpo = New-GPO -Name $Name -Comment $Comment }
    $gpo.GpoStatus = 'AllSettingsEnabled'
    $gpo
}

function Set-Link([string]$GpoName, [string]$Target) {
    if (-not ((Get-GPInheritance -Target $Target).GpoLinks | Where-Object DisplayName -eq $GpoName)) {
        New-GPLink -Name $GpoName -Target $Target | Out-Null
    }
    Set-GPLink -Name $GpoName -Target $Target -LinkEnabled Yes | Out-Null
}

function Remove-Link([string]$GpoName, [string]$Target) {
    if ((Get-GPInheritance -Target $Target).GpoLinks | Where-Object DisplayName -eq $GpoName) {
        Remove-GPLink -Name $GpoName -Target $Target | Out-Null
    }
}

function New-LabPassword {
    $bytes = [byte[]]::new(12)
    [System.Security.Cryptography.RandomNumberGenerator]::Create().GetBytes($bytes)
    'Lab36!' + [Convert]::ToBase64String($bytes).Replace('/', 'x').Replace('+', 'y')
}

function Update-App01Policy {
    try {
        Invoke-Command -ComputerName APP01 -ScriptBlock { gpupdate.exe /target:computer /force /wait:120 | Out-Null }
        Write-Output 'APP01 refreshed its computer policy.'
    } catch {
        Write-Warning "APP01 didn't refresh its policy now ($($_.Exception.Message)). Run gpupdate /force on APP01."
    }
}

function Reset-Lab([switch]$SkipRefresh) {
    Initialize-OrganizationalUnit 'Corp' $domainDn
    Initialize-OrganizationalUnit 'Servers' $root
    Initialize-OrganizationalUnit 'Users' $root
    Initialize-OrganizationalUnit 'Contractors' $users

    if (-not (Get-ADGroup -LDAPFilter "(sAMAccountName=$contractorGroup)")) {
        New-ADGroup -Name $contractorGroup -SamAccountName $contractorGroup -GroupScope Global `
            -GroupCategory Security -Path $users -Description 'External contractors'
    }

    $password = New-LabPassword
    $securePassword = ConvertTo-SecureString $password -AsPlainText -Force
    if (-not (Get-ADUser -LDAPFilter "(sAMAccountName=$contractor)")) {
        New-ADUser -Name 'Casey Jones (Contractor)' -SamAccountName $contractor `
            -UserPrincipalName "$contractor@$expectedDomain" -Path $contractorsOu `
            -AccountPassword $securePassword -Enabled $true -PasswordNeverExpires $true
    } else {
        Set-ADAccountPassword -Identity $contractor -Reset -NewPassword $securePassword
        Enable-ADAccount -Identity $contractor
    }
    if (-not (Get-ADGroupMember $contractorGroup | Where-Object SamAccountName -eq $contractor)) {
        Add-ADGroupMember -Identity $contractorGroup -Members $contractor
    }
    Set-Content -Path $credentialFile -Value "Contractor test account (lab only)`r`nUser: CORP\$contractor`r`nPassword: $password"

    # Lockdown: user settings, applied only to Contractors through security filtering,
    # so administrators who log on to APP01 keep a normal desktop.
    Initialize-Gpo $lockdownGpo 'Locks down the desktop for contractors on shared servers.' | Out-Null
    Set-GPRegistryValue -Name $lockdownGpo -Key $explorerKey -ValueName 'NoControlPanel' -Type DWord -Value 1 | Out-Null
    Set-GPRegistryValue -Name $lockdownGpo -Key $cmdKey -ValueName 'DisableCMD' -Type DWord -Value 2 | Out-Null
    Set-GPPermission -Name $lockdownGpo -TargetName 'Authenticated Users' -TargetType Group -PermissionLevel GpoRead -Replace | Out-Null
    Set-GPPermission -Name $lockdownGpo -TargetName $contractorGroup -TargetType Group -PermissionLevel GpoApply -Replace | Out-Null
    Set-Link $lockdownGpo $servers
    Remove-Link $lockdownGpo $users
    Remove-Link $lockdownGpo $contractorsOu

    # Loopback: a computer setting. Merge keeps the user's normal policy and adds the server's.
    Initialize-Gpo $loopbackGpo 'Turns on loopback processing for shared servers.' | Out-Null
    Set-GPRegistryValue -Name $loopbackGpo -Key $loopbackKey -ValueName 'UserPolicyMode' -Type DWord -Value 1 | Out-Null
    Set-Link $loopbackGpo $servers
    Remove-Link $loopbackGpo $users
    Remove-Link $loopbackGpo $contractorsOu

    $app01 = Get-ADComputer -LDAPFilter '(sAMAccountName=APP01$)'
    if (-not $app01) { throw 'APP01 has no computer account. Check the join-domain Run Command.' }
    if ($app01.DistinguishedName -ne "CN=APP01,$servers") {
        Move-ADObject -Identity $app01.DistinguishedName -TargetPath $servers
    }

    try {
        Invoke-Command -ComputerName APP01 -ArgumentList "CORP\$contractorGroup" -ScriptBlock {
            param($Group)
            if (-not (Get-LocalGroupMember -Group 'Remote Desktop Users' | Where-Object Name -eq $Group)) {
                Add-LocalGroupMember -Group 'Remote Desktop Users' -Member $Group
            }
        }
    } catch {
        Write-Warning "Couldn't add Contractors to Remote Desktop Users on APP01 yet: $($_.Exception.Message)"
    }

    Set-Content -Path $stateFile -Value (@{ Scenario = 0 } | ConvertTo-Json)
    if (-not $SkipRefresh) { Update-App01Policy }
    Write-Output 'Reset complete. Contractors are locked down on APP01.'
}

function Invoke-Break([int]$Number) {
    Reset-Lab -SkipRefresh | Out-Null

    switch ($Number) {
        1 { Remove-Link $loopbackGpo $servers }
        2 {
            Remove-Link $loopbackGpo $servers
            Set-Link $loopbackGpo $contractorsOu
        }
        3 { (Get-GPO -Name $lockdownGpo).GpoStatus = 'UserSettingsDisabled' }
    }

    Set-Content -Path $stateFile -Value (@{ Scenario = $Number } | ConvertTo-Json)
    Update-App01Policy
    Write-Output ''
    Write-Output $tickets[$Number]
    Write-Output ''
    Get-Content $credentialFile
    Write-Output ''
    Write-Output 'Log on to APP01 as the contractor to see the problem, and as CORP\Administrator to investigate.'
    Write-Output 'When you think it''s fixed, run:  C:\Lab\Invoke-Lab.ps1 -Action Verify'
}

function Test-Lab {
    $scenario = 0
    if (Test-Path $stateFile) { $scenario = (Get-Content $stateFile -Raw | ConvertFrom-Json).Scenario }
    if ($scenario) { Write-Output "Checking scenario $scenario." }
    $failed = 0

    $lockdown = Get-GPO -Name $lockdownGpo
    $serverLinks = (Get-GPInheritance -Target $servers).InheritedGpoLinks.DisplayName
    if ($serverLinks -contains $lockdownGpo -and $lockdown.GpoStatus -in 'AllSettingsEnabled', 'ComputerSettingsDisabled') {
        Write-Pass "$lockdownGpo reaches Servers with its user settings enabled."
    } else {
        Write-Fail "$lockdownGpo must reach Servers, and its User Configuration must be enabled. Status: $($lockdown.GpoStatus)."
        Write-Hint 'In GPMC, select the GPO and check its Details tab: GPO Status.'
        $failed++
    }

    $contractorPermission = Get-GPPermission -Name $lockdownGpo -TargetName $contractorGroup -TargetType Group -ErrorAction SilentlyContinue
    $everyonePermission = Get-GPPermission -Name $lockdownGpo -TargetName 'Authenticated Users' -TargetType Group -ErrorAction SilentlyContinue
    if ($contractorPermission.Permission -eq 'GpoApply' -and $everyonePermission.Permission -ne 'GpoApply') {
        Write-Pass 'Only Contractors apply the lockdown. Admins on APP01 keep a normal desktop.'
    } else {
        Write-Fail 'The lockdown must apply to Contractors only, not to everyone who logs on.'
        $failed++
    }

    if (-not ((Get-GPInheritance -Target $users).InheritedGpoLinks.DisplayName -contains $lockdownGpo)) {
        Write-Pass 'The lockdown isn''t linked to user OUs, so contractors keep a normal desktop on other computers.'
    } else {
        Write-Fail 'The lockdown reaches the Users OUs. That locks contractors down on every computer, not just APP01.'
        $failed++
    }

    try {
        $state = Invoke-Command -ComputerName APP01 -ArgumentList $contractor -ScriptBlock {
            param($Contractor)
            gpupdate.exe /target:computer /force /wait:120 | Out-Null
            $mode = (Get-ItemProperty 'HKLM:\Software\Policies\Microsoft\Windows\System' -ErrorAction SilentlyContinue).UserPolicyMode
            $sid = (New-Object System.Security.Principal.NTAccount("CORP\$Contractor")).Translate(
                [System.Security.Principal.SecurityIdentifier]).Value
            $hive = "Registry::HKEY_USERS\$sid"
            $loaded = Test-Path $hive
            [pscustomobject]@{
                Mode           = $mode
                ContractorOn   = $loaded
                NoControlPanel = if ($loaded) { (Get-ItemProperty "$hive\Software\Microsoft\Windows\CurrentVersion\Policies\Explorer" -ErrorAction SilentlyContinue).NoControlPanel }
                DisableCmd     = if ($loaded) { (Get-ItemProperty "$hive\Software\Policies\Microsoft\Windows\System" -ErrorAction SilentlyContinue).DisableCMD }
            }
        }
    } catch {
        Write-Fail "DC01 couldn't reach APP01: $($_.Exception.Message)"
        throw 'Verification stopped. Make sure APP01 is running, then rerun Verify.'
    }

    if ($state.Mode -in 1, 2) {
        $modeName = if ($state.Mode -eq 1) { 'Merge' } else { 'Replace' }
        Write-Pass "APP01 has loopback processing on, in $modeName mode."
    } else {
        Write-Fail 'APP01 doesn''t have loopback processing turned on.'
        Write-Hint 'Loopback is a Computer Configuration setting. It only works in a GPO that APP01 itself processes.'
        $failed++
    }

    if ($state.ContractorOn) {
        if ($state.NoControlPanel -eq 1 -and $state.DisableCmd -in 1, 2) {
            Write-Pass "$contractor's session on APP01 is locked down."
        } else {
            Write-Fail "$contractor is logged on to APP01 but isn't locked down. Sign the contractor out, sign back in, and verify again."
            $failed++
        }
    } else {
        Write-Output "Tip: log on to APP01 as CORP\$contractor before Verify, and it also checks the live session."
    }

    if ($failed -gt 0) { throw "$failed check(s) failed. Keep investigating, then rerun Verify." }
    Write-Pass 'All checks passed. Contractors are locked down on APP01, and only there.'
}

switch ($Action) {
    'Reset'  { Reset-Lab }
    'Break'  { Invoke-Break $Scenario }
    'Verify' { Test-Lab }
}
