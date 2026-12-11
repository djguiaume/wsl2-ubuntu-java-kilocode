# Dot-sourced by the tests. Where the ScheduledTasks module does not exist (PowerShell on Linux),
# defines minimal global stand-ins so that Pester can mock Register-ScheduledTask and friends.
# The New-* stand-ins return objects with the same property names as the real CIM objects.
# Returns the names of the functions created (remove them in AfterAll).
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', '', Justification = 'Stand-ins declare the parameters of the real cmdlets so that Pester mocks can bind them.')]
param()
$stubs = [ordered]@{
    'New-ScheduledTaskAction' = { [CmdletBinding()] param([string]$Execute, [string]$Argument) [pscustomobject]@{ Execute = $Execute; Arguments = $Argument } }
    'New-ScheduledTaskTrigger' = { [CmdletBinding()] param([switch]$Daily, [switch]$AtLogOn, [datetime]$At, [string]$User) [pscustomobject]@{ Daily = [bool]$Daily; AtLogOn = [bool]$AtLogOn; At = $At; User = $User } }
    'New-ScheduledTaskPrincipal' = { [CmdletBinding()] param([string]$UserId, [string]$LogonType, [string]$RunLevel) [pscustomobject]@{ UserId = $UserId; LogonType = $LogonType; RunLevel = $RunLevel } }
    'New-ScheduledTaskSettingsSet' = { [CmdletBinding()] param([switch]$StartWhenAvailable, [switch]$AllowStartIfOnBatteries, [switch]$DontStopIfGoingOnBatteries, [timespan]$ExecutionTimeLimit, [string]$MultipleInstances) [pscustomobject]@{ ExecutionTimeLimit = $ExecutionTimeLimit; MultipleInstances = $MultipleInstances } }
    'Register-ScheduledTask' = { [CmdletBinding()] param([string]$TaskName, [string]$TaskPath, $Action, $Trigger, $Principal, $Settings, [string]$Description, [switch]$Force) throw ('stub, mock it: ' + $TaskName) }
    'Get-ScheduledTask' = { [CmdletBinding()] param([string]$TaskName, [string]$TaskPath) $null = $TaskName, $TaskPath }
    'Unregister-ScheduledTask' = { [CmdletBinding(SupportsShouldProcess = $true)] param([string]$TaskName, [string]$TaskPath) throw ('stub, mock it: ' + $TaskName + $TaskPath) }
}
$created = @()
foreach ($n in $stubs.Keys) {
    if (-not (Get-Command $n -ErrorAction SilentlyContinue)) {
        Set-Item -Path ('function:global:' + $n) -Value $stubs[$n]
        $created += $n
    }
}
$created
