<#
.SYNOPSIS
Установка плеера LSR signage на обычный телевизор LG (webOS TV) через режим разработчика.

.DESCRIPTION
Добавляет телевизор в webOS CLI, получает ключ, ставит пакет IPK и запускает плеер.

Перед запуском на телевизоре: приложение Developer Mode -> Dev Mode Status = ON
(телевизор перезагрузится), затем снова откройте приложение и включите Key Server.
Код из 6 знаков (регистр важен) показывает то же приложение внизу слева. IP-адрес телевизора
смотрите в сетевых настройках телевизора.

Нужны Windows 10/11 в одной сети с телевизором и Node.js (https://nodejs.org).
Подробно: «5. Обычные телевизоры LG (webOS TV)».

.PARAMETER TvIp
IP-адрес телевизора. Если не указан, скрипт спросит.

.PARAMETER Name
Имя телевизора в webOS CLI. По умолчанию lsr-tv.

.PARAMETER Ipk
Путь к пакету IPK. По умолчанию — org.tilecast.player.webos_*.ipk рядом со скриптом.

.PARAMETER AppId
Идентификатор приложения. По умолчанию org.tilecast.player.webos; для пакета магазина
(Build-LgStorePackage.ps1) укажите его id.

.PARAMETER Action
Install (по умолчанию) — установить и запустить плеер; Launch — запустить плеер;
Info — сведения о телевизоре и список приложений; Remove — удалить плеер.

.PARAMETER DryRun
Только показать команды, ничего не выполняя.

.EXAMPLE
powershell -ExecutionPolicy Bypass -File .\Install-LgTv.ps1 -TvIp 192.168.1.50

.EXAMPLE
powershell -ExecutionPolicy Bypass -File .\Install-LgTv.ps1 -Action Launch
#>
[CmdletBinding()]
param(
    [string]$TvIp,
    [string]$Name = 'lsr-tv',
    [string]$Ipk,
    [string]$AppId = 'org.tilecast.player.webos',
    [ValidateSet('Install', 'Launch', 'Info', 'Remove')]
    [string]$Action = 'Install',
    [switch]$DryRun
)

$ErrorActionPreference = 'Stop'
$SshPort = '9922'
$script:AresExit = 0

function Stop-Script([string]$Message) {
    Write-Host ''
    Write-Host $Message -ForegroundColor Red
    exit 1
}

function Write-Step([string]$Text) {
    Write-Host ''
    Write-Host ('== ' + $Text) -ForegroundColor Cyan
}

# Команды webOS CLI вызываются как *.cmd: так их не блокирует политика выполнения скриптов PowerShell.
# Код возврата кладётся в $script:AresExit, чтобы вывод команды шёл прямо на экран (нужно для запроса кода).
function Invoke-Ares {
    param([string]$Tool, [string[]]$ToolArgs)
    $shown = ($ToolArgs | ForEach-Object { if ($_ -match '\s') { '"' + $_ + '"' } else { $_ } }) -join ' '
    Write-Host ('> {0} {1}' -f $Tool, $shown) -ForegroundColor DarkGray
    $script:AresExit = 0
    if ($DryRun) { return }
    & ($Tool + '.cmd') @ToolArgs
    $script:AresExit = $LASTEXITCODE
}

function Assert-Ares([string]$What) {
    if ($script:AresExit -ne 0) {
        Stop-Script ('Не удалось: {0} (код {1}). Прочитайте сообщение выше.' -f $What, $script:AresExit)
    }
}

function Initialize-Ares {
    if ($DryRun) { return }
    $npm = Get-Command 'npm.cmd' -ErrorAction SilentlyContinue
    if ($npm) {
        # В уже открытом окне PATH мог не обновиться после установки Node.js или webOS CLI.
        $prefix = & npm.cmd prefix -g 2>$null | Select-Object -First 1
        if ($prefix -and (Test-Path -LiteralPath $prefix)) { $env:PATH = $prefix + ';' + $env:PATH }
    }
    if (Get-Command 'ares-install.cmd' -ErrorAction SilentlyContinue) { return }
    if (-not $npm) {
        Stop-Script 'Не найден Node.js. Установите Node.js (LTS) с https://nodejs.org, откройте новое окно PowerShell и запустите скрипт снова.'
    }
    Write-Host 'Не найден webOS CLI (официальный пакет LG @webos-tools/cli).'
    $answer = Read-Host 'Установить его командой "npm install --global @webos-tools/cli"? (Д/Н)'
    if ($answer -notmatch '^(д|y)') { Stop-Script 'Без webOS CLI установка невозможна.' }
    & npm.cmd install --global '@webos-tools/cli'
    if ($LASTEXITCODE -ne 0) { Stop-Script 'Не удалось установить webOS CLI.' }
    $prefix = & npm.cmd prefix -g 2>$null | Select-Object -First 1
    if ($prefix) { $env:PATH = $prefix + ';' + $env:PATH }
    if (-not (Get-Command 'ares-install.cmd' -ErrorAction SilentlyContinue)) {
        Stop-Script 'webOS CLI установлен, но не найден. Откройте новое окно PowerShell и запустите скрипт снова.'
    }
}

function Test-Tv([string]$Ip) {
    $client = New-Object System.Net.Sockets.TcpClient
    try {
        $task = $client.ConnectAsync($Ip, [int]$SshPort)
        if (-not $task.Wait(5000) -or -not $client.Connected) { return $false }
        return $true
    } catch {
        return $false
    } finally {
        $client.Close()
    }
}

Initialize-Ares

switch ($Action) {
    'Install' {
        if (-not $Ipk) {
            $root = if ($PSScriptRoot) { $PSScriptRoot } else { (Get-Location).Path }
            $found = Get-ChildItem -LiteralPath $root -Filter 'org.tilecast.player.webos_*.ipk' -ErrorAction SilentlyContinue |
                Sort-Object Name | Select-Object -Last 1
            if ($found) { $Ipk = $found.FullName }
        }
        if (-not $Ipk -or -not (Test-Path -LiteralPath $Ipk)) {
            Stop-Script 'Не найден пакет IPK. Положите org.tilecast.player.webos_<версия>_all.ipk рядом со скриптом или укажите путь в параметре -Ipk.'
        }
        if (-not $TvIp) { $TvIp = Read-Host 'IP-адрес телевизора (в его сетевых настройках)' }
        if ($TvIp -notmatch '^(\d{1,3}\.){3}\d{1,3}$') { Stop-Script ('Неверный IP-адрес: ' + $TvIp) }

        Write-Step 'Проверьте телевизор'
        Write-Host '  1. Приложение Developer Mode открыто, Dev Mode Status = ON.'
        Write-Host '  2. Кнопка Key Server включена (пока открыто приложение, она остаётся включённой).'
        Write-Host '  3. Внизу слева виден код из 6 знаков: он понадобится ниже, регистр важен.'
        if (-not $DryRun) { Read-Host 'Когда всё готово, нажмите Enter' | Out-Null }

        Write-Step ('Связь с телевизором ' + $TvIp)
        if ($DryRun) {
            Write-Host ('(проверка порта {0} пропущена)' -f $SshPort)
        } elseif (Test-Tv $TvIp) {
            Write-Host ('Порт {0} отвечает.' -f $SshPort)
        } else {
            $why = 'Телевизор {0} не отвечает на порту {1}. Проверьте: IP-адрес; телевизор и этот компьютер в одной сети; ' +
                'в приложении Developer Mode Dev Mode Status = ON и Key Server включён; приложение открыто на экране.'
            Stop-Script ($why -f $TvIp, $SshPort)
        }

        Write-Step 'Добавление телевизора в webOS CLI'
        $exists = $false
        if (-not $DryRun) {
            $list = & ares-setup-device.cmd --list 2>$null | Out-String
            $exists = $list -match ('(?m)^\s*' + [regex]::Escape($Name) + '\s')
        }
        $mode = if ($exists) { '--modify' } else { '--add' }
        Invoke-Ares 'ares-setup-device' @($mode, $Name, '-i', "host=$TvIp", '-i', "port=$SshPort", '-i', 'username=prisoner')
        Assert-Ares 'добавить телевизор'

        Write-Step 'Получение ключа'
        Write-Host 'Сейчас появится запрос "input passphrase:". Введите код из 6 знаков с экрана телевизора и нажмите Enter.'
        Invoke-Ares 'ares-novacom' @('--device', $Name, '--getkey')
        Assert-Ares 'получить ключ (проверьте, что Key Server включён и код введён точно)'

        Write-Step 'Проверка связи'
        Invoke-Ares 'ares-device' @('--device', $Name, '--system-info')
        Assert-Ares 'прочитать сведения о телевизоре'

        Write-Step 'Установка плеера'
        Write-Host ('Пакет: ' + $Ipk)
        Invoke-Ares 'ares-install' @('--device', $Name, $Ipk)
        Assert-Ares 'установить пакет'

        Write-Step 'Запуск плеера'
        Invoke-Ares 'ares-launch' @('--device', $Name, $AppId)
        Assert-Ares 'запустить плеер'

        Write-Host ''
        Write-Host 'Готово. На экране телевизора введите адрес сервера LSR signage и привяжите экран кодом в Studio.' -ForegroundColor Green
        Write-Host 'Режим разработчика ограничен по времени: перед окончанием нажмите EXTEND в приложении Developer Mode.' -ForegroundColor Yellow
        Write-Host '(поле Remain Session показывает, сколько осталось). Позже плеер можно запустить командой:'
        Write-Host ('  powershell -ExecutionPolicy Bypass -File "{0}" -Action Launch -Name {1}' -f $MyInvocation.MyCommand.Path, $Name)
    }
    'Launch' {
        Invoke-Ares 'ares-launch' @('--device', $Name, $AppId)
        Assert-Ares 'запустить плеер'
    }
    'Info' {
        Invoke-Ares 'ares-device' @('--device', $Name, '--system-info')
        Assert-Ares 'прочитать сведения о телевизоре'
        Write-Step 'Установленные приложения'
        Invoke-Ares 'ares-install' @('--device', $Name, '--list')
        Assert-Ares 'получить список приложений'
        Write-Step 'Запущенные приложения'
        Invoke-Ares 'ares-launch' @('--device', $Name, '--running')
        Assert-Ares 'получить список запущенных приложений'
        Write-Host ''
        Write-Host 'Сколько осталось режиму разработчика, показывает поле Remain Session в приложении Developer Mode на телевизоре.'
    }
    'Remove' {
        if (-not $DryRun) {
            $answer = Read-Host ('Удалить плеер {0} с телевизора {1}? (Д/Н)' -f $AppId, $Name)
            if ($answer -notmatch '^(д|y)') { Stop-Script 'Отменено.' }
        }
        Invoke-Ares 'ares-install' @('--device', $Name, '--remove', $AppId)
        Assert-Ares 'удалить плеер'
    }
}
