# Run with Windows PowerShell. No administrator rights required.
$ErrorActionPreference = 'Stop'
$file = Join-Path $PSScriptRoot '..\WSL-NetBIOS.ps1'
$errors = $null
$ast = [Management.Automation.Language.Parser]::ParseFile((Resolve-Path $file).Path,[ref]$null,[ref]$errors)
if ($errors) { throw ($errors -join ' ') }
$assignment = $ast.Find({param($n) $n -is [Management.Automation.Language.AssignmentStatementAst] -and $n.Left.Extent.Text -eq '$worker'},$true)
$source = $assignment.Right.Extent.Text.Trim()
$guard = [scriptblock]::Create($source.Substring(1,$source.Length-2).Replace('$ports = @(Read-Ports)','$ports = @($bindings)'))

$nicData = [pscustomobject]@{
    Name='vEthernet (WSL)'
    Virtual=$true
    InterfaceDescription='Hyper-V Virtual Ethernet Adapter'
    InterfaceGuid=[guid]::NewGuid().ToString('B')
    ifIndex=10
    Status='Up'
}
$adapters = @($nicData)
$bindings = @('UDP 192.0.2.1:137')
$owner = 4
$processName = 'vmmemWSL'
$state = @{ value=0; writes=0; restarts=0 }
function Get-NetAdapter { $adapters }
function Get-Process { [pscustomobject]@{ProcessName=$processName} }
function Test-Path { $true }
function Get-ItemProperty { [pscustomobject]@{NetbiosOptions=$state.value} }
function New-ItemProperty {
    param($LiteralPath,$Name,$PropertyType,$Value,[switch]$Force)
    if (!$LiteralPath.EndsWith($nicData.InterfaceGuid) -or $Name -ne 'NetbiosOptions' -or $Value -ne 2) { throw 'Unexpected write' }
    $state.value=$Value
    $state.writes++
}
function Get-ItemPropertyValue { $state.value }
function Get-NetIPAddress { [pscustomobject]@{IPAddress='192.0.2.1'} }
function Get-NetTCPConnection {}
function Get-NetUDPEndpoint {
    if (!$state.restarts) { [pscustomobject]@{LocalAddress='192.0.2.1';LocalPort=137;OwningProcess=$owner} }
}
function Start-Sleep {}
function Restart-NetAdapter {
    param($InputObject,$Confirm)
    if ($InputObject -ne $nicData) { throw 'Wrong adapter' }
    $state.restarts++
}

$null = & $guard -Check
if ($state.writes -or $state.restarts) { throw 'Check changed state' }
$nicData.Virtual=$false
$null = & $guard
$nicData.Virtual=$true
$adapters=@($nicData,$nicData)
try { & $guard; throw 'Accepted two adapters' } catch { if ($_.Exception.Message -notlike 'Multiple candidate*') { throw } }
if ($state.writes -or $state.restarts) { throw 'Unsafe target' }
$adapters=@($nicData)
foreach ($processName in 'vmmemWSL','com.docker.backend') {
    if ((& $guard) -notlike 'Deferred*') { throw 'Missing deferral' }
}
$processName='idle'
$owner=100
$null = & $guard
if ($state.restarts -or $state.writes -ne 1) { throw 'Unexpected restart or write' }
$owner=4
$null = & $guard
$null = & $guard
if ($state.restarts -ne 1 -or $state.writes -ne 1) { throw 'Idle retry or idempotency failed' }
'Passed read-only, adapter selection, busy, ownership, idle retry and idempotency checks.'
