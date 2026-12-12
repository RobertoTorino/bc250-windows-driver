# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
# The project's dashboard: one window with a tile for each tool of the project. A tile runs the same command as the
# build's menu (build.ps1 -Menu), which stays. dashboard.cmd starts this script on a double-click:
#   pwsh -File tools\dashboard.ps1
#       opens the window. It needs Windows and PowerShell 7, and nothing else is installed for it.
#   pwsh -File tools\dashboard.ps1 -List
#       opens no window: lists the tiles with their commands, and checks that every file a tile names is there and
#       that the window's description is well-formed. It runs on every system, so the tests run it.
# A tile is one of three kinds:
#   pane      the command runs hidden, and its lines show in the window's log as they come. One at a time.
#   console   the command runs in a console window of its own: it asks a question, or it runs until it is closed.
#   open      a folder or a file opens.
# The dashboard itself changes nothing. It reads no settings and keeps none.
param([string]$Root = '', [switch]$List)
$ErrorActionPreference = 'Stop'
$Repo = Split-Path -Parent $PSScriptRoot
# The build's folders are beside the repository, as build.ps1 has them: its $Root, $Work and the bundle in $Out.
if (-not $Root) { $Root = Split-Path -Parent $Repo }
$Work = Join-Path $Root 'scratch\bc250-windows-driver'
$Bundle = Join-Path $Work 'out\bundle'
# The venv's Python when the project has one, as the release's checks use it. Otherwise the one on the PATH, as the
# build's menu does.
$Venv = Join-Path $Repo '.venv-windows\Scripts\python.exe'
$Python = if (Test-Path -LiteralPath $Venv) { $Venv } else { 'python' }

function New-Step([string]$File, [string[]]$Arguments) { @{ File = $File; Arguments = $Arguments } }
$build = @('-NoProfile', '-File', 'build.ps1', '-Root', $Root)
# Files: what the tile needs in the repository, for -List. Venv: the tile needs the project's venv.
$Tiles = @(
  @{ Group = 'Build'; Title = 'Check what the build needs'; Text = 'Lists each part, and whether it is there'; Kind = 'pane'
     Files = @('build.ps1'); Steps = @((New-Step 'pwsh' ($build + '-Check'))) },
  @{ Group = 'Build'; Title = 'Check the patches only'; Text = 'Applies the patches, and builds nothing'; Kind = 'pane'
     Files = @('build.ps1'); Steps = @((New-Step 'pwsh' ($build + '-PatchesOnly'))) },
  @{ Group = 'Build'; Title = 'Build'; Text = 'Makes the package and the bundle'; Kind = 'pane'
     Files = @('build.ps1'); Steps = @((New-Step 'pwsh' $build)) },
  @{ Group = 'Build'; Title = 'Open the bundle folder'; Text = 'The folder that goes to the board'; Kind = 'open'
     Files = @(); Folder = $Bundle; Missing = 'there is no bundle yet' },

  @{ Group = 'Checks'; Title = 'Check the rules'; Text = 'The repository''s own rules'; Kind = 'pane'
     Files = @('tools\check_repo.py'); Steps = @((New-Step $Python @('-B', 'tools\check_repo.py'))) },
  @{ Group = 'Checks'; Title = 'Check the scripts'; Text = 'Every script parses, in both PowerShells'; Kind = 'pane'
     Files = @('tools\check-scripts.ps1')
     Steps = @((New-Step 'powershell' @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', 'tools\check-scripts.ps1')),
               (New-Step 'pwsh' @('-NoProfile', '-File', 'tools\check-scripts.ps1'))) },
  @{ Group = 'Checks'; Title = 'Run the tests'; Text = 'The tests in tools\tests'; Kind = 'pane'; Venv = $true
     Files = @('tools\tests'); Steps = @((New-Step $Python @('-B', '-m', 'pytest', 'tools\tests', '-q', '-p', 'no:cacheprovider'))) },
  @{ Group = 'Checks'; Title = 'Check the text and grammar'; Text = 'The writing rules and LanguageTool'; Kind = 'pane'
     Files = @('tools\text_check.py'); Steps = @((New-Step $Python @('-B', 'tools\text_check.py'))) },

  @{ Group = 'Dependencies'; Title = 'Check the dependencies'; Text = 'There, newer, upstream, vulnerabilities'; Kind = 'pane'
     Files = @('tools\check_deps.py'); Steps = @((New-Step $Python @('-B', 'tools\check_deps.py', '--all'))) },
  @{ Group = 'Dependencies'; Title = 'Check upstream'; Text = 'What its new release changed'; Kind = 'pane'
     Files = @('tools\check_deps.py'); Steps = @((New-Step $Python @('-B', 'tools\check_deps.py', '--upstream'))) },

  @{ Group = 'Release'; Title = 'Commit and push'; Text = 'After the checks, then waits for CI'; Kind = 'console'
     Files = @('tools\release.ps1'); Script = 'tools\release.ps1'; Action = 'push' },
  @{ Group = 'Release'; Title = 'Release'; Text = 'Tags this commit and publishes it'; Kind = 'console'
     Files = @('tools\release.ps1'); Script = 'tools\release.ps1'; Action = 'release' },

  @{ Group = 'Wiki and files'; Title = 'View the wiki'; Text = 'On this computer, in the browser'; Kind = 'console'
     Files = @('tools\wiki.ps1'); Script = 'tools\wiki.ps1'; Action = '' },
  @{ Group = 'Wiki and files'; Title = 'Open the CHANGELOG'; Text = 'Every change, newest first'; Kind = 'open'
     Files = @('CHANGELOG'); Document = (Join-Path $Repo 'CHANGELOG') },
  @{ Group = 'Wiki and files'; Title = 'Open the repository folder'; Text = 'The project''s own files'; Kind = 'open'
     Files = @(); Folder = $Repo; Missing = 'the folder is gone' },
  @{ Group = 'Wiki and files'; Title = 'Open the build''s folder'; Text = 'The source, and what the build made'; Kind = 'open'
     Files = @(); Folder = $Work; Missing = 'there is no build folder yet' }
)

# The window. Every color is one of the wiki's (docs\stylesheets\wiki.css).
$Xaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="bc250-windows-driver" Width="1180" Height="880" MinWidth="900" MinHeight="560"
        Background="#002451" Foreground="#FFFFFF" FontFamily="Segoe UI" FontSize="13"
        WindowStartupLocation="CenterScreen">
  <Window.Resources>
    <Style x:Key="Tile" TargetType="Button">
      <Setter Property="Width" Value="236"/>
      <Setter Property="Height" Value="62"/>
      <Setter Property="Margin" Value="0,0,10,10"/>
      <Setter Property="Foreground" Value="#FFFFFF"/>
      <Setter Property="HorizontalContentAlignment" Value="Left"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border x:Name="Edge" Background="#001C40" BorderBrush="#404F7D" BorderThickness="1" CornerRadius="8" Padding="12,6">
              <ContentPresenter VerticalAlignment="Center" HorizontalAlignment="Left"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsKeyboardFocused" Value="True">
                <Setter TargetName="Edge" Property="BorderBrush" Value="#BBDAFF"/>
              </Trigger>
              <Trigger Property="IsMouseOver" Value="True">
                <Setter TargetName="Edge" Property="BorderBrush" Value="#99FFFF"/>
                <Setter TargetName="Edge" Property="Background" Value="#00346E"/>
              </Trigger>
              <Trigger Property="IsEnabled" Value="False">
                <Setter Property="Opacity" Value="0.45"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
    <Style x:Key="Pill" TargetType="Button">
      <Setter Property="Foreground" Value="#BBDAFF"/>
      <Setter Property="FontWeight" Value="Bold"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border x:Name="Edge" Background="Transparent" BorderBrush="#BBDAFF" BorderThickness="1" CornerRadius="15" Padding="18,5">
              <ContentPresenter VerticalAlignment="Center" HorizontalAlignment="Center"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True">
                <Setter TargetName="Edge" Property="Background" Value="#99FFFF"/>
                <Setter TargetName="Edge" Property="BorderBrush" Value="#99FFFF"/>
                <Setter Property="Foreground" Value="#001733"/>
              </Trigger>
              <Trigger Property="IsEnabled" Value="False">
                <Setter Property="Opacity" Value="0.35"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
  </Window.Resources>
  <Grid>
    <Grid.RowDefinitions>
      <RowDefinition Height="Auto"/>
      <RowDefinition Height="*"/>
      <RowDefinition Height="Auto"/>
    </Grid.RowDefinitions>
    <Border Grid.Row="0" Background="#001126" Padding="24,14">
      <StackPanel>
        <TextBlock Text="bc250-windows-driver" FontSize="24" FontWeight="ExtraBold"/>
        <TextBlock Text="The project's tools, one on each tile." Foreground="#B8FFFFFF" Margin="0,2,0,0"/>
      </StackPanel>
    </Border>
    <Grid Grid.Row="1">
      <Grid.ColumnDefinitions>
        <ColumnDefinition Width="530"/>
        <ColumnDefinition Width="*"/>
      </Grid.ColumnDefinitions>
      <ScrollViewer Grid.Column="0" VerticalScrollBarVisibility="Auto" HorizontalScrollBarVisibility="Disabled" Padding="24,8,4,8">
        <StackPanel x:Name="Tiles"/>
      </ScrollViewer>
      <Border Grid.Column="1" Background="#001126" BorderBrush="#404F7D" BorderThickness="1" CornerRadius="8" Margin="8,16,24,16">
        <TextBox x:Name="Log" IsReadOnly="True" Background="Transparent" Foreground="#FFFFFF" BorderThickness="0"
                 FontFamily="Cascadia Mono, Consolas" FontSize="12.5" Padding="10" TextWrapping="NoWrap"
                 VerticalScrollBarVisibility="Auto" HorizontalScrollBarVisibility="Auto"/>
      </Border>
    </Grid>
    <Border Grid.Row="2" Background="#001733" Padding="24,10">
      <DockPanel>
        <Button x:Name="Stop" DockPanel.Dock="Right" Style="{StaticResource Pill}" Content="Stop" IsEnabled="False"/>
        <TextBlock x:Name="Status" Text="Ready" VerticalAlignment="Center" TextTrimming="CharacterEllipsis"/>
      </DockPanel>
    </Border>
  </Grid>
</Window>
'@
$Names = 'Tiles', 'Log', 'Status', 'Stop'    # the parts of the window this script fills or reads

function Get-Shown($Tile) {
  # The command of a tile, as one line.
  if ($Tile.Kind -eq 'pane') { return ($Tile.Steps | ForEach-Object { "$($_.File) $($_.Arguments -join ' ')" }) -join '  then  ' }
  if ($Tile.Kind -eq 'console') { return ("pwsh -NoProfile -File $($Tile.Script) $($Tile.Action)").TrimEnd() }
  if ($Tile.Document) { return $Tile.Document }
  return $Tile.Folder
}

if ($List) {
  $bad = 0
  foreach ($t in $Tiles) {
    "$($t.Group) | $($t.Title) | $($t.Kind) | $(Get-Shown $t)"
    foreach ($f in $t.Files) {
      $path = Join-Path $Repo $f.Replace('\', [IO.Path]::DirectorySeparatorChar)
      if (-not (Test-Path -LiteralPath $path)) { "  MISSING: $f"; $bad++ }
    }
  }
  try {
    $doc = [xml]$Xaml
    $found = @($doc.SelectNodes('//@*[local-name()="Name"]') | ForEach-Object { $_.Value })
    foreach ($n in $Names) { if ($found -notcontains $n) { "  MISSING in the window: $n"; $bad++ } }
  } catch { "  the window's description is not well-formed: $($_.Exception.Message)"; $bad++ }
  "$($Tiles.Count) tiles, $bad problems"
  if ($bad) { exit 1 }
  return
}

if ($PSVersionTable.PSVersion.Major -lt 7) { 'The dashboard needs PowerShell 7: pwsh -File tools\dashboard.ps1'; exit 1 }
if (-not $IsWindows) { 'The dashboard needs Windows. On another system, use: pwsh -File tools/dashboard.ps1 -List'; exit 1 }
if ([Threading.Thread]::CurrentThread.GetApartmentState() -ne 'STA') { 'The dashboard needs a single-threaded PowerShell: start it with pwsh -STA'; exit 1 }
Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase
$Window = [Windows.Markup.XamlReader]::Parse($Xaml)
$Ui = @{}
foreach ($n in $Names) { $Ui[$n] = $Window.FindName($n) }
$Brushes = [Windows.Media.BrushConverter]::new()
$script:Job = $null          # the pane tile that runs now, with its process and what is still to read
$script:PaneButtons = @()    # the tiles that are off while one of them runs

function Add-Line([string]$Text) {
  # The log keeps its last part: a long build would otherwise slow the window down.
  if ($Ui.Log.Text.Length -gt 600000) { $Ui.Log.Text = $Ui.Log.Text.Substring(200000) }
  $Ui.Log.AppendText($Text + "`r`n")
  $Ui.Log.ScrollToEnd()
}
function Set-Running([bool]$Running) {
  foreach ($b in $script:PaneButtons) { $b.IsEnabled = -not $Running }
  $Ui.Stop.IsEnabled = $Running
}

function Start-Step {
  $job = $script:Job
  $step = $job.Tile.Steps[$job.Index]
  Add-Line "> $($step.File) $($step.Arguments -join ' ')"
  $info = [Diagnostics.ProcessStartInfo]::new($step.File)
  foreach ($a in $step.Arguments) { $info.ArgumentList.Add($a) }
  $info.WorkingDirectory = $Repo
  $info.UseShellExecute = $false
  $info.CreateNoWindow = $true
  $info.RedirectStandardInput = $true
  $info.RedirectStandardOutput = $true
  $info.RedirectStandardError = $true
  # Python writes UTF-8 when it is told to. PowerShell writes in the console's encoding.
  $encoding = [Console]::OutputEncoding
  if ($step.File -eq $Python) {
    $info.Environment['PYTHONUTF8'] = '1'
    $info.Environment['PYTHONUNBUFFERED'] = '1'
    $encoding = [Text.UTF8Encoding]::new($false)
  }
  $info.StandardOutputEncoding = $encoding
  $info.StandardErrorEncoding = $encoding
  try { $process = [Diagnostics.Process]::Start($info) }
  catch { Add-Line "  cannot start $($step.File): $($_.Exception.Message)"; Complete-Job 'stopped: the command did not start'; return }
  $process.StandardInput.Close()    # a command that asks a question gets no answer here, and goes on or stops
  $job.Process = $process
  $job.Out = $process.StandardOutput.ReadLineAsync()
  $job.Err = $process.StandardError.ReadLineAsync()
}

function Complete-Job([string]$Outcome) {
  $title = $script:Job.Tile.Title
  $script:Job = $null
  $Timer.Stop()
  Add-Line "  $Outcome"
  Add-Line ''
  $Ui.Status.Text = "${title}: $Outcome"
  Set-Running $false
}

function Read-Job {
  # Runs on the window's own thread, on the timer: takes the lines that are ready, at most 400 a turn.
  $job = $script:Job
  if (-not $job -or -not $job.Process) { return }
  foreach ($stream in 'Out', 'Err') {
    $taken = 0
    while ($job[$stream] -and $job[$stream].IsCompleted -and $taken -lt 400) {
      $line = $null
      try { $line = $job[$stream].Result } catch { $line = $null }
      if ($null -eq $line) { $job[$stream] = $null; break }
      Add-Line $line
      $taken++
      $reader = if ($stream -eq 'Out') { $job.Process.StandardOutput } else { $job.Process.StandardError }
      $job[$stream] = $reader.ReadLineAsync()
    }
  }
  if ($job.Out -or $job.Err -or -not $job.Process.HasExited) { return }
  $code = $job.Process.ExitCode
  $job.Process.Dispose()
  $job.Process = $null
  if ($job.Stopped) { Complete-Job 'stopped by you'; return }
  if ($code -ne 0) { Complete-Job "stopped, exit code $code"; return }
  $job.Index++
  if ($job.Index -lt $job.Tile.Steps.Count) { Start-Step } else { Complete-Job 'done' }
}

function Get-Encoded([string]$Command) { [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($Command)) }
function Get-Quoted([string]$Text) { "'" + $Text.Replace("'", "''") + "'" }

function Start-Tile($Tile) {
  if ($Tile.Kind -eq 'open') {
    if ($Tile.Document) { Start-Process notepad -ArgumentList ('"' + $Tile.Document + '"'); $Ui.Status.Text = "$($Tile.Title): opened"; return }
    if (Test-Path -LiteralPath $Tile.Folder) { Invoke-Item -LiteralPath $Tile.Folder; $Ui.Status.Text = "$($Tile.Title): opened" }
    else { $Ui.Status.Text = "$($Tile.Title): $($Tile.Missing): $($Tile.Folder)" }
    return
  }
  if ($Tile.Kind -eq 'console') {
    # The window stays open at the end, so that the last lines can be read.
    $command = "Set-Location -LiteralPath $(Get-Quoted $Repo); try { & $(Get-Quoted (Join-Path $Repo $Tile.Script)) $($Tile.Action) } catch { `"`$_`" }; ''; [void](Read-Host 'Press Enter to close this window')"
    Start-Process pwsh -ArgumentList '-NoProfile', '-EncodedCommand', (Get-Encoded $command) -WorkingDirectory $Repo
    $Ui.Status.Text = "$($Tile.Title): opened in a window of its own"
    return
  }
  if ($script:Job) { return }
  if ($Tile.Venv -and $Python -ne $Venv) { $Ui.Status.Text = "$($Tile.Title): the project has no venv yet. Press View the wiki once, which makes it."; return }
  $script:Job = @{ Tile = $Tile; Index = 0; Process = $null; Out = $null; Err = $null; Stopped = $false }
  Set-Running $true
  $Ui.Status.Text = "$($Tile.Title) is running"
  Add-Line "== $($Tile.Title)"
  $Timer.Start()
  Start-Step
}

$Timer = [Windows.Threading.DispatcherTimer]::new()
$Timer.Interval = [TimeSpan]::FromMilliseconds(100)
$Timer.Add_Tick({ try { Read-Job } catch { $Ui.Status.Text = "The dashboard: $($_.Exception.Message)" } })

# The tiles, a group at a time, two beside each other.
$group = ''
$panel = $null
foreach ($t in $Tiles) {
  if ($t.Group -ne $group) {
    $group = $t.Group
    $heading = [Windows.Controls.TextBlock]::new()
    $heading.Text = $group
    $heading.FontWeight = 'Bold'
    $heading.Foreground = $Brushes.ConvertFromString('#BBDAFF')
    $heading.Margin = [Windows.Thickness]::new(0, 10, 0, 8)
    [void]$Ui.Tiles.Children.Add($heading)
    $panel = [Windows.Controls.WrapPanel]::new()
    [void]$Ui.Tiles.Children.Add($panel)
  }
  $title = [Windows.Controls.TextBlock]::new()
  $title.Text = $t.Title
  $title.FontSize = 14
  $title.FontWeight = 'SemiBold'
  $title.TextTrimming = 'CharacterEllipsis'
  $text = [Windows.Controls.TextBlock]::new()
  $text.Text = $t.Text
  $text.FontSize = 11.5
  $text.Foreground = $Brushes.ConvertFromString('#B8FFFFFF')
  $text.TextTrimming = 'CharacterEllipsis'
  $content = [Windows.Controls.StackPanel]::new()
  [void]$content.Children.Add($title)
  [void]$content.Children.Add($text)
  $button = [Windows.Controls.Button]::new()
  $button.Style = $Window.FindResource('Tile')
  $button.Content = $content
  $button.Tag = $t
  $button.ToolTip = "$($t.Text)`n$(Get-Shown $t)"
  $button.Add_Click({ param($source, $e) try { Start-Tile $source.Tag } catch { $Ui.Status.Text = "$($source.Tag.Title): $($_.Exception.Message)" } })
  [void]$panel.Children.Add($button)
  if ($t.Kind -eq 'pane') { $script:PaneButtons += $button }
}

$Ui.Stop.Add_Click({
  $job = $script:Job
  if (-not $job -or -not $job.Process) { return }
  $job.Stopped = $true
  try { $job.Process.Kill($true) } catch { $Ui.Status.Text = "Stop: $($_.Exception.Message)" }
})
$Window.Add_Closing({
  param($source, $e)
  $job = $script:Job
  if (-not $job) { return }
  $answer = [Windows.MessageBox]::Show($Window, "$($job.Tile.Title) is still running. Close anyway?", 'bc250-windows-driver', 'YesNo', 'Question', 'No')
  if ($answer -ne 'Yes') { $e.Cancel = $true; return }
  if ($job.Process) { try { $job.Process.Kill($true) } catch { } }
})
[void]$Window.ShowDialog()
