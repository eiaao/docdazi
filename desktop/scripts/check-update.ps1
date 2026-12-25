# Updates an older DocDazi to the release about to be published, through the app itself.
# The app is not changed for this: github.com is pointed at a local server with a certificate this
# machine trusts. Run it only on a machine that is thrown away, as CI does.
param(
    [Parameter(Mandatory)] [string] $OldInstaller, [Parameter(Mandatory)] [string] $OldVersion,
    # The installer of the release and its latest.json.
    [Parameter(Mandatory)] [string] $Release, [Parameter(Mandatory)] [string] $Version
)
$ErrorActionPreference = 'Stop'
$exe = Join-Path $env:LOCALAPPDATA 'DocDazi\docdazi.exe'
$data = Join-Path $env:APPDATA 'io.github.eiaao.docdazi'
$installer = "DocDazi-$Version-windows-x64-setup.exe"
$served = (New-Item -ItemType Directory (Join-Path $env:TEMP 'served')).FullName
$log = Join-Path $env:TEMP 'served.log'

function Wait-Until([scriptblock] $Condition, [int] $Seconds, [string] $What) {
    $end = (Get-Date).AddSeconds($Seconds)
    while (-not (& $Condition)) {
        if ((Get-Date) -gt $end) { Get-Content $log; throw "FAILED: $What" }
        Start-Sleep -Milliseconds 500
    }
    Write-Host "ok: $What"
}
function Installed { (Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\DocDazi').DisplayVersion }
function Serve-Release {
    Copy-Item "$Release\latest.json", "$Release\$installer" $served -Force
}
# Starts DocDazi with automatic updates on, lets it download the release, and closes it.
function Use-App([string] $What) {
    if (Test-Path $data) { Remove-Item $data -Recurse -Force }
    New-Item -ItemType Directory $data | Out-Null
    Set-Content "$data\prefs.json" '{ "rev": 1, "values": { "updates": true } }'
    $before = @(Select-String -Path $log -SimpleMatch $installer).Count
    Start-Process $exe
    Wait-Until { @(Select-String -Path $log -SimpleMatch $installer).Count -gt $before } 90 "$What is downloaded"
    Start-Sleep -Seconds 10 # The check of the signature shows nowhere outside the app.
    $app = Get-Process docdazi
    [void] $app.CloseMainWindow()
    Wait-Until { $app.HasExited } 30 'DocDazi closes'
}

$certificate = New-SelfSignedCertificate -DnsName 'github.com', 'api.github.com' -CertStoreLocation Cert:\LocalMachine\My
$password = [guid]::NewGuid().ToString()
$pfx = Join-Path $env:TEMP 'served.pfx'
Export-PfxCertificate -Cert $certificate -FilePath $pfx -Password (ConvertTo-SecureString $password -AsPlainText -Force) | Out-Null
$trusted = [Security.Cryptography.X509Certificates.X509Store]::new('Root', 'LocalMachine')
$trusted.Open('ReadWrite'); $trusted.Add($certificate); $trusted.Close()
Add-Content "$env:SystemRoot\System32\drivers\etc\hosts" "`n127.0.0.1 github.com`n127.0.0.1 api.github.com"
Clear-DnsClientCache
Serve-Release
Start-Process node -ArgumentList "`"$PSScriptRoot\check-update-server.mjs`" `"$served`" `"$pfx`" $password" -RedirectStandardOutput $log -NoNewWindow
Wait-Until { (Test-Path $log) -and (Select-String -Path $log -SimpleMatch 'ready') } 20 'the server is ready'

Start-Process $OldInstaller '/S' -Wait
if ((Installed) -ne $OldVersion) { throw "FAILED: $OldVersion is not installed" }

# The same installer, announced as another version.
$manifest = Get-Content "$Release\latest.json" -Raw
Set-Content "$served\latest.json" $manifest.Replace("`"version`": `"$Version`"", '"version": "99.0.0"')
Use-App 'a release under another version number'
Start-Sleep -Seconds 10
if ((Installed) -ne $OldVersion) { throw 'FAILED: it was installed under another version number' }
Write-Host 'ok: it is refused'

# One byte more than what was signed.
Serve-Release
$stream = [IO.File]::Open("$served\$installer", 'Append'); $stream.WriteByte(0); $stream.Close()
Use-App 'a changed installer'
Start-Sleep -Seconds 10
if ((Installed) -ne $OldVersion) { throw 'FAILED: a changed installer was installed' }
Write-Host 'ok: it is refused'

Serve-Release
Use-App 'the release'
Wait-Until { (Installed) -eq $Version } 60 "DocDazi $OldVersion updated itself to $Version"
Wait-Until { -not (Get-Process '*setup*' -ErrorAction SilentlyContinue) } 60 'the installer has ended'
Start-Process $exe
Wait-Until { Get-Process docdazi -ErrorAction SilentlyContinue | Where-Object MainWindowTitle -like '*DocDazi*' } 60 'the new version starts'
Write-Host "program version: $((Get-Item $exe).VersionInfo.ProductVersion)"
if ((Get-Item $exe).VersionInfo.ProductVersion -notlike "$Version*") { throw 'FAILED: the program itself is not the new version' }
