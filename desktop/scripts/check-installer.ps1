# Installs, starts, reinstalls and uninstalls the real installer, and checks what it leaves in the registry.
# It changes the current user's file associations: run it only on a machine that is thrown away, as CI does.
param([Parameter(Mandatory)] [string] $Installer, [Parameter(Mandatory)] [string] $Version)
$ErrorActionPreference = 'Stop'
$classes = 'HKCU:\Software\Classes'
$uninstallKey = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\DocDazi'
$previous = 'EarlierApp.Markdown'

function Assert([bool] $Condition, [string] $What) {
    if (-not $Condition) { throw "FAILED: $What" }
    Write-Host "ok: $What"
}
function Default-Of([string] $Key) {
    if (Test-Path -LiteralPath $Key) { (Get-Item -LiteralPath $Key).GetValue('') }
}
function Wait-Until([scriptblock] $Condition, [int] $Seconds) {
    $end = (Get-Date).AddSeconds($Seconds)
    while (-not (& $Condition)) {
        if ((Get-Date) -gt $end) { return $false }
        Start-Sleep -Milliseconds 500
    }
    $true
}
function Install([string] $When) {
    $setup = Start-Process -FilePath $Installer -ArgumentList '/S' -Wait -PassThru
    Assert ($setup.ExitCode -eq 0) "$When, silently"
    $program = Default-Of "$classes\.md"
    $command = Default-Of "$classes\$program\shell\open\command"
    Assert ($command -like "*$exe*") ".md opens with DocDazi ($command)"
    foreach ($type in 'txt', 'json', 'py') {
        Assert ((Get-Item "$classes\.$type\OpenWithProgids").GetValueNames() -contains 'DocDazi.File') ".$type lists DocDazi under Open with"
    }
    Assert ((Default-Of "$classes\DocDazi.File\shell\open\command") -eq "`"$exe`" `"%1`"") 'Open with starts DocDazi'
}

# The app that opened .md files before.
New-Item -Path "$classes\$previous\shell\open\command" -Force -Value 'notepad.exe "%1"' | Out-Null
New-Item -Path "$classes\.md" -Force -Value $previous | Out-Null

$exe = Join-Path $env:LOCALAPPDATA 'DocDazi\docdazi.exe'
Install 'installs'
Assert (Test-Path $exe) "the program is at $exe"
$entry = Get-ItemProperty $uninstallKey
Assert ($entry.DisplayVersion -eq $Version) "Installed apps shows version $Version"
Write-Host "publisher: $($entry.Publisher)"

# Opened as a double-click does, through the association. The page itself sets the title.
$document = Join-Path $env:TEMP 'installer-check.md'
Set-Content -Path $document -Value '# Installer check'
Start-Process -FilePath $document
$shown = Wait-Until { Get-Process docdazi -ErrorAction SilentlyContinue | Where-Object MainWindowTitle -like '*installer-check*' } 60
Get-Process docdazi -ErrorAction SilentlyContinue | ForEach-Object { Write-Host "window: '$($_.MainWindowTitle)'" }
Assert $shown 'opening a .md file starts DocDazi and shows the file'
Get-Process docdazi | Stop-Process -Force
Assert (Wait-Until { -not (Get-Process docdazi -ErrorAction SilentlyContinue) } 20) 'DocDazi has ended'

Install 'installs over itself'

Start-Process -FilePath (Join-Path $env:LOCALAPPDATA 'DocDazi\uninstall.exe') -ArgumentList '/S'
# The uninstaller goes on in a copy of itself, so its own exit says nothing.
Assert (Wait-Until { -not (Test-Path $uninstallKey) -and -not (Test-Path $exe) } 60) 'uninstalls'
Start-Sleep -Seconds 3
Assert ((Default-Of "$classes\.md") -eq $previous) ".md opens with the earlier app again ('$(Default-Of "$classes\.md")')"
foreach ($type in 'markdown', 'mdown', 'mkd') {
    $program = Default-Of "$classes\.$type"
    Assert (-not $program -or (Test-Path -LiteralPath "$classes\$program")) ".$type does not name a missing app ('$program')"
}
# Windows keeps names of started programs under Local Settings by itself.
$left = @(Get-ChildItem $classes -Recurse -ErrorAction SilentlyContinue | Where-Object Name -notlike '*\Local Settings*' | ForEach-Object {
    $key = $_
    if ($key.Name -like '*docdazi*') { $key.Name }
    foreach ($name in $key.GetValueNames()) { if ("$name $($key.GetValue($name))" -like '*docdazi*') { "$($key.Name) [$name]" } }
})
$left | ForEach-Object { Write-Host "left behind: $_" }
Assert ($left.Count -eq 0) 'nothing under Software\Classes mentions DocDazi'
