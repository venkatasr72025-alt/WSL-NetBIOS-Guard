#requires -Version 5.1
[CmdletBinding()]
param([ValidateSet('Gui','Check','Install','Apply','Remove','TestUI')][string]$Mode='Gui')

$ErrorActionPreference = 'Stop'
$taskName = 'WSL-NetBIOS-Hardening'
$description = 'WSL NetBIOS Guard v1 - disable NetBIOS on WSL virtual Ethernet and refresh only when idle.'
$legacy = 'Apply NetbiosOptions 2 only to the WSL Hyper-V host adapter after boot or WSL switch creation. Does not restart any adapter.'

# This self-contained block is stored in the protected task definition. SYSTEM
# never executes a script from the download directory or the user's profile.
$worker = {
    param([switch]$Check)
    $ErrorActionPreference = 'Stop'
    function Find-WslNic {
        Get-NetAdapter | Where-Object {
            $_.Virtual -and $_.InterfaceDescription -like 'Hyper-V Virtual Ethernet Adapter*' -and
            $_.Name -in 'vEthernet (WSL)','vEthernet (WSL (Hyper-V firewall))'
        }
    }
    function Test-InUse {
        $names = 'vmmemWSL','vmmem','wslhost','wsl','wslrelay','Docker Desktop','com.docker.backend'
        return [bool](Get-Process | Where-Object ProcessName -in $names)
    }
    function Read-Ports {
        $ip = [Net.NetworkInformation.IPGlobalProperties]::GetIPGlobalProperties()
        foreach ($point in $ip.GetActiveTcpListeners()) {
            if ($point.Port -in 137,138,139) { 'TCP ' + $point }
        }
        foreach ($point in $ip.GetActiveUdpListeners()) {
            if ($point.Port -in 137,138,139) { 'UDP ' + $point }
        }
    }
    $nics = @(Find-WslNic)
    $busy = Test-InUse
    $ports = @(Read-Ports)
    $value = $null
    $guid = $null
    if ($nics.Count -eq 1) {
        $nic = $nics[0]
        $guid = ([guid]$nic.InterfaceGuid).ToString('B')
        $path = 'HKLM:\SYSTEM\CurrentControlSet\Services\NetBT\Parameters\Interfaces\Tcpip_' + $guid
        if (Test-Path -LiteralPath $path) {
            $value = (Get-ItemProperty -LiteralPath $path).NetbiosOptions
        }
    }
    if ($Check) {
        return [pscustomobject]@{
            Adapter = ($nics.Name -join ', ')
            Guid = $guid
            NetbiosOptions = $value
            Busy = $busy
            Endpoints = $ports
        }
    }
    if (!$nics.Count) { return 'No matching adapter' }
    if ($nics.Count -ne 1) { throw 'Multiple candidate adapters. No change made.' }
    if (!(Test-Path -LiteralPath $path)) { throw 'NetBT interface key is not ready.' }
    if ($value -ne 2) {
        New-ItemProperty -LiteralPath $path -Name NetbiosOptions -PropertyType DWord -Value 2 -Force | Out-Null
    }
    if ((Get-ItemPropertyValue -LiteralPath $path -Name NetbiosOptions) -ne 2) { throw 'Registry verification failed.' }
    if (!$ports.Count) { return 'Setting verified. No monitored sockets.' }

    # Only a System-owned NetBIOS binding on this adapter warrants a reset.
    function Test-WslBinding {
        $addresses = @(Get-NetIPAddress -InterfaceIndex $nic.ifIndex -AddressFamily IPv4 | ForEach-Object IPAddress)
        $tcp = Get-NetTCPConnection -State Listen | Where-Object LocalPort -eq 139
        $udp = Get-NetUDPEndpoint | Where-Object LocalPort -in 137,138
        return [bool](@($tcp) + @($udp) | Where-Object {
            $_.OwningProcess -eq 4 -and $_.LocalAddress -in $addresses
        })
    }
    if (!(Test-WslBinding)) { return 'No System NetBIOS binding on WSL. Check other adapters separately.' }
    if ($busy -or (Test-InUse)) { return 'Deferred while WSL or Docker is active.' }
    Start-Sleep -Seconds 3
    $current = @(Find-WslNic)
    if ($current.Count -ne 1 -or $current[0].InterfaceGuid -ne $guid -or $current[0].Status -ne 'Up') {
        throw 'Adapter changed or is down. Refresh skipped.'
    }
    if (Test-InUse) { return 'Deferred while WSL or Docker is active.' }
    Restart-NetAdapter -InputObject $current[0] -Confirm:$false
    Start-Sleep -Seconds 5
    if ((Get-NetAdapter -Name $nic.Name).Status -ne 'Up' -or (Test-WslBinding)) {
        throw 'Refresh finished without a verified clean WSL adapter.'
    }
    'Refreshed the idle WSL adapter. System NetBIOS bindings are clear.'
}

function Get-GuardTask {
    Get-ScheduledTask -TaskPath '\' | Where-Object TaskName -eq $taskName
}

function Install-GuardTask {
    $old = Get-GuardTask
    if ($old -and $old.Description -notin $description,$legacy) { throw 'A different task uses this name.' }
    if ($old.State -eq 'Running') { throw 'Wait for the current task to finish.' }
    $trigger = New-CimInstance -CimClass (Get-CimClass -Namespace Root/Microsoft/Windows/TaskScheduler -ClassName MSFT_TaskEventTrigger) -ClientOnly
    $trigger.Enabled = $true
    $trigger.Delay = 'PT5S'
    $trigger.Subscription = @'
<QueryList><Query Id="0"><Select Path="System">*[System[Provider[@Name='Microsoft-Windows-Hyper-V-VmSwitch'] and (EventID=7 or EventID=9 or EventID=67)] and EventData[Data='WSL (Hyper-V firewall)' or Data='WSL']]</Select></Query></QueryList>
'@
    $boot = New-ScheduledTaskTrigger -AtStartup
    $retry = New-ScheduledTaskTrigger -Once -At (Get-Date).AddMinutes(5) -RepetitionInterval (New-TimeSpan -Minutes 5)
    $exe = "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe"
    $argsText = '-NoProfile -NonInteractive -Command "& {' + $worker.ToString() + '}"'
    $action = New-ScheduledTaskAction -Execute $exe -Argument $argsText
    $settings = New-ScheduledTaskSettingsSet -MultipleInstances IgnoreNew -StartWhenAvailable -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit (New-TimeSpan -Minutes 2)
    Register-ScheduledTask -TaskName $taskName -TaskPath '\' -Action $action -Trigger @($trigger,$boot,$retry) -Settings $settings -User SYSTEM -RunLevel Highest -Description $description -Force | Out-Null
    $saved = Get-GuardTask
    if ($saved.Triggers.Count -ne 3 -or $saved.Actions[0].Arguments.Replace("`r",'') -ne $argsText.Replace("`r",'')) {
        throw 'Task verification failed. Check Task Scheduler.'
    }
    Start-ScheduledTask -InputObject $saved
}

function Test-Administrator {
    $principal = [Security.Principal.WindowsPrincipal]::new([Security.Principal.WindowsIdentity]::GetCurrent())
    $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Get-Report {
    $state = & $worker -Check
    $automation = 'Run as administrator to inspect'
    if (Test-Administrator) {
        $task = Get-GuardTask
        $automation = 'Not installed'
        if ($task) {
            $kind = if ($task.Description -eq $description) { 'Guard' } elseif ($task.Description -eq $legacy) { 'Legacy' } else { 'Other task' }
            $info = Get-ScheduledTaskInfo -InputObject $task
            $automation = "$kind / $($task.State) / result $($info.LastTaskResult)"
        }
    }
    $state | Add-Member NoteProperty Automation $automation
    $state | Add-Member NoteProperty Checked (Get-Date -Format 'yyyy-MM-dd HH:mm:ss')
    $state
}

function Invoke-GuardChange([string]$Operation) {
    if (!(Test-Administrator)) { throw 'Open Windows PowerShell as administrator for this operation.' }
    switch ($Operation) {
        'Apply' { & $worker }
        'Install' { Install-GuardTask; 'Scheduled task installed and started.' }
        'Remove' {
            $task = Get-GuardTask
            if (!$task -or $task.Description -ne $description) { throw 'No matching Guard task. No change made.' }
            if ($task.State -eq 'Running') { throw 'Wait for the current task to finish.' }
            Unregister-ScheduledTask -InputObject $task -Confirm:$false
            'Removed the task. Existing adapter settings are unchanged.'
        }
    }
}
if ($Mode -eq 'Check') { Get-Report; return }
if ($Mode -in 'Install','Apply','Remove') { Invoke-GuardChange $Mode; return }
if ([Threading.Thread]::CurrentThread.ApartmentState -ne 'STA') { throw 'Start Windows PowerShell with -STA.' }
Add-Type -AssemblyName PresentationFramework,PresentationCore,WindowsBase
[xml]$layout = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
 Title="WSL NetBIOS Guard" Width="828" Height="740" MinWidth="720" MinHeight="510"
 WindowStartupLocation="CenterScreen" Background="#F0F4F7" FontFamily="Segoe UI" Foreground="#193443" FontSize="14">
 <Window.Resources>
  <Style TargetType="Button">
   <Setter Property="Background" Value="#FFFFFF"/>
   <Setter Property="BorderBrush" Value="#B5C8D2"/>
   <Setter Property="Padding" Value="16,9"/>
   <Setter Property="Cursor" Value="Hand"/>
   <Setter Property="Margin" Value="0,0,9,4"/>
   <Setter Property="FontWeight" Value="SemiBold"/>
  </Style>
  <Style TargetType="TextBlock"><Setter Property="TextWrapping" Value="Wrap"/></Style>
  <Style TargetType="Border" x:Key="Panel" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml">
   <Setter Property="CornerRadius" Value="8"/><Setter Property="Background" Value="White"/>
   <Setter Property="Padding" Value="20,16"/><Setter Property="Margin" Value="0,0,0,13"/>
  </Style>
 </Window.Resources>
 <ScrollViewer VerticalScrollBarVisibility="Auto">
  <StackPanel Margin="28,22">
   <DockPanel Margin="0,0,0,16">
    <Button Name="Refresh" DockPanel.Dock="Right" VerticalAlignment="Center" Content="Check again"/>
    <StackPanel>
     <TextBlock FontWeight="SemiBold" FontSize="27" Text="WSL NetBIOS Guard"/>
     <TextBlock Name="Time" Foreground="#496879"/>
    </StackPanel>
   </DockPanel>
   <Border Style="{StaticResource Panel}" Background="#153749">
    <StackPanel>
     <TextBlock Foreground="#A9D6DE" FontSize="12" FontWeight="Bold" Text="WINDOWS HOST    /    PORTS 137, 138 AND 139"/>
     <TextBlock Name="Headline" FontSize="22" Foreground="White" FontWeight="SemiBold" Margin="0,5"/>
     <TextBlock Name="Sockets" FontFamily="Consolas" Foreground="#D0EDF4"/>
    </StackPanel>
   </Border>
   <Border Style="{StaticResource Panel}">
    <StackPanel>
     <TextBlock Name="Adapter" FontSize="17" FontWeight="SemiBold"/>
     <TextBlock Name="Guid" Foreground="#526F7F" FontSize="13" Margin="0,3,0,13"/>
     <Grid>
      <Grid.ColumnDefinitions><ColumnDefinition Width="*"/><ColumnDefinition Width="*"/><ColumnDefinition Width="1.45*"/></Grid.ColumnDefinitions>
      <StackPanel><TextBlock Foreground="#526F7F" Text="Saved NetBIOS setting"/><TextBlock Name="Setting" FontWeight="SemiBold"/></StackPanel>
      <StackPanel Grid.Column="1"><TextBlock Foreground="#526F7F" Text="WSL or Docker"/><TextBlock Name="Activity" FontWeight="SemiBold"/></StackPanel>
      <StackPanel Grid.Column="2"><TextBlock Foreground="#526F7F" Text="Scheduled task"/><TextBlock Name="Task" FontWeight="SemiBold"/></StackPanel>
     </Grid>
    </StackPanel>
   </Border>
   <Border Style="{StaticResource Panel}">
    <StackPanel>
     <TextBlock FontSize="17" FontWeight="SemiBold" Text="Adapter protection"/>
     <TextBlock Margin="0,5,0,13" Text="Disable NetBIOS on the WSL adapter. If Windows still has a NetBIOS socket there, Guard waits until WSL and Docker are idle before refreshing the adapter. Automatic checks run at boot, on WSL network events and every five minutes."/>
     <WrapPanel>
      <Button Name="Apply" Content="Apply once" Background="#006E68" BorderBrush="#006E68" Foreground="White"/>
      <Button Name="Install" Content="Install automatic task"/>
      <Button Name="Remove" Content="Remove task"/>
     </WrapPanel>
     <TextBlock Name="Hint" Foreground="#526F7F" Margin="0,6,0,0"/>
    </StackPanel>
   </Border>
   <TextBlock Name="Result" FontWeight="SemiBold" Margin="0,0,0,12"/>
   <WrapPanel><Button Name="Copy" Content="Copy local report"/><Button Name="Admin" Content="Open as administrator"/></WrapPanel>
   <TextBlock Foreground="#536F80" FontSize="12" Margin="0,6,0,0" Text="Checks local bindings only. This tool does not change firewall policy, remove networks or stop running workloads."/>
  </StackPanel>
 </ScrollViewer>
</Window>
'@


$window = [Windows.Markup.XamlReader]::Load([Xml.XmlNodeReader]::new($layout))
$scriptFile = $PSCommandPath
$admin = Test-Administrator
$window.FindName('Admin').IsEnabled = !$admin
function Update-View {
    $window.FindName('Copy').IsEnabled = $false
    foreach ($name in 'Apply','Install','Remove') { $window.FindName($name).IsEnabled = $false }
    try {
        $report = Get-Report
        $window.FindName('Time').Text = 'Last checked   ' + $report.Checked
        $window.FindName('Headline').Text = if ($report.Endpoints.Count) { 'Local bindings detected' } else { 'No TCP listeners or UDP bindings detected' }
        $window.FindName('Sockets').Text = if ($report.Endpoints.Count) { $report.Endpoints -join '    ' } else { 'TCP and UDP checked across all Windows interfaces' }
        $window.FindName('Adapter').Text = if ($report.Adapter) { $report.Adapter } else { 'No supported WSL adapter detected' }
        $window.FindName('Guid').Text = if ($report.Guid) { $report.Guid } else { 'Apply requires exactly one supported adapter.' }
        $window.FindName('Setting').Text = switch ([string]$report.NetbiosOptions) {
            '2' { 'Disabled' }
            '1' { 'Enabled' }
            '0' { 'DHCP default' }
            default { 'Unknown' }
        }
        $window.FindName('Activity').Text = if ($report.Busy) { 'Activity detected' } else { 'Appears idle' }
        $window.FindName('Task').Text = $report.Automation
        $window.FindName('Hint').Text = if (!$admin) { 'Read-only view. Open as administrator to make changes.' } else { 'Removing the task preserves the saved setting.' }
        $window.FindName('Apply').IsEnabled = $admin -and $report.Guid
        $window.FindName('Install').IsEnabled = $admin -and $report.Automation -notlike 'Other task*'
        $window.FindName('Remove').IsEnabled = $admin -and $report.Automation -like 'Guard /*'
        $FormatEnumerationLimit = -1
        $window.FindName('Copy').Tag = ($report | Format-List | Out-String -Width 200).Trim()
        $window.FindName('Copy').IsEnabled = $true
    } catch {
        foreach ($name in 'Time','Sockets','Adapter','Guid','Setting','Activity','Task','Hint') { $window.FindName($name).Text = '' }
        $window.FindName('Headline').Text = 'Check failed'
        $window.FindName('Result').Text = $_.Exception.Message
    }
}
$window.FindName('Refresh').Add_Click({ $window.FindName('Result').Text = ''; Update-View })
$window.FindName('Copy').Add_Click({
    try {
        [Windows.Clipboard]::SetText($window.FindName('Copy').Tag)
        $window.FindName('Result').Text = 'Report copied. Review local addresses and identifiers before sharing.'
    } catch { $window.FindName('Result').Text = $_.Exception.Message }
})
$window.FindName('Admin').Add_Click({
    try {
        Start-Process -FilePath "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe" -Verb RunAs -WindowStyle Hidden -ArgumentList ('-NoProfile -STA -File "' + $scriptFile + '"')
    } catch { $window.FindName('Result').Text = $_.Exception.Message }
})
foreach ($name in 'Apply','Install','Remove') {
    $window.FindName($name).Add_Click({
        param($sender,$eventArgs)
        $question = switch ($sender.Name) {
            'Install' { 'Install or replace the Guard task as SYSTEM and apply now? It can restart the WSL adapter when it appears idle. This can briefly interrupt networking.' }
            'Apply' { 'Disable NetBIOS on the WSL adapter now? If it appears idle, it may restart and briefly interrupt networking. A deferred refresh needs another check by the task or another Apply.' }
            'Remove' { 'Remove the automatic task? The current adapter setting will remain unchanged.' }
        }
        if ([Windows.MessageBox]::Show($window,$question,$sender.Content,'YesNo','Warning','No') -ne 'Yes') { return }
        try {
            $window.Cursor = [Windows.Input.Cursors]::Wait
            $window.FindName('Result').Text = (Invoke-GuardChange $sender.Name | Out-String).Trim()
        } catch { $window.FindName('Result').Text = $_.Exception.Message }
        finally { $window.Cursor = $null; Update-View }
    })
}
Update-View
if ($Mode -eq 'TestUI') { return $window }
[void]$window.ShowDialog()
