<#
.SYNOPSIS
Собирает пакет IPK плеера webOS для подачи в LG Content Store.

.DESCRIPTION
Берёт apps\player-webos, добавляет store.js (включает режим магазина: Назад выходит
на главный экран, меню на OK, демонстрационный режим), подставляет свой appinfo.json
и иконки 80x80 и 130x130, проверяет пакет и упаковывает его webOS CLI.

Иконки в пакете — временные (буквы "LS"): перед подачей замените их фирменными.
Подробно: docs\lsr\lg-store\README.md.

.PARAMETER AppId
Идентификатор приложения в магазине (например, ru.example.lsrsignage). Выбирается один раз
и потом не меняется. Значение по умолчанию подходит только для проверки на своём телевизоре.

.PARAMETER Title
Название под иконкой на телевизоре.

.PARAMETER Vendor
Название разработчика.

.PARAMETER Version
Версия пакета. По умолчанию — версия плеера из apps\player-webos\appinfo.json.

.PARAMETER OutDir
Куда положить IPK. По умолчанию — папка lg-store-package в текущей папке.

.PARAMETER AresDir
Папка с командами webOS CLI (ares-package.cmd), если их нет в PATH.

.EXAMPLE
powershell -ExecutionPolicy Bypass -File .\scripts\Build-LgStorePackage.ps1 -AppId ru.example.lsrsignage
#>
[CmdletBinding()]
param(
    [string]$AppId = 'dev.lsrsignage.player',
    [string]$Title = 'LSR signage',
    [string]$Vendor = 'LSR signage',
    [string]$Version,
    [string]$OutDir = (Join-Path (Get-Location).Path 'lg-store-package'),
    [string]$AresDir
)

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Drawing

function Stop-Script([string]$Message) {
    Write-Host $Message -ForegroundColor Red
    exit 1
}

if ($AppId -notmatch '^[a-z0-9]+(\.[a-z0-9\-]+)+$') {
    Stop-Script 'AppId: только строчные латинские буквы, цифры, точки и дефис, не меньше двух частей, например ru.example.lsrsignage.'
}

$root = Split-Path -Parent $PSScriptRoot
$source = Join-Path $root 'apps\player-webos'
if (-not (Test-Path -LiteralPath (Join-Path $source 'appinfo.json'))) { Stop-Script ('Не найдена папка плеера: ' + $source) }

if ($AresDir) { $env:PATH = $AresDir + ';' + $env:PATH }
$npm = Get-Command 'npm.cmd' -ErrorAction SilentlyContinue
if ($npm) {
    $prefix = & npm.cmd prefix -g 2>$null | Select-Object -First 1
    if ($prefix -and (Test-Path -LiteralPath $prefix)) { $env:PATH = $env:PATH + ';' + $prefix }
}
if (-not (Get-Command 'ares-package.cmd' -ErrorAction SilentlyContinue)) {
    Stop-Script 'Не найден webOS CLI (ares-package). Установите: npm install --global @webos-tools/cli (нужен Node.js) или укажите -AresDir.'
}

$utf8 = New-Object System.Text.UTF8Encoding $false
$stage = Join-Path ([IO.Path]::GetTempPath()) ('lsr-store-' + [Guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $stage | Out-Null
try {
    # Файлы плеера
    foreach ($name in 'index.html', 'app.js', 'styles.css') {
        Copy-Item -LiteralPath (Join-Path $source $name) -Destination $stage
    }

    # Флаг режима магазина: store.js подключается перед app.js
    [IO.File]::WriteAllText((Join-Path $stage 'store.js'), "window.LSR_STORE = true;`n", $utf8)
    $htmlPath = Join-Path $stage 'index.html'
    $html = [IO.File]::ReadAllText($htmlPath, $utf8)
    $patched = (New-Object System.Text.RegularExpressions.Regex '(<script src="app\.js)').Replace($html, '<script src="store.js"></script>' + "`n  " + '$1', 1)
    if ($patched -eq $html) { Stop-Script 'В index.html не найден <script src="app.js">: сборку нужно обновить.' }
    [IO.File]::WriteAllText($htmlPath, $patched, $utf8)

    # Иконки: временные, буквы "LS" на бирюзовом фоне
    function New-Icon([int]$Size, [string]$Path) {
        $bitmap = New-Object System.Drawing.Bitmap $Size, $Size
        $g = [System.Drawing.Graphics]::FromImage($bitmap)
        try {
            $g.SmoothingMode = 'AntiAlias'
            $g.TextRenderingHint = 'AntiAliasGridFit'
            $g.Clear([System.Drawing.Color]::Transparent)
            $radius = [Math]::Round($Size * 0.2)
            $d = $radius * 2
            $shape = New-Object System.Drawing.Drawing2D.GraphicsPath
            $shape.AddArc(0, 0, $d, $d, 180, 90)
            $shape.AddArc($Size - $d - 1, 0, $d, $d, 270, 90)
            $shape.AddArc($Size - $d - 1, $Size - $d - 1, $d, $d, 0, 90)
            $shape.AddArc(0, $Size - $d - 1, $d, $d, 90, 90)
            $shape.CloseFigure()
            $g.FillPath((New-Object System.Drawing.SolidBrush ([System.Drawing.ColorTranslator]::FromHtml('#14b8a6'))), $shape)
            $font = New-Object System.Drawing.Font 'Arial', ([single]($Size * 0.42)), ([System.Drawing.FontStyle]::Bold), ([System.Drawing.GraphicsUnit]::Pixel)
            $format = New-Object System.Drawing.StringFormat
            $format.Alignment = 'Center'; $format.LineAlignment = 'Center'
            $rect = New-Object System.Drawing.RectangleF 0, 0, $Size, $Size
            $g.DrawString('LS', $font, (New-Object System.Drawing.SolidBrush ([System.Drawing.ColorTranslator]::FromHtml('#06201e'))), $rect, $format)
            $bitmap.Save($Path, [System.Drawing.Imaging.ImageFormat]::Png)
        } finally { $g.Dispose(); $bitmap.Dispose() }
    }
    New-Icon 80 (Join-Path $stage 'icon.png')
    New-Icon 130 (Join-Path $stage 'largeIcon.png')

    # appinfo.json: исходный плеер, но со своими id, названием и иконками
    $appinfo = [IO.File]::ReadAllText((Join-Path $source 'appinfo.json'), $utf8) | ConvertFrom-Json
    if (-not $Version) { $Version = $appinfo.version }
    $appinfo.id = $AppId
    $appinfo.version = $Version
    $appinfo.vendor = $Vendor
    $appinfo.title = $Title
    $appinfo.icon = 'icon.png'
    $appinfo.largeIcon = 'largeIcon.png'
    $json = $appinfo | ConvertTo-Json -Depth 5
    [IO.File]::WriteAllText((Join-Path $stage 'appinfo.json'), $json + "`n", $utf8)

    Write-Host ('Приложение: {0}, версия {1}, "{2}", разработчик "{3}"' -f $AppId, $Version, $Title, $Vendor)
    if ($AppId -eq 'dev.lsrsignage.player') {
        Write-Host 'Это id для проверки на своём телевизоре. Для подачи в магазин укажите свой -AppId: после публикации его нельзя изменить.' -ForegroundColor Yellow
    }

    Write-Host ''
    Write-Host '== Проверка пакета' -ForegroundColor Cyan
    & ares-package.cmd --check $stage
    if ($LASTEXITCODE -ne 0) { Stop-Script 'Проверка пакета не пройдена, см. сообщение выше.' }

    Write-Host ''
    Write-Host '== Упаковка' -ForegroundColor Cyan
    New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
    & ares-package.cmd --outdir $OutDir $stage
    if ($LASTEXITCODE -ne 0) { Stop-Script 'Не удалось упаковать приложение.' }

    $ipk = Get-ChildItem -LiteralPath $OutDir -Filter ($AppId + '_' + $Version + '_*.ipk') | Sort-Object LastWriteTime | Select-Object -Last 1
    if (-not $ipk) { Stop-Script 'Пакет не найден в папке вывода.' }
    $hash = (Get-FileHash -LiteralPath $ipk.FullName -Algorithm SHA256).Hash.ToLower()
    Write-Host ''
    Write-Host ('Готово: {0}' -f $ipk.FullName) -ForegroundColor Green
    Write-Host ('Размер: {0} байт, SHA-256: {1}' -f $ipk.Length, $hash)
    Write-Host ('Проверить на своём телевизоре: Install-LgTv.ps1 -Ipk "{0}" -AppId {1}' -f $ipk.FullName, $AppId)
} finally {
    Remove-Item -LiteralPath $stage -Recurse -Force -ErrorAction SilentlyContinue
}
