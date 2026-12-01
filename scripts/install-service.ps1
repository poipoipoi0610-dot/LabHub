#Requires -Version 5.1
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [ValidateSet('agent', 'hub')]
    [string]$Role,
    [string]$Binary,
    [string]$Config,
    [switch]$Uninstall
)
$ErrorActionPreference = 'Stop'
$marker = 'Managed by LabHub installer v1'
$taskName = "LabHub-$Role"
$stateDir = Join-Path $env:LOCALAPPDATA "LabHub\$Role"
$identity = [Security.Principal.WindowsIdentity]::GetCurrent()
$existing = Get-ScheduledTask -TaskName $taskName -TaskPath '\' -ErrorAction SilentlyContinue
if ($existing -and $existing.Description -ne $marker) {
    throw "Refusing to replace an unmanaged task: $taskName"
}
if ($existing) {
    $principalId = $existing.Principal.UserId
    try {
        if ($principalId -like 'S-1-*') {
            $principalSid = [Security.Principal.SecurityIdentifier]$principalId
        } else {
            $principalSid = ([Security.Principal.NTAccount]::new($principalId)).Translate([Security.Principal.SecurityIdentifier])
        }
    } catch {
        throw "Unable to verify the owner of the existing task: $taskName"
    }
    if ($principalSid.Value -ne $identity.User.Value) {
        throw "Refusing to change another user's task: $taskName"
    }
}
if ($Uninstall) {
    if ($existing) {
        Stop-ScheduledTask -TaskName $taskName -TaskPath '\' -ErrorAction SilentlyContinue
        Unregister-ScheduledTask -TaskName $taskName -TaskPath '\' -Confirm:$false
    }
    Write-Host "Task removed. Private files retained at: $stateDir"
    exit 0
}
foreach ($path in @($Binary, $Config)) {
    if (-not $path -or -not [IO.Path]::IsPathRooted($path) -or -not (Test-Path -LiteralPath $path -PathType Leaf)) {
        throw 'Provide absolute paths to the LabHub executable and configuration file.'
    }
    if ($path.Contains('"') -or $path.Contains("`n") -or $path.Contains("`r")) {
        throw 'Quotes and newlines in paths are unsupported.'
    }
}
$binaryPath = (Resolve-Path -LiteralPath $Binary).ProviderPath
$configPath = (Resolve-Path -LiteralPath $Config).ProviderPath
if ((Test-Path -LiteralPath $stateDir) -and -not (Test-Path -LiteralPath (Join-Path $stateDir '.managed-by-labhub'))) {
    throw "Refusing to overwrite an unmanaged directory: $stateDir"
}
New-Item -Path $stateDir -ItemType Directory -Force | Out-Null
# Keep credentials readable only by the current account and LocalSystem.
$acl = New-Object Security.AccessControl.DirectorySecurity
$acl.SetAccessRuleProtection($true, $false)
foreach ($sid in @($identity.User, [Security.Principal.SecurityIdentifier]'S-1-5-18')) {
    $rule = New-Object Security.AccessControl.FileSystemAccessRule($sid, 'FullControl', 'ContainerInherit,ObjectInherit', 'None', 'Allow')
    $acl.AddAccessRule($rule)
}
Set-Acl -LiteralPath $stateDir -AclObject $acl
Set-Content -LiteralPath (Join-Path $stateDir '.managed-by-labhub') -Value $marker -Encoding UTF8
$stageDir = Join-Path $stateDir ([guid]::NewGuid().ToString('N'))
New-Item -Path $stageDir -ItemType Directory | Out-Null
try {
    Copy-Item -LiteralPath $binaryPath -Destination (Join-Path $stageDir 'labhub.exe')
    Copy-Item -LiteralPath $configPath -Destination (Join-Path $stageDir 'config.json')
    if ($existing) {
        Stop-ScheduledTask -TaskName $taskName -TaskPath '\'
        for ($attempt = 0; $attempt -lt 50; $attempt++) {
            if ((Get-ScheduledTask -TaskName $taskName -TaskPath '\').State -ne 'Running') { break }
            Start-Sleep -Milliseconds 100
        }
        if ((Get-ScheduledTask -TaskName $taskName -TaskPath '\').State -eq 'Running') {
            throw "The existing $taskName task did not stop; its installed files were left unchanged."
        }
    }
    $installedBinary = Join-Path $stateDir 'labhub.exe'
    $installedConfig = Join-Path $stateDir 'config.json'
    Move-Item -LiteralPath (Join-Path $stageDir 'labhub.exe') -Destination $installedBinary -Force
    Move-Item -LiteralPath (Join-Path $stageDir 'config.json') -Destination $installedConfig -Force
    $action = New-ScheduledTaskAction -Execute $installedBinary -Argument "$Role --config `"$installedConfig`"" -WorkingDirectory $stateDir
    $trigger = New-ScheduledTaskTrigger -AtLogOn -User $identity.Name
    $principal = New-ScheduledTaskPrincipal -UserId $identity.Name -LogonType Interactive -RunLevel Limited
    $settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -RestartCount 3 -RestartInterval (New-TimeSpan -Minutes 1) -ExecutionTimeLimit ([TimeSpan]::Zero) -MultipleInstances IgnoreNew
    Register-ScheduledTask -TaskName $taskName -TaskPath '\' -Action $action -Trigger $trigger -Principal $principal -Settings $settings -Description $marker -Force:([bool]$existing) | Out-Null
    Start-ScheduledTask -TaskName $taskName -TaskPath '\'
    Write-Host "Started $taskName. It starts when this Windows account logs in."
    Write-Host "Installed configuration: $installedConfig"
    Write-Host 'Future pairing or configuration changes must update this installed copy.'
} finally {
    Remove-Item -LiteralPath $stageDir -Recurse -Force
}
