param(
    [switch]$Upload = $false,
    [string]$Port = "COM5",
    [string]$OutputDir = ""
)

$ErrorActionPreference = "Stop"
$FirmwareDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$SketchDir = Join-Path $FirmwareDir "SpaceWatch"
$Fqbn = "esp32:esp32:esp32s3:CDCOnBoot=cdc,FlashSize=16M,PSRAM=opi,FlashMode=qio"

# Rilevamento automatico di arduino-cli (PATH o installazione standard Arduino IDE su Windows)
$ArduinoCliCmd = Get-Command "arduino-cli" -ErrorAction SilentlyContinue
if ($ArduinoCliCmd) {
    $ArduinoCli = $ArduinoCliCmd.Source
} else {
    $DefaultPath = "C:\Program Files\Arduino IDE\resources\app\lib\backend\resources\arduino-cli.exe"
    if (Test-Path -LiteralPath $DefaultPath) {
        $ArduinoCli = $DefaultPath
    } else {
        Write-Error "arduino-cli non trovato nel PATH né in: $DefaultPath"
    }
}

Write-Host "=== Compilazione Firmware SpaceWatch (LilyGO T-Display-S3) ===" -ForegroundColor Cyan
Push-Location $FirmwareDir
try {
    $CompileArgs = @(
        "compile",
        "--fqbn", $Fqbn,
        "--build-property", "upload.maximum_size=2621440",
        "--libraries", (Join-Path $FirmwareDir "lib")
    )
    if (-not [string]::IsNullOrWhiteSpace($OutputDir)) {
        $CompileArgs += @("--output-dir", $OutputDir)
    }
    $CompileArgs += $SketchDir

    & $ArduinoCli @CompileArgs
    if ($LASTEXITCODE -ne 0) {
        throw "Compilazione fallita con codice $LASTEXITCODE"
    }

    if ($Upload) {
        Write-Host "=== Upload Firmware su porta $Port ===" -ForegroundColor Green
        & $ArduinoCli upload -p $Port --fqbn $Fqbn $SketchDir
        if ($LASTEXITCODE -ne 0) {
            throw "Upload fallito con codice $LASTEXITCODE"
        }
    }
}
finally {
    Pop-Location
}

