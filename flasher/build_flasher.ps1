param(
    [Parameter(Mandatory = $true)]
    [string]$BinDir,
    [string]$OutputExe = ""
)

$ErrorActionPreference = "Stop"
$FlasherDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$SourceCs = Join-Path $FlasherDir "SpaceWatch_Flasher.cs"

if ([string]::IsNullOrWhiteSpace($OutputExe)) {
    $OutputExe = Join-Path $FlasherDir "SpaceWatch_Flasher.exe"
}

$NetDir = "$env:WINDIR\Microsoft.NET\Framework64\v4.0.30319"
$Csc = Join-Path $NetDir "csc.exe"
if (-not (Test-Path -LiteralPath $Csc)) {
    throw "Compilatore .NET non trovato in: $Csc"
}

$Required = @("bootloader.bin", "partitions.bin", "boot_app0.bin", "spacewatch.bin", "esptool.exe")
$ResourceFlags = @()
foreach ($f in $Required) {
    $full = Join-Path $BinDir $f
    if (-not (Test-Path -LiteralPath $full)) {
        throw "Binario richiesto mancante: $full"
    }
    $ResourceFlags += "/resource:$full,$f"
}

$OutParent = Split-Path -Parent $OutputExe
if (-not (Test-Path -LiteralPath $OutParent)) {
    New-Item -ItemType Directory -Path $OutParent -Force | Out-Null
}

Write-Host "=== Compilazione SpaceWatch_Flasher.exe ===" -ForegroundColor Cyan
& $Csc `
    /nologo `
    /target:exe `
    /platform:anycpu `
    /optimize+ `
    "/out:$OutputExe" `
    "/reference:$NetDir\System.Management.dll" `
    @ResourceFlags `
    $SourceCs

if ($LASTEXITCODE -ne 0) {
    throw "Compilazione SpaceWatch_Flasher.exe fallita (codice $LASTEXITCODE)"
}

Write-Host "Generato: $OutputExe" -ForegroundColor Green

